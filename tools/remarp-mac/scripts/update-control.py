"""CI control with the same app, executable and display name, but its own identity and path."""
import plistlib
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import uuid

from appcast import TEST_EXECUTABLE, TEST_NAME


def exercise(work):
    bundle = "studio.reactive.control." + uuid.uuid4().hex
    contents = work / f"{TEST_NAME}.app/Contents"
    executable = contents / "MacOS" / TEST_EXECUTABLE
    executable.parent.mkdir(parents=True)
    info = dict(CFBundleIdentifier=bundle, CFBundleName=TEST_NAME, CFBundleDisplayName=TEST_NAME,
                CFBundleExecutable=TEST_EXECUTABLE, CFBundlePackageType="APPL", CFBundleVersion="1")
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(["xcrun", "swiftc", "tests/swift/UpdateControl/main.swift", "-o", executable], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", contents.parent], check=True)
    with subprocess.Popen([executable], stdout=subprocess.PIPE, text=True) as control:
        try:
            if not select.select([control.stdout], [], [], 30)[0]:
                raise TimeoutError("Control failed to launch")
            if control.stdout.readline().strip() != f"{control.pid} {bundle}":
                raise RuntimeError("Control registration mismatch")
            print(f"Control ready: {bundle}, PID {control.pid}", flush=True)
            subprocess.run([sys.executable, "-B", "scripts/update-check.py"], check=True)
            if control.poll() is not None:
                raise RuntimeError(f"Same-name control PID {control.pid} exited during the test")
            print(f"PASS control PID {control.pid} survived update and cleanup", flush=True)
        finally:
            if control.poll() is None:
                control.terminate()


with tempfile.TemporaryDirectory() as root:
    exercise(Path(root))
