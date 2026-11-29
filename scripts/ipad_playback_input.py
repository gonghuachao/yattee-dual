"""Drive the hosted iPad tests from one prewarmed, single-device AXe session per suite."""
import contextlib
import json
import os
from pathlib import Path
import select
import shlex
import subprocess
import sys
import threading
import time

APP = "com.gonghuachao.yattee.dual"


def simctl(*args, timeout=30):
    return subprocess.run(["xcrun", "simctl", *args], check=True, capture_output=True,
                          text=True, timeout=timeout)


class SimulatorInput:
    def __init__(self, mode):
        self.mode = mode
        self.sim = os.environ["IPAD_SIMULATOR"]
        self.output = Path(os.environ["RUNNER_TEMP"])
        self.ready = self.output / f"ipad-input-{mode}.ready"
        self.started = time.time()
        self.process = None

    def read_reply(self, action, timeout=90):
        pipe = self.process.stdout
        if not select.select([pipe], [], [], timeout)[0]:
            raise TimeoutError(f"{action}: no AXe receipt within {timeout}s")
        raw = pipe.readline()
        if not raw:
            raise RuntimeError(f"{action}: AXe closed its output")
        reply = json.loads(raw)
        if reply.get("didError"):
            # A refused gesture can have left a held touch. Do not replay, clear
            # AXe's quarantine or switch to another input route on this device.
            raise RuntimeError(f"{action}: {reply.get('error')}")
        return reply["data"]["result"]

    def send(self, *args):
        self.process.stdin.write(shlex.join(args) + "\n")
        self.process.stdin.flush()
        result = self.read_reply(args[0])
        print(f"AXe receipt for {shlex.join(args)}", flush=True)
        return result

    @contextlib.contextmanager
    def session(self):
        self.ready.unlink(missing_ok=True)
        self.process = subprocess.Popen(["axe", "serve", "--udid", self.sim], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, text=True, bufsize=1)
        try:
            initial = self.read_reply("start")
            if initial.get("ready") is not True or initial.get("udid") != self.sim:
                raise RuntimeError("AXe did not attach to the requested simulator")
            # The workflow waits for this handshake before launching XCTest.
            # Read-only requests don't start AXe's HID broker. The physical Home
            # press starts it, and serve keeps the connection warm between inputs.
            self.send("button", "home")
            if self.mode == "taps":
                self.send("describe-ui", "--minimal-keys")
            self.ready.write_text("ready")
            print(f"Simulator input ready for {self.mode}", flush=True)
            yield
        except Exception as error:
            failure = self.output / f"ipad-input-{self.mode}-failure.json"
            failure.write_text(json.dumps({"phase": self.mode, "firstError": str(error)}))
            print(f"Stopping simulator input: {error}", file=sys.stderr, flush=True)
            raise
        finally:
            self.process.stdin.close()
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.terminate()
                try:
                    self.process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    self.process.wait()

    def documents(self):
        deadline = time.monotonic() + 180
        while time.monotonic() < deadline:
            try:
                container = simctl("get_app_container", self.sim, APP, "data", timeout=15).stdout.strip()
                if container and (Path(container) / "Documents").is_dir():
                    return Path(container) / "Documents"
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                pass  # build-for-testing can finish before the first test installs the app
            time.sleep(1)
        raise TimeoutError("The simulator did not install the test host")

    def fresh(self, file):
        try:
            return file.stat().st_mtime >= self.started
        except FileNotFoundError:
            return False

    def wait_for(self, file, timeout):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.fresh(file):
                return
            time.sleep(0.15)
        raise TimeoutError(f"Missing hosted app marker {file.name}")

    def screenshot(self, name):
        simctl("io", self.sim, "screenshot", str(self.output / name), timeout=40)


def drag_queue(driver, docs):
    request = docs / "drag-up-next"
    driver.wait_for(request, 180)
    drag = json.loads(request.read_text())
    print(f"Dragging measured UIKit queue grip: {drag}", flush=True)
    (driver.output / "ipad-up-next.json").write_text(json.dumps(drag))
    x = str(drag["x"])
    driver.send("drag", "--start-x", x, "--start-y", str(drag["fromY"]), "--end-x", x,
                "--end-y", str(drag["toY"]), "--hold", "0.7", "--duration", "0.6", "--steps", "16")
    # Never drag twice: a second gesture could move a different row.
    driver.wait_for(docs / "fullscreen-queue-verified", 160)


def tap_videos(driver, docs):
    # Capture the first cue even if the physical tap's dispatch receipt is slow.
    stop = threading.Event()
    def capture_preview():
        request = docs / "cold-brew-preview-ready"
        while not stop.wait(0.1):
            if driver.fresh(request):
                try:
                    driver.screenshot("cold-brew-bilingual.png")
                    (docs / "cold-brew-preview-taken").touch()
                except (OSError, subprocess.SubprocessError) as error:
                    print(f"Cold brew preview: {error}", file=sys.stderr, flush=True)
                return

    preview = threading.Thread(target=capture_preview, daemon=True)
    preview.start()
    try:
        driver.wait_for(docs / "tap-cold-brew", 240)
        driver.send("tap", "--label", "The Cold Brew Recipe You Should Be Making", "--wait-timeout", "15")
        request = docs / "tap-completed-download"
        driver.wait_for(request, 720)
        driver.send("tap", "--id", "download.play." + request.read_text().strip(), "--wait-timeout", "15")
        driver.wait_for(docs / "offline-verified", 90)
    finally:
        stop.set()
        preview.join(timeout=42)


def press_home(driver, docs):
    driver.wait_for(docs / "press-home-for-pip", 180)
    driver.send("button", "home")
    time.sleep(4)
    try:
        driver.screenshot("system-pip-home.png")
    finally:
        simctl("launch", driver.sim, APP)
        (docs / "returned-from-pip-home").touch()


def run(mode):
    driver = SimulatorInput(mode)
    with driver.session():
        {"queue": drag_queue, "taps": tap_videos, "home": press_home}[mode](driver, driver.documents())


if __name__ == "__main__":
    run(sys.argv[1])
