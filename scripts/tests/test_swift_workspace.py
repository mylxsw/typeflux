from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "swift_workspace.sh"
SNAPSHOT_HELP = r"""if [ "$*" = 'run --help' ]; then
    printf 'Usage of buildberth run:\n  -path value\n  -worktree\n    \tbuild current files selected by the Git index\n'
    exit 0
fi
"""


class SwiftWorkspaceTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.bin = Path(directory.name)
        for name in ("swift", "python3"):
            self.tool(name, f"printf '%s\\n' {name} \"$@\"")
        self.tool("buildberth", SNAPSHOT_HELP + "printf '%s\\n' buildberth \"$@\"")
        self.tool("git", "exit 0")

    def tool(self, name, command):
        path = self.bin / name
        path.write_text(f"#!/bin/sh\n{command}\n")
        path.chmod(0o700)

    def run_workspace(self, *args, **environment):
        return subprocess.run([str(SCRIPT), *args], env={"PATH": str(self.bin), **environment},
                              capture_output=True, text=True)

    def test_opt_out_and_ci_use_native_commands(self):
        native = self.run_workspace("build", TYPEFLUX_BUILDBERTH="0")
        self.assertEqual(native.returncode, 0)
        self.assertEqual(native.stdout.splitlines(), ["swift", "build"])
        ci = self.run_workspace("test", "--from-env", TYPEFLUX_BUILDBERTH="1", CI="true")
        self.assertEqual(ci.returncode, 0)
        self.assertEqual(ci.stdout.splitlines(), ["python3", "./scripts/test_groups.py", "--from-env"])

    def test_cached_build_and_test_share_the_slot_and_preserve_arguments(self):
        expected = ["buildberth", "run", "--project", "typeflux", "--profile", "swiftpm-make",
                    "--swift", "--keep", ".build", "--worktree", "--", "python3", "./scripts/swift_protobuf_cache.py"]
        build = self.run_workspace("build", SWIFT_BUILD_PRODUCT="Helper",
                                   SWIFT_JOBS="2")
        self.assertEqual(build.returncode, 0)
        self.assertEqual(build.stdout.splitlines(),
                         expected + ["swift", "build", "--product", "Helper", "--jobs", "2"])
        plan = self.run_workspace("test", "--from-env", "--plan", TYPEFLUX_BUILDBERTH="1", SWIFT_JOBS="2")
        self.assertEqual(plan.returncode, 0)
        self.assertEqual(plan.stdout.splitlines(), expected + ["python3", "./scripts/test_groups.py",
                                                               "--from-env", "--plan", "--jobs", "2"])

    def test_helper_mode_uses_the_reviewed_paths_and_one_slot(self):
        result = self.run_workspace("build", TYPEFLUX_BUILDBERTH="helper",
                                    SWIFT_BUILD_PRODUCT="TypefluxChatWindowHelper", SWIFT_JOBS="2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            "buildberth", "run", "--project", "typeflux", "--profile", "swiftpm-make",
            "--swift", "--keep", ".build", "--path", "Package.swift", "--path", "Package.resolved",
            "--path", "Sources", "--path", "Packages", "--path", "Tests",
            "--path", "scripts/swift_protobuf_cache.py", "--path", "scripts/swiftpm-git/git",
            "--", "python3", "./scripts/swift_protobuf_cache.py",
            "swift", "build", "--product", "TypefluxChatWindowHelper", "--jobs", "2",
        ])

    def test_helper_mode_uses_native_for_other_commands(self):
        cases = (
            (("build",), "", ["swift", "build"]),
            (("build",), "TypefluxMediaHelper", ["swift", "build", "--product", "TypefluxMediaHelper"]),
            (("test", "--from-env"), "TypefluxChatWindowHelper",
             ["python3", "./scripts/test_groups.py", "--from-env"]),
        )
        for args, product, expected in cases:
            with self.subTest(args=args, product=product):
                result = self.run_workspace(*args, TYPEFLUX_BUILDBERTH="helper", SWIFT_BUILD_PRODUCT=product)
                self.assertEqual(result.returncode, 0)
                self.assertEqual(result.stdout.splitlines(), expected)
                self.assertIn("requires a TypefluxChatWindowHelper build", result.stderr)

    def test_helper_mode_uses_native_when_path_support_is_unavailable(self):
        for help_command in (r"printf 'Usage of buildberth run:\n  -subdir value\n'", "exit 2"):
            with self.subTest(help_command=help_command):
                self.tool("buildberth", f"""[ "$*" = 'run --help' ] || exit 99
{help_command}
""")
                result = self.run_workspace("build", TYPEFLUX_BUILDBERTH="helper",
                                            SWIFT_BUILD_PRODUCT="TypefluxChatWindowHelper", SWIFT_JOBS="2")
                self.assertEqual(result.returncode, 0)
                self.assertEqual(result.stdout.splitlines(), [
                    "swift", "build", "--product", "TypefluxChatWindowHelper", "--jobs", "2",
                ])
                self.assertIn("does not advertise --path", result.stderr)

    def test_indexed_edits_share_the_default_pool(self):
        expected = self.run_workspace("build", SWIFT_BUILD_PRODUCT="TypefluxChatWindowHelper")
        self.tool("git", r"printf ' M Sources/Edited.swift\n A Sources/New.swift\n D Sources/Removed.swift\n'")
        for mode in ("1", "helper"):
            result = self.run_workspace("build", TYPEFLUX_BUILDBERTH=mode,
                                        SWIFT_BUILD_PRODUCT="TypefluxChatWindowHelper")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("--worktree", result.stdout.splitlines())
            self.assertEqual(result.stdout, expected.stdout)

    def test_untracked_conflicted_or_uninspectable_checkout_uses_native_command(self):
        cases = (
            (r"printf ' M Package.swift\n?? local.swift\n'", "untracked files"),
            (r"printf 'UU Sources/Conflict.swift\n'", "unresolved conflicts"),
            ("exit 1", "could not check Git status"),
        )
        for git_command, diagnostic in cases:
            for mode in ("1", "helper"):
                with self.subTest(git_command=git_command, mode=mode):
                    self.tool("git", git_command)
                    result = self.run_workspace("build", TYPEFLUX_BUILDBERTH=mode,
                                                SWIFT_BUILD_PRODUCT="TypefluxChatWindowHelper")
                    self.assertEqual(result.returncode, 0)
                    self.assertEqual(result.stdout.splitlines(),
                                     ["swift", "build", "--product", "TypefluxChatWindowHelper"])
                    self.assertIn(diagnostic, result.stderr)

    def test_hidden_index_edits_use_native_with_or_without_other_changes(self):
        for flag in ("S", "h"):
            for changes in ("", " M Sources/Visible.swift"):
                for mode in ("1", "helper"):
                    with self.subTest(flag=flag, changes=changes, mode=mode):
                        self.tool("git", f"""case "$1" in
                            ls-files) printf '%s\n' '{flag} Sources/Hidden.swift' ;;
                            --no-optional-locks) printf '%s\n' '{changes}' ;;
                        esac""")
                        result = self.run_workspace("build", TYPEFLUX_BUILDBERTH=mode,
                                                    SWIFT_BUILD_PRODUCT="TypefluxChatWindowHelper")
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(result.stdout.splitlines(),
                                         ["swift", "build", "--product", "TypefluxChatWindowHelper"])
                        self.assertIn("Git index hides local changes", result.stderr)

    def test_default_uses_native_without_worktree_support(self):
        self.tool("buildberth", r"printf 'Usage of buildberth run:\n  -path value\n'")
        result = self.run_workspace("build")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.splitlines(), ["swift", "build"])
        self.assertIn("does not advertise --worktree", result.stderr)

    def test_default_uses_native_in_sparse_checkout(self):
        self.tool("git", r"""if [ "$1" = config ]; then printf 'true\n'; fi""")
        result = self.run_workspace("build")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.splitlines(), ["swift", "build"])
        self.assertIn("sparse checkouts", result.stderr)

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
        self.tool("buildberth", SNAPSHOT_HELP + "echo 'build failed' >&2; exit 42")
        for mode in ("1", "helper"):
            with self.subTest(mode=mode):
                result = self.run_workspace("build", TYPEFLUX_BUILDBERTH=mode,
                                            SWIFT_BUILD_PRODUCT="TypefluxChatWindowHelper")
                self.assertEqual(result.returncode, 42)
                self.assertEqual(result.stdout, "")
                self.assertIn("build failed", result.stderr)
