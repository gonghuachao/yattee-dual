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
        self.docs = None
        self.next_lookup = 0.0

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

    def await_accessibility(self):
        # Loading the AX framework on a fresh simulator may exceed its first
        # deadline. Warm it with reads before starting the timed playback test.
        for attempt in range(3):
            try:
                tree = self.send("describe-ui", "--minimal-keys")
                if any(elements(tree)):
                    return
            except RuntimeError as error:
                if "preparation deadline" not in str(error).lower():
                    raise
            time.sleep(1)
        raise RuntimeError("Simulator accessibility did not return a readable screen")

    @contextlib.contextmanager
    def session(self):
        self.ready.unlink(missing_ok=True)
        self.process = subprocess.Popen(["axe", "serve", "--udid", self.sim], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, text=True, bufsize=1)
        try:
            initial = self.read_reply("start")
            if initial.get("ready") is not True or initial.get("udid") != self.sim:
                raise RuntimeError("AXe did not attach to the requested simulator")
            # Only the PiP suite needs the system-button transport. The other
            # suites send their first input to controls in the running app.
            if self.mode == "home":
                self.send("button", "home")
            else:
                self.send("displays")
                self.await_accessibility()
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

    def marker(self, name):
        # XCTest can reinstall the application while the old container still
        # exists. Refresh the authoritative path until the new host signals.
        if time.monotonic() >= self.next_lookup:
            try:
                path = simctl("get_app_container", self.sim, APP, "data", timeout=8).stdout.strip()
                current = Path(path) / "Documents" if path else None
                if current != self.docs and current is not None:
                    print(f"Observing {self.mode} markers in {current}", flush=True)
                self.docs = current
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                self.docs = None
            self.next_lookup = time.monotonic() + 1
        if self.docs is not None:
            file = self.docs / name
            if self.fresh(file):
                return file
        return None

    def fresh(self, file):
        try:
            return file.stat().st_mtime >= self.started
        except FileNotFoundError:
            return False

    def wait_for(self, name, timeout):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            file = self.marker(name)
            if file is not None:
                return file
            time.sleep(0.15)
        raise TimeoutError(f"Missing hosted app marker {name}")

    def screenshot(self, name):
        simctl("io", self.sim, "screenshot", str(self.output / name), timeout=40)


def drag_queue(driver):
    request = driver.wait_for("drag-up-next", 180)
    drag = json.loads(request.read_text())
    print(f"Dragging measured UIKit queue grip: {drag}", flush=True)
    (driver.output / "ipad-up-next.json").write_text(json.dumps(drag))
    x = str(drag["x"])
    driver.send("drag", "--start-x", x, "--start-y", str(drag["fromY"]), "--end-x", x,
                "--end-y", str(drag["toY"]), "--hold", "0.7", "--duration", "0.6", "--steps", "16")
    # Never drag twice: a second gesture could move a different row.
    driver.wait_for("fullscreen-queue-verified", 160)


def elements(tree):
    if isinstance(tree, list):
        for child in tree:
            yield from elements(child)
    elif isinstance(tree, dict):
        if tree.get("type") or tree.get("role") or tree.get("AXUniqueId"):
            yield tree
        for child in tree.values():
            if isinstance(child, (dict, list)):
                yield from elements(child)


def download_target(tree, identifier):
    nodes = list(elements(tree))
    def visible(node):
        frame = node.get("frame", {})
        return (node.get("enabled") is not False and node.get("visible") is not False
                and frame.get("width", 0) > 0 and frame.get("height", 0) > 0)
    titles = {"downloads", "下载", "下載"}
    if not any(visible(n) and (n.get("AXLabel") or "").strip().casefold() in titles for n in nodes):
        return None
    return next((n for n in nodes if visible(n) and n.get("AXUniqueId") == identifier), None)


def tap_download(driver, request):
    download_id = request.read_text().strip()
    identifier = "download.play." + download_id
    driver.send("tap", "--id", identifier, "--wait-timeout", "15", "--tap-style", "simulator")
    # Only the test host can verify the selected local video, audio and captions.
    # A successful AXe send sometimes lands during the navigation animation.
    deadline = time.monotonic() + 72
    attempt = 0
    next_inspection = time.monotonic() + 5
    while time.monotonic() < deadline:
        if driver.marker("offline-verified"):
            return
        if driver.marker("offline-source-opened"):
            break
        if attempt < 3 and time.monotonic() >= next_inspection:
            attempt += 1
            stem = f"offline-download-{attempt}"
            tree = driver.send("describe-ui", "--minimal-keys")
            (driver.output / (stem + "-tree.json")).write_text(json.dumps(tree, ensure_ascii=False))
            driver.screenshot(stem + ".png")
            row = download_target(tree, identifier)
            if row:
                frame = row["frame"]
                # Try the thumbnail first, then the text inside this very row.
                dx = min(48, frame["width"] / 4) if attempt == 1 else frame["width"] * 0.55
                x, y = round(frame["x"] + dx), round(frame["y"] + frame["height"] / 2)
                hit = driver.send("describe-ui", "--point", f"{x},{y}")
                (driver.output / (stem + "-hit.json")).write_text(json.dumps(hit, ensure_ascii=False))
                row_ids = {node["AXUniqueId"] for node in elements(row) if node.get("AXUniqueId")}
                row_labels = {node["AXLabel"] for node in elements(row)
                              if "cold brew" in (node.get("AXLabel") or "").casefold()}
                matches = any(node.get("AXUniqueId") in row_ids or node.get("AXLabel") in row_labels
                              for node in elements(hit))
                if (matches and driver.marker("tap-completed-download") == request
                        and request.read_text().strip() == download_id and not driver.marker("offline-source-opened") and not driver.marker("offline-verified")):
                    print(f"Downloads still shows {identifier} at verified hit {x},{y}", flush=True)
                    driver.send("tap", "-x", str(x), "-y", str(y), "--tap-style", "physical")
            next_inspection = time.monotonic() + 6
        time.sleep(0.2)
    driver.wait_for("offline-verified", 25)


def tap_offline(driver):
    tap_download(driver, driver.wait_for("tap-completed-download", 360))


def tap_videos(driver):
    # The cue and shelf are in this hosted process. Start listening to its
    # Documents immediately after the fresh marker resolves, before the tap.
    docs = driver.wait_for("tap-cold-brew", 240).parent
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
        driver.send("tap", "--label", "The Cold Brew Recipe You Should Be Making", "--wait-timeout", "15", "--tap-style", "simulator")
        if driver.mode == "taps":
            tap_download(driver, driver.wait_for("tap-completed-download", 720))
        else:
            driver.wait_for("cold-brew-verified", 120)
    finally:
        stop.set()
        preview.join(timeout=42)


def press_home(driver):
    docs = driver.wait_for("press-home-for-pip", 180).parent
    driver.send("button", "home")
    time.sleep(4)
    try:
        driver.screenshot("system-pip-home.png")
    finally:
        simctl("launch", driver.sim, APP)
        (docs / "returned-from-pip-home").touch()


def swipe_player_sides(driver):
    for side in ("volume", "brightness"):
        drag = json.loads(driver.wait_for("swipe-" + side, 120).read_text())
        x = str(drag["x"])
        driver.send("drag", "--start-x", x, "--start-y", str(drag["fromY"]), "--end-x", x,
                    "--end-y", str(drag["toY"]), "--duration", "0.5", "--steps", "16")
    driver.wait_for("side-swipes-verified", 90)


def run(mode):
    driver = SimulatorInput(mode)
    with driver.session():
        {"sides": swipe_player_sides, "queue": drag_queue, "taps": tap_videos, "online": tap_videos, "offline": tap_offline, "home": press_home}[mode](driver)


if __name__ == "__main__":
    run(sys.argv[1])
