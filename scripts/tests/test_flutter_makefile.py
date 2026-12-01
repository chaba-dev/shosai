import os
import pathlib
import shutil
import stat
import subprocess
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]


class FlutterMakefileTest(unittest.TestCase):
    def setUp(self):
        self.make = shutil.which("make")
        if self.make is None:
            self.skipTest("make is not installed")
        self.temporary = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temporary.name).resolve()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        # `test-app` runs the engine, CBZ, core and RAR packages' own suites,
        # and the vendored PDFium hook's, after the app suite, so the fixture
        # carries those package directories and a `dart` stub: the real
        # toolchain must never run inside the fixture.
        for package in ("shosai_epub", "shosai_cbz", "shosai_core", "shosai_rar"):
            (self.root / "packages" / package).mkdir(parents=True)
        (self.root / "third_party" / "pdfium_dart").mkdir(parents=True)
        scripts = self.root / "scripts"
        scripts.mkdir()
        shutil.copy2(ROOT / "Makefile", self.root / "Makefile")
        self.capture = self.root / "capture"
        self._write_executable(
            self.bin / "flutter",
            'printf "%s\\n" "$SHOSAI_PDFIUM_LIBRARY" "$@" > "$CAPTURE"',
        )
        # The engine leg is recorded separately so the app leg's capture stays
        # exactly the arguments it was invoked with. Each line carries the
        # invocation's directory and arguments, so the record distinguishes the
        # recipe's commands rather than a flattened argument stream.
        self.dart_capture = self.root / "dart-capture"
        self._write_executable(
            self.bin / "dart",
            f'printf "%s|%s\\n" "$PWD" "$*" >> "{self.dart_capture}"',
        )

    def tearDown(self):
        self.temporary.cleanup()

    def _write_executable(self, path: pathlib.Path, body: str):
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(path.stat().st_mode | stat.S_IXUSR)

    def test_flutter_tests_preserve_explicit_pdfium_without_dynamic_loader_path(self):
        environment = os.environ.copy()
        environment.pop("DYLD_LIBRARY_PATH", None)
        environment.update(
            {
                "PATH": f"{self.bin}:{environment['PATH']}",
                "CAPTURE": str(self.capture),
                "SHOSAI_PDFIUM_LIBRARY": "/pinned/libpdfium.dylib",
            }
        )

        result = subprocess.run(
            [self.make, "test-app"],
            cwd=self.root,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.capture.read_text().splitlines(),
            ["/pinned/libpdfium.dylib", "test"],
        )
        # The engine and core package legs run in the same target, each from
        # its package directory, after the app leg.
        packages = self.root / "packages"
        pdfium_dart = self.root / "third_party" / "pdfium_dart"
        self.assertEqual(
            self.dart_capture.read_text().splitlines(),
            [
                f"{packages / 'shosai_epub'}|pub get",
                f"{packages / 'shosai_epub'}|test",
                f"{packages / 'shosai_cbz'}|pub get",
                f"{packages / 'shosai_cbz'}|test",
                f"{packages / 'shosai_core'}|pub get",
                f"{packages / 'shosai_core'}|test",
                f"{packages / 'shosai_rar'}|pub get",
                f"{packages / 'shosai_rar'}|test",
                f"{pdfium_dart}|pub get",
                f"{pdfium_dart}|test",
            ],
        )

    def test_package_test_arguments_reach_every_package(self):
        result = subprocess.run(
            [self.make, "test-packages", "DART_TEST_ARGS=--concurrency=3"],
            cwd=self.root,
            env={**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}"},
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.dart_capture.read_text().splitlines(),
            [
                f"{self.root / package}|{command}"
                for package in (
                    "packages/shosai_epub",
                    "packages/shosai_cbz",
                    "packages/shosai_core",
                    "packages/shosai_rar",
                    "third_party/pdfium_dart",
                )
                for command in ("pub get", "test --concurrency=3")
            ],
        )

    def _run_packaged_target(self, target, command, **variables):
        """Runs `target` with `command` (a fixture path) stubbed to record its
        directory, the variables the packaged run depends on, and arguments."""
        self._write_executable(
            command,
            'printf "%s\\n" "$PWD" "${PDFIUM_PATH-unset}" '
            '"${SHOSAI_PDFIUM_LIBRARY-unset}" "${GDK_BACKEND-unset}" '
            '"${__EGL_VENDOR_LIBRARY_FILENAMES-unset}" "$@" > "$CAPTURE"',
        )
        environment = os.environ.copy()
        environment.pop("__EGL_VENDOR_LIBRARY_FILENAMES", None)
        environment.update(
            {
                "PATH": f"{self.bin}:{environment['PATH']}",
                "CAPTURE": str(self.capture),
                "PDFIUM_PATH": "/environment/pdfium",
                "SHOSAI_PDFIUM_LIBRARY": "/environment/libpdfium.so",
                "GDK_BACKEND": "wayland",
                **variables,
            }
        )
        return subprocess.run(
            [self.make, target],
            cwd=self.root,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_packaged_linux_tests_load_bundled_libraries_on_xvfb(self):
        # xvfb-run's stand-in drops its own options and runs the command.
        self._write_executable(
            self.bin / "xvfb-run",
            'while [ "$1" = -a ] || [ "$1" = -s ]; do\n'
            '  if [ "$1" = -s ]; then shift; fi; shift\n'
            'done\nexec "$@"',
        )
        result = self._run_packaged_target(
            "test-packaged-linux",
            self.bin / "flutter",
            SHOSAI_TEST_EGL_VENDOR="/mesa/50_mesa.json",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.capture.read_text().splitlines(),
            [
                str(self.root),
                "unset",
                "unset",
                "x11",
                "/mesa/50_mesa.json",
                "test",
                "-d",
                "linux",
                "integration_test/packaged_core_test.dart",
            ],
        )

    def test_packaged_linux_tests_need_the_dev_shell_egl_vendor(self):
        result = self._run_packaged_target(
            "test-packaged-linux",
            self.bin / "flutter",
            SHOSAI_TEST_EGL_VENDOR="",
        )

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("run in the Nix dev shell", result.stderr)
        self.assertFalse(self.capture.exists())

    def test_packaged_macos_tests_run_without_pdfium_overrides(self):
        result = self._run_packaged_target(
            "test-packaged-macos",
            self.root / "scripts" / "build-flutter-macos.sh",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.capture.read_text().splitlines(),
            [
                str(self.root),
                "unset",
                "unset",
                "wayland",
                "unset",
                "test",
                "-d",
                "macos",
                "integration_test/packaged_core_test.dart",
            ],
        )

    def test_packaged_android_tests_drive_a_profile_build(self):
        result = self._run_packaged_target(
            "test-packaged-android",
            self.bin / "flutter",
            ANDROID_DEVICE="emulator-5554",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.capture.read_text().splitlines(),
            [
                str(self.root),
                "unset",
                "unset",
                "wayland",
                "unset",
                "drive",
                "--profile",
                "--driver=integration_test/driver.dart",
                "--target=integration_test/packaged_core_test.dart",
                "-d",
                "emulator-5554",
            ],
        )

    def test_aggregate_tests_remain_sequential_with_parallel_make(self):
        overlap = self.root / "overlap"
        lock = self.root / "command-lock"
        guarded_command = "\n".join(
            [
                'if ! mkdir "$LOCK"; then touch "$OVERLAP"; exit 42; fi',
                "sleep 0.05",
                'rmdir "$LOCK"',
            ]
        )
        self._write_executable(self.bin / "flutter", guarded_command)
        # The engine package leg is guarded like every other aggregate command,
        # and marked so the test proves it ran rather than merely not failing.
        dart_marker = self.root / "dart-ran"
        self._write_executable(
            self.bin / "dart",
            f'{guarded_command}\ntouch "{dart_marker}"',
        )
        self._write_executable(self.bin / "python3", guarded_command)
        self._write_executable(
            self.root / "scripts" / "check-l10n-codegen.sh", guarded_command
        )
        environment = os.environ.copy()
        environment.update(
            {
                "PATH": f"{self.bin}:{environment['PATH']}",
                "LOCK": str(lock),
                "OVERLAP": str(overlap),
            }
        )

        result = subprocess.run(
            [self.make, "-j8", "test"],
            cwd=self.root,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(overlap.exists(), "aggregate test commands overlapped")
        self.assertTrue(dart_marker.exists(), "the engine package leg ran")

    def test_macos_smoke_rebuilds_and_verifies_the_complete_app_signature(self):
        makefile = (ROOT / "Makefile").read_text()
        smoke = makefile.split("macos-smoke:", 1)[1].split("\n## ", 1)[0]

        self.assertIn("@set -eu;", smoke)
        self.assertIn("$(MAKE) macos-debug", smoke)
        self.assertEqual(smoke.count("verify_signatures;"), 2)
        self.assertIn("codesign --verify --deep --strict --verbose=2", smoke)


if __name__ == "__main__":
    unittest.main()
