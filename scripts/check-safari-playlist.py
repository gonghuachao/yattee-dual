"""Save an ordered playlist draft delivered through Yattee's external URL handler."""
from pathlib import Path
import json
import os
import runpy
import sqlite3
import subprocess
import time
import uuid
from urllib.parse import quote, urlencode


def saved_items(container, titles):
    """Return complete lists containing this run's unique title markers."""
    result = {}
    directory = container / "Library" / "Application Support"
    for path in directory.rglob("*"):
        if path.suffix not in (".store", ".sqlite") or not path.is_file():
            continue
        with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=3) as db:
            if not db.execute("SELECT 1 FROM sqlite_master WHERE name='ZLOCALPLAYLISTITEM'").fetchone():
                continue
            groups = db.execute(
                "SELECT DISTINCT ZPLAYLIST FROM ZLOCALPLAYLISTITEM WHERE ZTITLE IN (?,?)", titles
            )
            for (group,) in groups:
                if group is None:
                    continue
                result[f"{path.name}/{group}"] = db.execute(
                    "SELECT ZVIDEOID,ZTITLE,ZSORTORDER FROM ZLOCALPLAYLISTITEM "
                    "WHERE ZPLAYLIST=? ORDER BY ZSORTORDER,Z_PK", (group,)
                ).fetchall()
    return result


def main():
    # Reuse AXe's warm broker, normalized frame matching and distinct tap routes.
    driver = runpy.run_path(str(Path(__file__).with_name("check-safari-share.py")))
    sim, bundle = driver["sim"], driver["bundle"]
    find, tap, tree = driver["find"], driver["tap"], driver["tree"]
    token = uuid.uuid4().hex[:8]
    titles = ["Second choice " + token, "First choice " + token]
    ids = ["zjkBMFhNj_g", "c1UbW3cKGe0"]
    rows = [dict(id=video_id, title=title) for video_id, title in zip(ids, titles)]
    expected = list(zip(ids, titles))
    link = "yattee-dual://recommendation-playlist?" + urlencode(
        {"rows": json.dumps(rows)}, quote_via=quote
    )
    container = Path(subprocess.check_output(
        ["xcrun", "simctl", "get_app_container", sim, bundle, "data"], text=True
    ).strip())
    subprocess.run(["xcrun", "simctl", "terminate", sim, bundle], check=False)
    subprocess.run(["xcrun", "simctl", "launch", sim, bundle, "-AppleLanguages", "(en)",
                    "-AppleLocale", "en_US"], check=True, timeout=90)
    driver["start_broker"]()
    delivered = subprocess.run(["xcrun", "simctl", "openurl", sim, link],
                               text=True, capture_output=True, timeout=90)
    if delivered.returncode:
        print("simctl openurl:", delivered.stderr.strip(), flush=True)
    deadline = time.monotonic() + 150
    editor_seen = False
    last_tap = 0
    last_capture = []
    while time.monotonic() < deadline:
        lists = saved_items(container, titles)
        if any([(i, title) for i, title, _ in items] == expected for items in lists.values()):
            print("Verified new playlist with both imported IDs in selection order:", ids, flush=True)
            return
        nodes = tree()
        last_capture = [(n.get("type"), n.get("AXLabel"), n.get("frame")) for n in nodes
                        if n.get("AXLabel") and driver["onscreen"](n, nodes)]
        # Inspect the actual editor. Each run uses fresh titles that cannot
        # accidentally match a card behind the sheet or an older playlist.
        entries = [find(nodes, title) for title in titles]
        save = find(nodes, "Save")
        if all(entries) and save:
            positions = [n["frame"]["y"] for n in entries]
            if positions[0] >= positions[1]:
                raise RuntimeError(f"Editor received wrong order: {list(zip(titles, positions))}")
            if not editor_seen:
                print("Verified ordered draft in the app editor:", list(zip(titles, positions)), flush=True)
                editor_seen = True
            if time.monotonic() - last_tap > 4:
                tap(save, "Save ordered draft")
                last_tap = time.monotonic()
        elif not editor_seen:
            consent = find(nodes, "Open", "Allow")
            if consent and time.monotonic() - last_tap > 3:
                tap(consent, "Open ordered draft")
                last_tap = time.monotonic()
        time.sleep(0.5)
    evidence = Path(os.environ["RUNNER_TEMP"]) / "legacy-playlist-failure.png"
    try:
        driver["take_screenshot"](evidence)
    except (OSError, subprocess.SubprocessError) as error:
        print("Could not capture failure screenshot:", error, flush=True)
    raise RuntimeError(f"Draft editor seen={editor_seen}; expected={expected}; "
                       f"actual matching playlists={saved_items(container,titles)}; "
                       f"last visible controls={last_capture[:35]}; screenshot={evidence}")


if __name__ == "__main__":
    main()
