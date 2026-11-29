"""Drive Mobile Safari, the bundled share extension and the Yattee playlist editor."""
import csv
import functools
import io
import http.server
import json
import os
import struct
from pathlib import Path
import sqlite3
import subprocess
import threading
import time

sim = os.environ["IPAD_SIMULATOR"]
bundle = "com.gonghuachao.yattee.dual"
evidence = Path(os.environ["RUNNER_TEMP"]) / "safari-verification"
evidence.mkdir(exist_ok=True)
labels = ["Second lecture card", "First coffee card"]

def axe(*args, check=True):
    limit = 55 if args[0] == "describe-ui" else 80
    return subprocess.run(["axe", *args, "--udid", sim], capture_output=True, text=True, check=check, timeout=limit)

def tree():
    try:
        data = json.loads(axe("describe-ui").stdout)
    except (subprocess.SubprocessError,ValueError):
        return []
    def flatten(node):
        if isinstance(node, list):
            for child in node:
                yield from flatten(child)
        if isinstance(node, dict):
            yield node
            for value in node.values():
                if isinstance(value,(list,dict)): yield from flatten(value)
    return list(flatten(data))

def tap(node):
    box = node["frame"]
    x, y = box["x"] + box["width"]/2, box["y"] + box["height"]/2
    axe("tap", "-x", str(round(x)), "-y", str(round(y)))

def visible_text(nodes):
    screenshot = evidence/"current.png"
    take_screenshot(screenshot)
    tsv = subprocess.check_output(["tesseract",str(screenshot),"stdout","-l","eng","--psm","11","tsv"],
                                  text=True, stderr=subprocess.DEVNULL)
    lines = {}
    for row in csv.DictReader(io.StringIO(tsv),delimiter="\t",quoting=csv.QUOTE_NONE):
        if row["level"] != "5" or not row["text"].strip(): continue
        key = (row["block_num"], row["par_num"], row["line_num"])
        lines.setdefault(key,[]).append(row)
    px, py = struct.unpack(">II", screenshot.read_bytes()[16:24])
    frame = next((n["frame"] for n in nodes if n.get("type")=="Application"), None)
    if frame:
        w, h = frame["width"], frame["height"]
    else:
        # The selected iPad mini has a 2x display.
        w, h = px/2, py/2
    results=[]
    for words in lines.values():
        left=min(int(r["left"]) for r in words)
        top=min(int(r["top"]) for r in words)
        right=max(int(r["left"])+int(r["width"]) for r in words)
        bottom=max(int(r["top"])+int(r["height"]) for r in words)
        results.append({"AXLabel":" ".join(r["text"] for r in words), "frame":{
            "x":left*w/px,"y":top*h/py,"width":(right-left)*w/px,"height":(bottom-top)*h/py}})
    return results

def wait_for(options, *, click=False, timeout=160):
    stop = time.monotonic() + timeout
    while time.monotonic() < stop:
        nodes = tree()
        for candidates in (nodes, None):
            if candidates is None:
                candidates = visible_text(nodes)
            for option in options:
                match = next((n for n in candidates if n.get("AXLabel")==option and n.get("enabled") is not False and n.get("frame",{}).get("width",0)>0), None)
                if match:
                    if click:
                        print("Tap:", option, flush=True)
                        tap(match)
                    return option
        time.sleep(.5)
    raise RuntimeError("Missing control: "+repr(options))

def take_screenshot(path):
    subprocess.run(["xcrun","simctl","io",sim,"screenshot",str(path)], check=True, capture_output=True,timeout=60)

def capture(name):
    print("Captured", name, flush=True)
    take_screenshot(evidence/(name+".png"))

def open_picker():
    # The first AX query after Safari loads may time out while WebKit is
    # publishing the page tree. The selected portrait iPad mini has a fixed
    # toolbar: its Share button is 120 points from the right edge at y=54.
    # Prefer the actual button frame when Safari supplies it.
    share = next((n for n in tree() if n.get("type")=="Button" and n.get("AXLabel")=="Share"),None)
    if share:
        tap(share)
    else:
        px,py=struct.unpack(">II",(evidence/"01-safari.png").read_bytes()[16:24])
        if (px,py)!=(1488,2266): raise RuntimeError("Cannot locate Share for this simulator size")
        axe("tap","-x","624","-y","54")
    print("Opened Safari share menu",flush=True)
    time.sleep(1)
    for attempt in range(10):
        nodes=tree()
        candidates = nodes + visible_text(nodes)
        activities = [n for n in candidates if (n.get("AXLabel") or "").lower().startswith(("yattee", "open in yattee")) and n.get("type")!="Application"]
        if attempt in (0,4):
            capture("share-menu-"+str(attempt))
            print("Share menu:", [n.get("AXLabel") for n in candidates if n.get("AXLabel")],flush=True)
        if activities:
            tap(activities[0])
            return
        more = next((n for n in candidates if n.get("AXLabel") in ["More","More Apps","More…"] and n.get("frame",{}).get("width",0)>0),None)
        if more: tap(more)
        if not more or attempt % 2:
            time.sleep(.5)
            item = next((n for n in candidates if n.get("AXLabel") in ["Messages","Mail","AirDrop","Notes"] and n.get("frame",{}).get("width",0)>0),None)
            if item:
                box=item["frame"]
                y=str(round(box["y"] + box["height"]/2))
                screen=next((n["frame"]["width"] for n in nodes if n.get("type")=="Application"),744)
                right=min(screen-20,box["x"]+230)
                axe("swipe","--start-x",str(round(right)),"--start-y",y,"--end-x",str(round(right-245)),"--end-y",y,check=False)
        time.sleep(.8)
    raise RuntimeError("Yattee share activity unavailable")

def verify_storage():
    container=Path(subprocess.check_output(["xcrun","simctl","get_app_container",sim,bundle,"data"],text=True).strip())
    for _ in range(15):
        for file in (container/"Library"/"Application Support").rglob("*"):
            if not file.is_file() or file.suffix not in (".store",".sqlite"): continue
            with sqlite3.connect(file.as_uri()+"?mode=ro",uri=True) as db:
                if not db.execute("select count(*) from sqlite_master where name='ZLOCALPLAYLISTITEM'").fetchone()[0]: continue
                rows=db.execute("select ZPLAYLIST,ZTITLE from ZLOCALPLAYLISTITEM where ZTITLE in (?,?) order by ZSORTORDER",labels).fetchall()
                if any([t for group,t in rows if group==parent]==labels for parent,_ in rows if parent):
                    return
        time.sleep(.7)
    raise RuntimeError("Playlist not persisted in selected order")

def run():
    # LaunchServices can report ETIMEDOUT while Safari is still cold-starting.
    # Warm the browser before requesting navigation, then use a DOM-ready
    # signal from the page rather than treating the openurl response as proof.
    subprocess.run(["xcrun","simctl","launch",sim,"com.apple.mobilesafari"], check=False,timeout=90)
    ready = threading.Event()
    class FixturePage(http.server.SimpleHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/ready":
                self.send_response(204)
                self.end_headers()
                ready.set()
            else:
                super().do_GET()
    root=evidence/"fixture"
    root.mkdir(exist_ok=True)
    (root/"index.html").write_text("""<meta name="viewport" content="width=device-width"><title>Recommendation test</title>
    <style>body { font: 24px system-ui; } a { display:block; padding:12px }</style><h1>Recommendation test</h1>
    <a href="https://www.youtube.com/watch?v=c1UbW3cKGe0">First coffee card</a><br>
    <a href="https://www.youtube.com/watch?v=zjkBMFhNj_g">Second lecture card</a><script>addEventListener("load",()=>fetch("/ready"))</script>""")
    with http.server.ThreadingHTTPServer(("127.0.0.1",18764),functools.partial(FixturePage,directory=str(root))) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        for attempt in range(4):
            try:
                subprocess.run(["xcrun","simctl","openurl",sim,"http://127.0.0.1:18764/"], check=False,timeout=65)
            except subprocess.TimeoutExpired:
                pass
            if ready.wait(15):
                break
            nodes=tree()
            button=next((n for n in nodes if n.get("AXLabel") in
                         ("Continue","Not Now","Use Safari","Start Browsing") and n.get("type")=="Button"), None)
            if button: tap(button)
            elif attempt == 1:
                subprocess.run(["xcrun","simctl","terminate",sim,"com.apple.mobilesafari"],check=False)
        else:
            raise RuntimeError("Mobile Safari did not load the local recommendation page")
        capture("01-safari")
        open_picker()
        wait_for(["Import this page to Home"],click=True)
        for _ in range(5):
            action=wait_for(["Import from Safari","Use these Safari recommendations for your Home?","Continue in Yattee Dual","Open","Select videos"])
            if action=="Select videos": break
            if action=="Use these Safari recommendations for your Home?":
                wait_for(["Import from Safari"],click=True)
            else: wait_for([action],click=True)
            time.sleep(.8)
        capture("02-imported-home")
        for label in ["Select videos",*labels,"Arrange"]:
            wait_for([label],click=True)
            time.sleep(.45)
        wait_for(["Save"])
        seen=list(dict.fromkeys(n.get("AXLabel") for n in tree() if n.get("AXLabel") in labels))
        if seen!=labels: raise RuntimeError("Playlist editor order "+repr(seen))
        capture("03-ordered-playlist")
        wait_for(["Save"],click=True)
        verify_storage()
        print("PASS: Safari share, recommendation import, multi-selection, persisted playlist order",flush=True)
def check_topic_sidebar():
    stop = time.monotonic()+60
    while time.monotonic()<stop:
        nodes = tree()
        if any(n.get("AXUniqueId")=="topic.add" for n in nodes):
            if axe("tap","--id","topic.add",check=False).returncode==0:
                break
        control = next((n for n in nodes if (n.get("AXLabel") or "").lower() in
                        ("show sidebar","sidebar","toggle sidebar","show the sidebar") and n.get("type")=="Button"),None)
        if control:
            tap(control)
        else:
            axe("gesture","scroll-down","--until-label","Add topic","--max-swipes","2",check=False)
        time.sleep(1)
    else:
        raise RuntimeError("Topic creation button unavailable in iPad sidebar")
    axe("tap","--id","topic.name","--wait-timeout","8")
    axe("type","Field composition")
    axe("tap","--id","topic.save","--wait-timeout","8")
    wait_for(["Refresh recommendations"])
    wait_for(["Claude model","Sonnet"])
    wait_for(["Field composition"])
    capture("04-topic")
    print("PASS: sidebar topic creation and model selection controls",flush=True)

try:
    run()
    check_topic_sidebar()
except Exception:
    capture("failure")
    (evidence/"failure.json").write_text(json.dumps(tree()))
    raise
