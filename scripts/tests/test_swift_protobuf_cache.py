from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import swift_protobuf_cache as cache


class SwiftProtobufCacheTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.git = shutil.which("git")
        env = patch.dict(os.environ, {
            "BUILDBERTH_HOME": str(self.root),
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "TYPEFLUX_PROTOBUF_GIT": self.git,
        })
        env.start()
        self.addCleanup(env.stop)
        self.upstream = self.root / "upstream"
        self.upstream.mkdir()
        cache.git(self.upstream, "init", "--quiet")
        (self.upstream / "source.txt").write_text("pinned content\n")
        cache.git(self.upstream, "add", "source.txt")
        cache.git(self.upstream, "commit", "-m", "Protobuf fixture")
        self.pin = cache.git(self.upstream, "rev-parse", "HEAD")

        self.warm = self.root / "warm"
        self.warm.mkdir()
        cache.git(self.warm, "init", "--quiet")
        cache.git(self.warm, "remote", "add", "origin", cache.SWIFT_PROTOBUF_URL)
        cache.git(self.warm, "-c", "protocol.file.allow=always",
                  "submodule", "add", str(self.upstream), str(cache.SUBMODULE))
        cache.git(self.warm / cache.SUBMODULE, "remote", "set-url", "origin", cache.PROTOBUF_URL)
        cache.git(self.warm, "config", "--file", ".gitmodules",
                  f"submodule.{cache.SUBMODULE}.url", cache.PROTOBUF_URL)
        cache.git(self.warm, "add", ".gitmodules")
        cache.git(self.warm, "commit", "-m", "SwiftProtobuf fixture")
        self.revision = cache.git(self.warm, "rev-parse", "HEAD")
        self.mirror = self.root / "typeflux-protobuf-v1" / self.pin

    def cold_checkout(self, name):
        build = self.root / name / ".build"
        repository = build / "repositories" / "swift-protobuf-fixture"
        repository.mkdir(parents=True)
        cache.git(repository, "clone", "--bare", str(self.warm), ".")
        cache.git(repository, "remote", "set-url", "origin", cache.SWIFT_PROTOBUF_URL)
        checkout = build / "checkouts" / "swift-protobuf"
        checkout.parent.mkdir()
        cache.git(checkout.parent, "clone", str(repository), checkout.name)
        return checkout

    def test_shared_objects_survive_removal_of_source_and_mirror(self):
        cache.git(self.warm / cache.SUBMODULE, "gc")
        cache.seed(self.warm, self.revision)
        checkout = self.cold_checkout("cold")
        cache.restore(checkout, self.revision)
        pack = next((self.mirror / "objects/pack").glob("*.pack"))
        module = checkout / cache.SUBMODULE
        git_dir = Path(cache.git(module, "rev-parse", "--absolute-git-dir"))
        self.assertTrue(pack.samefile(git_dir / "objects/pack" / pack.name))
        self.assertTrue(pack.samefile(self.warm / ".git/modules" / cache.SUBMODULE
                                      / "objects/pack" / pack.name))
        shutil.rmtree(self.mirror)
        shutil.rmtree(self.warm)
        cache.git(checkout, "submodule", "update", "--init", "--recursive")
        self.assertEqual(cache.git(module, "rev-parse", "HEAD"), self.pin)
        self.assertEqual(cache.git(module, "remote", "get-url", "origin"), cache.PROTOBUF_URL)
        self.assertEqual((module / "source.txt").read_text(), "pinned content\n")

    def test_missing_corrupt_or_wrong_version_cache_leaves_checkout_unmodified(self):
        checkout = self.cold_checkout("cold")
        module = checkout / cache.SUBMODULE
        cache.best_effort(cache.restore, checkout, self.revision)
        cache.seed(self.warm, self.revision)
        cache.best_effort(cache.restore, checkout, "a" * 40)
        self.assertFalse((module / ".git").exists())
        obj = next((self.mirror / "objects").glob("[0-9a-f][0-9a-f]/*"))
        obj.unlink()
        obj.write_bytes(b"damaged")
        cache.best_effort(cache.restore, checkout, self.revision)
        self.assertFalse((module / ".git").exists())
        self.assertFalse((checkout / ".git/modules" / cache.SUBMODULE).exists())
        self.assertEqual(list((checkout / ".git").glob("typeflux-protobuf-*")), [])
        shutil.rmtree(self.mirror)
        cache.seed(self.warm, self.revision)
        cache.restore(checkout, self.revision)
        self.assertEqual(cache.git(module, "rev-parse", "HEAD"), self.pin)

    def test_declines_local_submodule_override_and_other_parent_origin(self):
        cache.seed(self.warm, self.revision)
        checkout = self.cold_checkout("cold")
        cache.git(checkout, "config", f"submodule.{cache.SUBMODULE}.url", str(self.upstream))
        cache.restore(checkout, self.revision)
        self.assertFalse((checkout / cache.SUBMODULE / ".git").exists())
        cache.git(checkout, "config", "--unset", f"submodule.{cache.SUBMODULE}.url")
        cache.git(checkout, "remote", "set-url", "origin", "https://example.invalid/swift-protobuf")
        cache.restore(checkout, self.revision)
        self.assertFalse((checkout / cache.SUBMODULE / ".git").exists())

    def test_publish_from_two_callers_leaves_one_complete_mirror(self):
        with ThreadPoolExecutor(max_workers=2) as pool:
            jobs = [pool.submit(cache.best_effort, cache.seed, self.warm, self.revision)
                    for _ in range(2)]
            for job in jobs:
                job.result()
        self.assertEqual(list(self.mirror.parent.iterdir()), [self.mirror])
        checkout = self.cold_checkout("cold")
        cache.restore(checkout, self.revision)
        self.assertEqual(cache.git(checkout / cache.SUBMODULE, "rev-parse", "HEAD"), self.pin)

    def test_git_shim_preserves_native_failure_and_file_protocol(self):
        checkout = self.cold_checkout("cold")
        lock = {"pins": [{"identity": "swift-protobuf", "kind": "remoteSourceControl",
                          "location": cache.SWIFT_PROTOBUF_URL,
                          "state": {"revision": self.revision}}]}
        root = checkout.parents[2]
        (root / "Package.resolved").write_text(json.dumps(lock))
        update = ["git", "-C", str(checkout), "submodule", "update", "--init", "--recursive"]
        # Use a local URL to prove the original Git command retains its protocol policy.
        cache.git(checkout, "config", f"submodule.{cache.SUBMODULE}.url", str(self.upstream))
        result = subprocess.run([sys.executable, str(cache.SCRIPT), *update], cwd=root,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("transport 'file' not allowed", result.stderr)
        self.assertFalse((checkout / cache.SUBMODULE / ".git").exists())
