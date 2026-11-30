"""Run the native verification bundle against a temporary home and sample the process."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time


def fixture(root):
    def data(path, length=8192):
        target = root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(b"V" * length)

    data("Projects/portfolio/node_modules/bundle", 8_200_000)
    data("Projects/sentinel/.venv/lib", 620_000)
    data("Projects/Fixture.app/Contents/Resources/test-data", 4_000_000)
    data("Applications/Fixture.app/Contents/Resources/installed", 12_000_000)
    installed = root / "Applications/Fixture.app/Contents"
    (installed / "MacOS").mkdir()
    executable = installed / "MacOS/fixture"
    executable.write_text("#!/bin/sh\nexit 0\n")
    executable.chmod(0o700)
    with (installed / "Info.plist").open("wb") as info:
        plistlib.dump({
            "CFBundleIdentifier": "org.lastre.ui.fixture",
            "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "fixture",
            "CFBundleDisplayName": "Fixture",
        }, info)
    data(".lmstudio/models/example/model/model.gguf", 6_000_000)
    data("Music/example.mp3", 1_200_000)
    data("Downloads/example.zip", 2_800_000)
    (root / "Projects/portfolio/package.json").write_text("{}")
    data("Projects/sentinel/pyproject.toml", 1024)
    (root / "Projects/sentinel/.venv/pyvenv.cfg").write_text("home = /usr/bin\n")
    data(".cache/uv/archive/package", 5_700_000)
    (root / ".cache/uv/CACHEDIR.TAG").write_text("Signature: 8a477f597d28d172789f06886806bc55\n")
    data("Library/Caches/com.apple.dt.Xcode/sample")
    data("Library/Caches/org.lastre.ui.fixture/sample", 1_800_000)
    data("Library/Caches/unattributed/sample", 880_000)
    for name, folders, files_per_folder in [("Projects", 100, 100), ("Many", 1150, 100)]:
        for index in range(folders):
            folder = root / name / "fixture" / str(index)
            folder.mkdir(parents=True)
            for file in range(files_per_folder):
                (folder / str(file)).write_bytes(b"data")


def wait_for(path, process, timeout=20):
    until = time.monotonic() + timeout
    while not path.exists():
        if process.poll() is not None:
            raise RuntimeError(f"Lastre exited with status {process.returncode}")
        if time.monotonic() >= until:
            raise RuntimeError(f"Timed out waiting for {path.name}")
        time.sleep(0.005)


def restore_test_trash(root):
    for file in (root / "State/Operations").glob("*.json"):
        operation = json.loads(file.read_text())
        source = Path(operation["path"])
        destination = operation.get("destination")
        if source.is_relative_to(root) and destination and not source.exists():
            shutil.move(destination, source)


def run(root, binary, scenario):
    ready = root / "ready"
    ready.unlink(missing_ok=True)
    env = dict(os.environ, LASTRE_TEST_ROOT=str(root))
    if scenario:
        env["LASTRE_TEST_SCENARIO"] = "full"
    started = time.monotonic()
    with (root / "console").open("a") as console:
        process = subprocess.Popen(
            [binary, "-ApplePersistenceIgnoreState", "YES"], env=env, stdout=console, stderr=console
        )
        try:
            wait_for(ready, process)
            elapsed = time.monotonic() - started
            if scenario:
                result = root / "scenario-result"
                wait_for(result, process, timeout=60)
                details = result.read_text()
                print(details, end="" if details.endswith("\n") else "\n", flush=True)
                if details.startswith("FAIL"):
                    raise RuntimeError(details)
            time.sleep(1.5)
            idle = []
            for _ in range(3):
                cpu, rss = subprocess.check_output(
                    ["/bin/ps", "-p", str(process.pid), "-o", "%cpu=", "-o", "rss="], text=True
                ).split()
                idle.append((float(cpu), round(int(rss) / 1024, 1)))
                time.sleep(0.35)
            return elapsed, idle
        finally:
            process.terminate()
            try:
                process.wait(timeout=4)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("--captures", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="Lastre-ui-") as temporary:
        root = Path(temporary).resolve()
        fixture(root)
        try:
            for index in range(4):
                elapsed, usage = run(root, args.binary.resolve(), index == 0)
                label = "initial" if index == 0 else f"reopen {index}"
                print(f"{label}: {elapsed * 1000:.0f} ms | (CPU %, RSS MiB) {usage}", flush=True)
            if args.captures:
                for name in ("home-storage.png", "clean-dev.png", "clean-dev-light.png", "clean-dev-classified.png"):
                    if (root / name).exists():
                        shutil.copy2(root / name, args.captures / name)
        except Exception:
            if args.captures:
                for name in ("home-storage.png", "clean-dev.png", "clean-dev-light.png", "clean-dev-classified.png"):
                    if (root / name).exists():
                        shutil.copy2(root / name, args.captures / name)
            if (root / "failure.png").exists():
                failure = args.binary.resolve().parents[5] / "failure.png"
                shutil.copy2(root / "failure.png", failure)
                print(f"Failure capture: {failure}", flush=True)
            console = root / "console"
            if console.exists():
                print(console.read_text(), flush=True)
            raise
        finally:
            restore_test_trash(root)


if __name__ == "__main__":
    main()
