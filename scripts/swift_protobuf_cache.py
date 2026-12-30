"""Share the locked Protobuf Git objects between Typeflux SwiftPM build slots."""

import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile


SWIFT_PROTOBUF_URL = "https://github.com/apple/swift-protobuf.git"
PROTOBUF_URL = "https://github.com/protocolbuffers/protobuf"
SUBMODULE = Path("Sources/protobuf/protobuf")
CHECKOUT = Path(".build/checkouts/swift-protobuf")
OBJECT_ID = r"[0-9a-f]{40}"
SCRIPT = Path(__file__).resolve()
CACHE_ERRORS = (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError)


def git(directory, *args):
    return subprocess.run(
        [os.environ["TYPEFLUX_PROTOBUF_GIT"], "--no-replace-objects",
         "-C", str(directory), *args],
        check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout.strip()


def package_revision():
    resolved = json.loads(Path("Package.resolved").read_text())
    for pin in resolved["pins"]:
        if (pin["identity"] == "swift-protobuf" and pin["kind"] == "remoteSourceControl"
                and pin["location"] == SWIFT_PROTOBUF_URL):
            revision = pin["state"]["revision"]
            if re.fullmatch(OBJECT_ID, revision):
                return revision
    return None


def package_origin(checkout):
    origin = git(checkout, "config", "--local", "--get-all", "remote.origin.url")
    if origin == SWIFT_PROTOBUF_URL:
        return origin
    # SwiftPM clones its working checkout from a slot-local bare repository.
    repository = Path(origin)
    if (repository.parent == checkout.parent.parent / "repositories"
            and repository.name.startswith("swift-protobuf-")
            and repository.resolve() == repository):
        return git(repository, "config", "--local", "--get-all", "remote.origin.url")
    return None


def submodule_pin(checkout, revision):
    if (not revision or checkout.resolve() != checkout
            or git(checkout, "rev-parse", "--show-toplevel") != str(checkout)
            or git(checkout, "rev-parse", "HEAD") != revision):
        return None
    if package_origin(checkout) != SWIFT_PROTOBUF_URL:
        return None
    tree_entry = git(checkout, "ls-tree", revision, "--", str(SUBMODULE))
    match = re.fullmatch(r"160000 commit (" + OBJECT_ID + r")\t" + str(SUBMODULE), tree_entry)
    if not match:
        return None
    pin = match[1]
    if git(checkout, "ls-files", "--stage", "--", str(SUBMODULE)) != f"160000 {pin} 0\t{SUBMODULE}":
        return None
    for key, expected in (("path", str(SUBMODULE)), ("url", PROTOBUF_URL)):
        setting = f"submodule.{SUBMODULE}.{key}"
        if (git(checkout, "config", "--blob", f"{revision}:.gitmodules", "--get-all", setting) != expected
                or git(checkout, "config", "--file", ".gitmodules", "--get-all", setting) != expected):
            return None
    return pin


def cache_root():
    buildberth_home = Path(os.environ.get("BUILDBERTH_HOME", Path.home() / ".buildberth"))
    root = buildberth_home / "typeflux-protobuf-v1"
    root.mkdir(mode=0o700, exist_ok=True)
    metadata = root.lstat()
    if (not stat.S_ISDIR(metadata.st_mode) or metadata.st_uid != os.getuid()
            or stat.S_IMODE(metadata.st_mode) & 0o077):
        raise ValueError("Protobuf cache must be user-private")
    return root


def link_objects(source, destination):
    # Copy only the object database, with no alternates, repository config or hooks.
    for bucket in source.iterdir():
        if bucket.name != "pack" and not re.fullmatch(r"[0-9a-f]{2}", bucket.name):
            continue
        if not stat.S_ISDIR(bucket.lstat().st_mode):
            raise ValueError("Unexpected Git object directory")
        pattern = r"pack-[0-9a-f]{40}\.(pack|idx)" if bucket.name == "pack" else r"[0-9a-f]{38}"
        target = destination / bucket.name
        target.mkdir(exist_ok=True)
        for obj in bucket.iterdir():
            if re.fullmatch(pattern, obj.name):
                if not stat.S_ISREG(obj.lstat().st_mode):
                    raise ValueError("Unexpected Git object file")
                os.link(obj, target / obj.name, follow_symlinks=False)


def materialize(destination, source, pin, *, bare):
    if not stat.S_ISDIR(source.lstat().st_mode):
        raise ValueError("Unexpected Git object store")
    init_args = ["--bare"] if bare else []
    git(destination, "init", "--quiet", "--template=", *init_args)
    git_dir = destination if bare else destination / ".git"
    link_objects(source, git_dir / "objects")
    git(destination, "update-ref", "HEAD", pin)
    git(destination, "fsck", "--full", "--no-reflogs", "--no-dangling")


def seed(checkout, revision):
    module = checkout / SUBMODULE
    if not (module / ".git").exists():
        return
    pin = submodule_pin(checkout, revision)
    if not pin:
        return
    mirror = cache_root() / pin
    if mirror.exists():
        return
    if (git(module, "rev-parse", "HEAD") != pin
            or git(module, "config", "--local", "--get-all", "remote.origin.url") != PROTOBUF_URL
            or git(module, "remote", "get-url", "origin") != PROTOBUF_URL):
        return
    git_dir = Path(git(module, "rev-parse", "--absolute-git-dir"))
    if not git_dir.is_relative_to(checkout) or (git_dir / "objects/info/alternates").exists():
        return
    mirror = cache_root() / pin
    if git_dir.stat().st_dev != mirror.parent.stat().st_dev:
        return
    # Stage under the locked SwiftPM checkout. Slot reclamation also reclaims interrupted stages.
    with tempfile.TemporaryDirectory(prefix="typeflux-protobuf-", dir=checkout / ".git") as temporary:
        stage = Path(temporary)
        materialize(stage, git_dir / "objects", pin, bare=True)
        stage.rename(mirror)
    print(f"Typeflux: saved Protobuf objects for {pin}.", file=sys.stderr)


def restore(checkout, revision):
    pin = submodule_pin(checkout, revision)
    if not pin:
        return
    module = checkout / SUBMODULE
    expected_gitdir = checkout / ".git/modules" / SUBMODULE
    if (module.is_symlink() or (module.exists() and any(module.iterdir()))
            or os.path.lexists(expected_gitdir) or module.parent.resolve() != module.parent):
        return
    for setting, default in (("url", PROTOBUF_URL), ("update", "checkout"), ("active", "true")):
        if git(checkout, "config", "--default", default, "--get", f"submodule.{SUBMODULE}.{setting}") != default:
            return
    if (git(checkout, "config", "--default", "checkout", "--file", ".gitmodules",
            "--get", f"submodule.{SUBMODULE}.update") != "checkout"
            or git(checkout, "config", "--default", "__unset__", "--get", "submodule.active") != "__unset__"
            or git(checkout, "ls-remote", "--get-url", PROTOBUF_URL) != PROTOBUF_URL):
        return
    mirror = cache_root() / pin
    if not stat.S_ISDIR(mirror.lstat().st_mode) or mirror.stat().st_dev != module.parent.stat().st_dev:
        return
    with tempfile.TemporaryDirectory(prefix="typeflux-protobuf-", dir=checkout / ".git") as temporary:
        stage = Path(temporary) / "checkout"
        stage.mkdir()
        materialize(stage, mirror / "objects", pin, bare=False)
        git(stage, "remote", "add", "origin", PROTOBUF_URL)
        git(stage, "-c", "core.hooksPath=/dev/null", "checkout", "--quiet", "--detach", pin)
        stage.rename(module)
    git(checkout, "submodule", "absorbgitdirs", "--", str(SUBMODULE))
    print(f"Typeflux: reused Protobuf objects for {pin}.", file=sys.stderr)


def best_effort(operation, checkout, revision):
    try:
        operation(checkout, revision)
    except CACHE_ERRORS:
        # Only cache work is optional. SwiftPM's original Git command still runs.
        pass


def main(args):
    if args[0] == "--submodule-update":
        git_args = args[1:]
        checkout = Path(os.environ["TYPEFLUX_PROTOBUF_CHECKOUT"])
        revision = os.environ["TYPEFLUX_PROTOBUF_REVISION"]
        best_effort(restore, checkout, revision)
        result = subprocess.call([os.environ["TYPEFLUX_PROTOBUF_GIT"], *git_args])
        if result == 0:
            best_effort(seed, checkout, revision)
        return result if result >= 0 else 128 - result

    try:
        revision = package_revision()
    except CACHE_ERRORS:
        revision = None
    real_git = shutil.which("git")
    if revision and real_git:
        checkout = Path.cwd() / CHECKOUT
        os.environ.update(
            TYPEFLUX_PROTOBUF_GIT=os.path.abspath(real_git),
            TYPEFLUX_PROTOBUF_PYTHON=sys.executable,
            TYPEFLUX_PROTOBUF_SCRIPT=str(SCRIPT),
            TYPEFLUX_PROTOBUF_CHECKOUT=str(checkout),
            TYPEFLUX_PROTOBUF_REVISION=revision,
        )
        best_effort(seed, checkout, revision)
        os.environ["PATH"] = os.pathsep.join((str(SCRIPT.parent / "swiftpm-git"), os.environ["PATH"]))
    os.execvp(args[0], args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
