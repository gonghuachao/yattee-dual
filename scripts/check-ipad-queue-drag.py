"""Drag an Up Next reorder handle when the hosted iPad test presents its queue."""
import json
import os
from pathlib import Path
import subprocess
import time

sim = os.environ["IPAD_SIMULATOR"]
bundle = "com.gonghuachao.yattee.dual"
evidence = Path(os.environ["RUNNER_TEMP"])


def wait_for_docs():
    docs = None
    while True:
        if docs is None or not docs.is_dir():
            try:
                result = subprocess.run(["xcrun", "simctl", "get_app_container", sim, bundle, "data"],
                                        capture_output=True, text=True, timeout=15)
            except subprocess.TimeoutExpired:
                # The simulator can be busy for minutes during the initial Xcode build.
                print("Simulator container lookup timed out; waiting for installation", flush=True)
                continue
            if result.returncode == 0:
                docs = Path(result.stdout.strip()) / "Documents"
        if docs and (docs / "drag-up-next").is_file():
            return docs
        time.sleep(1)


def main():
    docs = wait_for_docs()
    marker = docs / "drag-up-next"
    proof = docs / "fullscreen-queue-verified"
    drag = json.loads(marker.read_text())
    print(f"Dragging measured UIKit queue grip: {drag}", flush=True)
    (evidence / "ipad-up-next.json").write_text(json.dumps(drag))
    command = ["axe", "drag", "--udid", sim, "--start-x", str(drag["x"]),
               "--start-y", str(drag["fromY"]), "--end-x", str(drag["x"]),
               "--end-y", str(drag["toY"]), "--hold", "0.7"]
    # Give a cold AXe process time to attach. Only the hosted app can attest
    # that UIKit actually moved the row and left playback on the same video.
    deadline = time.monotonic() + 160
    while marker.exists() and time.monotonic() < deadline and not proof.exists():
        try:
            subprocess.run(command, check=True, timeout=90)
        except subprocess.SubprocessError as error:
            print(f"Physical drag command: {error}", flush=True)
        until = min(deadline, time.monotonic() + 6)
        while marker.exists() and time.monotonic() < until and not proof.exists():
            time.sleep(.25)
    if not proof.exists():
        raise RuntimeError("The hosted iPad test did not confirm the physical drag")


if __name__ == "__main__":
    main()
