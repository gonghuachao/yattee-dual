"""Drag an Up Next reorder handle when the hosted iPad test presents its queue."""
import json
import os
from pathlib import Path
import subprocess
import time

sim = os.environ["IPAD_SIMULATOR"]
bundle = "com.gonghuachao.yattee.dual"
evidence = Path(os.environ["RUNNER_TEMP"])


def nodes_with_parents(node, parents=()):
    if isinstance(node, list):
        for child in node:
            yield from nodes_with_parents(child, parents)
    elif isinstance(node, dict):
        if isinstance(node.get("frame"), dict):
            yield node, parents
            parents = (*parents, node)
        for key, child in node.items():
            if key != "frame" and isinstance(child, (dict, list)):
                yield from nodes_with_parents(child, parents)


def midpoint_y(frame):
    return frame["y"] + frame["height"] / 2


def drag_from_tree(tree, row_ids, attempt):
    nodes = list(nodes_with_parents(tree))
    rows = []
    for row_id, title in zip(row_ids, ("First upcoming video", "Second upcoming video")):
        match = next(((n, parents) for n, parents in nodes
                      if n.get("AXUniqueId") == "queue.upNext." + row_id), None)
        if not match:
            match = next(((n, parents) for n, parents in nodes
                          if title in (n.get("AXLabel") or "") and "reorder" not in (n.get("AXLabel") or "").lower()), None)
        if not match:
            return
        rows.append(match)
    first_y, second_y = [midpoint_y(n["frame"]) for n, _ in rows]
    if first_y >= second_y:
        return
    node, parents = rows[1]
    # UIKit versions expose the native reorder control either as a separate
    # accessibility element or inside the cell's trailing accessory area.
    handle = next((n["frame"] for n, _ in nodes
                   if "reorder" in (n.get("AXLabel") or "").lower()
                   and abs(midpoint_y(n["frame"]) - second_y) < 12
                   and 0 < n["frame"]["width"] < 95), None)
    if handle:
        x = handle["x"] + handle["width"] / 2
    else:
        frame = next((p["frame"] for p in reversed(parents)
                      if p.get("type") == "Cell"), None)
        row = node["frame"]
        if frame:
            x = frame["x"] + frame["width"] - (20, 26, 34)[attempt % 3]
        else:
            # Some SwiftUI accessibility trees expose just the row button.
            # Its trailing bound can include or end just before the handle.
            x = row["x"] + row["width"] + (-20, 20, 32)[attempt % 3]
    print(f"Dragging Up Next at ({x:.0f}, {second_y:.0f}) to y={first_y - 8:.0f}", flush=True)
    subprocess.run(["axe", "drag", "--udid", sim, "--start-x", str(round(x)),
                    "--start-y", str(round(second_y)), "--end-x", str(round(x)),
                    "--end-y", str(round(first_y - 8)), "--hold", "0.7"], check=True, timeout=12)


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


def capture_queue(tree, stage):
    (evidence / f"ipad-up-next-{stage}.json").write_text(json.dumps(tree))
    try:
        subprocess.run(["xcrun", "simctl", "io", sim, "screenshot",
                        str(evidence / f"ipad-up-next-{stage}.png")], capture_output=True, timeout=4)
    except subprocess.TimeoutExpired:
        pass
    geometry = []
    for node, _ in nodes_with_parents(tree):
        label = node.get("AXLabel") or ""
        identifier = node.get("AXUniqueId") or ""
        if ("upcoming" in label.lower() or "reorder" in label.lower()
                or identifier.startswith("queue.upNext.") or node.get("type") == "Cell"):
            geometry.append((node.get("type"), label[:100], identifier, node["frame"]))
    print(f"Up Next AX ({stage}): {json.dumps(geometry[:16])}", flush=True)


def main():
    docs = wait_for_docs()
    row_ids = json.loads((docs / "drag-up-next").read_text())
    print("Hosted test requested a physical Up Next drag", flush=True)
    deadline = time.monotonic() + 65
    attempt = 0
    while time.monotonic() < deadline:
        if (docs / "fullscreen-queue-verified").is_file():
            return
        try:
            result = subprocess.run(["axe", "describe-ui", "--udid", sim], capture_output=True,
                                    text=True, timeout=8, check=True)
            tree = json.loads(result.stdout)
            (evidence / "ipad-up-next.json").write_text(result.stdout)
            if attempt in (1, 5, 12):
                capture_queue(tree, str(attempt))
            drag_from_tree(tree, row_ids, attempt)
        except (subprocess.SubprocessError, json.JSONDecodeError) as error:
            print(f"Simulator input retry {attempt + 1}: {error}", flush=True)
        attempt += 1
        time.sleep(1)
    raise RuntimeError("The iPad did not confirm dragging the second Up Next row above the first")


if __name__ == "__main__":
    main()
