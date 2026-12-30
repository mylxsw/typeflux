from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "swift_workspace.sh"


class SwiftWorkspaceTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.bin = Path(directory.name)
        for name in ("swift", "python3", "buildberth"):
            self.tool(name, f"printf '%s\\n' {name} \"$@\"")
        self.tool("git", "exit 0")

    def tool(self, name, command):
        path = self.bin / name
        path.write_text(f"#!/bin/sh\n{command}\n")
        path.chmod(0o700)

    def run_workspace(self, *args, **environment):
        return subprocess.run([str(SCRIPT), *args], env={"PATH": str(self.bin), **environment},
                              capture_output=True, text=True)

    def test_default_and_ci_use_native_commands(self):
        default = self.run_workspace("build")
        self.assertEqual(default.returncode, 0)
        self.assertEqual(default.stdout.splitlines(), ["swift", "build"])
        ci = self.run_workspace("test", "--from-env", TYPEFLUX_BUILDBERTH="1", CI="true")
        self.assertEqual(ci.returncode, 0)
        self.assertEqual(ci.stdout.splitlines(), ["python3", "./scripts/test_groups.py", "--from-env"])

    def test_cached_build_and_test_share_the_slot_and_preserve_arguments(self):
        expected = ["buildberth", "run", "--project", "typeflux", "--profile", "swiftpm-make",
                    "--swift", "--keep", ".build", "--", "python3", "./scripts/swift_protobuf_cache.py"]
        build = self.run_workspace("build", TYPEFLUX_BUILDBERTH="1", SWIFT_BUILD_PRODUCT="Helper",
                                   SWIFT_JOBS="2")
        self.assertEqual(build.returncode, 0)
        self.assertEqual(build.stdout.splitlines(),
                         expected + ["swift", "build", "--product", "Helper", "--jobs", "2"])
        plan = self.run_workspace("test", "--from-env", "--plan", TYPEFLUX_BUILDBERTH="1", SWIFT_JOBS="2")
        self.assertEqual(plan.returncode, 0)
        self.assertEqual(plan.stdout.splitlines(), expected + ["python3", "./scripts/test_groups.py",
                                                               "--from-env", "--plan", "--jobs", "2"])

    def test_dirty_or_uninspectable_checkout_uses_native_command(self):
        for git_command, diagnostic in (("printf '?? local.swift\\n'", "uncommitted changes"),
                                        ("exit 1", "could not check Git status")):
            with self.subTest(git_command=git_command):
                self.tool("git", git_command)
                result = self.run_workspace("build", TYPEFLUX_BUILDBERTH="1")
                self.assertEqual(result.returncode, 0)
                self.assertEqual(result.stdout.splitlines(), ["swift", "build"])
                self.assertIn(diagnostic, result.stderr)

    def test_missing_buildberth_uses_native_command(self):
        (self.bin / "buildberth").unlink()
        result = self.run_workspace("build", TYPEFLUX_BUILDBERTH="1")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.splitlines(), ["swift", "build"])
        self.assertIn("unavailable on PATH", result.stderr)

    def test_missing_python_keeps_the_original_cached_build(self):
        (self.bin / "python3").unlink()
        result = self.run_workspace("build", TYPEFLUX_BUILDBERTH="1")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.splitlines()[-3:], ["--", "swift", "build"])

    def test_buildberth_failure_is_not_retried_locally(self):
        self.tool("buildberth", "echo 'build failed' >&2; exit 42")
        result = self.run_workspace("build", TYPEFLUX_BUILDBERTH="1")
        self.assertEqual(result.returncode, 42)
        self.assertEqual(result.stdout, "")
        self.assertIn("build failed", result.stderr)
