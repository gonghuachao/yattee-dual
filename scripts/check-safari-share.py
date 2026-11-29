"""Drive Mobile Safari, the bundled share extension and the Yattee playlist editor."""
import csv
import functools
import io
import http.server
import json
import os
import atexit
import select
import shlex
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

broker = None
last_screen = []
tap_count = {}


def diagnostic(text):
    print(text, flush=True)


def close_broker():
    global broker
    if broker is not None:
        try:
            broker.stdin.close()
            broker.wait(timeout=2)
        except (OSError, subprocess.TimeoutExpired):
            broker.kill()
            broker.wait()
        broker = None


atexit.register(close_broker)


def start_broker():
    global broker
    close_broker()
    broker = subprocess.Popen(["axe", "serve", "--udid", sim], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True, bufsize=1)
    if not select.select([broker.stdout], [], [], 30)[0] or not broker.stdout.readline().strip():
        close_broker()
        diagnostic("AXe serve did not become ready; using individual CLI calls")
        return
    diagnostic("AXe simulator broker ready")
    axe("displays")


def axe(*args, check=False):
    # Never resend input just because a receipt timed out. Callers reread the
    # screen and retry only while the original control is still present.
    limit = 18 if args[0] == "describe-ui" else 60
    try:
        if broker is not None:
            broker.stdin.write(shlex.join(args)+"\n")
            broker.stdin.flush()
            if not select.select([broker.stdout], [], [], limit)[0]:
                raise subprocess.TimeoutExpired(args, limit)
            envelope = json.loads(broker.stdout.readline())
            error = envelope.get("error", {})
            result = subprocess.CompletedProcess(args, int(bool(envelope.get("didError"))),
                json.dumps(envelope.get("data", {}).get("result")), str(error))
        else:
            result = subprocess.run(["axe", *args, "--udid", sim], capture_output=True,
                                    text=True, timeout=limit)
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        close_broker()
        result = subprocess.CompletedProcess(args, 1, "", str(exc))
    if result.returncode:
        diagnostic(f"AXe {shlex.join(args)}: {result.stderr[-850:]}")
        if check: result.check_returncode()
    return result

def tree():
    try:
        data = json.loads(axe("describe-ui","--minimal-keys").stdout)
    except (subprocess.SubprocessError,ValueError):
        return []
    def flatten(node):
        if isinstance(node, list):
            for child in node:
                yield from flatten(child)
        if isinstance(node, dict):
            if node.get("type") or node.get("role"): yield node
            for value in node.values():
                if isinstance(value,(list,dict)): yield from flatten(value)
    return list(flatten(data))

def tap(node, key=None):
    box = node["frame"]
    x, y = str(round(box["x"]+box["width"]/2)), str(round(box["y"]+box["height"]/2))
    key = key or node.get("AXLabel") or node.get("AXUniqueId") or (x, y)
    attempt = tap_count.get(key, 0)
    tap_count[key] = attempt + 1
    modes = [
        ["tap", "-x", x, "-y", y, "--tap-style", "simulator"],
        ["tap", "-x", x, "-y", y, "--tap-style", "physical"],
        ["tap", "-x", x, "-y", y, "--input-mode", "selected"],
        ["touch", "-x", x, "-y", y, "--down", "--up", "--delay", "0.09"],
    ]
    diagnostic(f"Tap {key!r} at {x},{y} (route {attempt % len(modes) + 1})")
    return axe(*modes[attempt % len(modes)]).returncode == 0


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

def screen():
    global last_screen
    nodes = tree()
    try:
        tokens = visible_text(nodes)
    except (subprocess.SubprocessError, OSError, ValueError) as exc:
        diagnostic(f"OCR: {exc}")
        tokens = []
    last_screen = nodes + tokens
    return last_screen


def bounds(nodes):
    frame = next((n["frame"] for n in nodes if n.get("type") == "Application"), {})
    return frame.get("width", 744), frame.get("height", 1133)


def onscreen(n, nodes):
    b = n.get("frame", {})
    w,h = bounds(nodes)
    return (b.get("width", 0)>0 and b.get("height",0)>0
            and 0 <= b["x"]+b["width"]/2 < w and 0 <= b["y"]+b["height"]/2 < h)


def find(nodes, *options, enabled=True):
    for option in options:
        matches = [n for n in nodes if onscreen(n,nodes) and
                   (not enabled or n.get("enabled") is not False) and
                   option.casefold() in ((n.get("AXLabel") or "").strip().casefold(),
                                         (n.get("AXUniqueId") or "").casefold())]
        if matches:
            return next((n for n in matches if n.get("type") in ("Button","Cell","TextField","Link")),matches[0])
    return None


def wait_screen(predicate, timeout=45):
    deadline = time.monotonic()+timeout
    while time.monotonic()<deadline:
        nodes=screen()
        if predicate(nodes): return nodes
        time.sleep(.5)
    return []


def transition(label, before, after, attempts=5, settle=9):
    for attempt in range(attempts):
        nodes=wait_screen(lambda ns: after(ns) or before(ns), timeout=20)
        if nodes and after(nodes): return nodes
        target = before(nodes)
        if target:
            tap(target,label)
            result=wait_screen(after,timeout=settle)
            if result: return result
            if label=="Safari Share" and attempt in (0,2,5):
                capture("share-tap-pending-"+str(attempt))
            diagnostic(f"{label} still waiting after attempt {attempt+1}")
    raise RuntimeError(f"No verified transition after {label}")


def wait_for(options, *, timeout=55):
    nodes=wait_screen(lambda ns: find(ns,*options),timeout)
    if nodes: return find(nodes,*options)
    raise RuntimeError("Missing control: "+repr(options))


def take_screenshot(path):
    subprocess.run(["xcrun","simctl","io",sim,"screenshot",str(path)], check=True, capture_output=True,timeout=60)

def capture(name):
    take_screenshot(evidence/(name+".png"))
    geometry=[{key:n[key] for key in ("type","AXLabel","AXUniqueId","AXValue","frame","enabled") if key in n}
              for n in last_screen if n.get("AXLabel") or n.get("AXUniqueId") or n.get("type")=="Application"]
    (evidence/(name+".json")).write_text(json.dumps(geometry,ensure_ascii=False))
    diagnostic("Captured "+name)


def activity(nodes):
    return next((n for n in nodes if onscreen(n,nodes) and
                 n["frame"]["y"] > 64 and ((n.get("AXLabel") or "").lower().startswith(("yattee dual share", "open in yattee", "yattee…")) or (n.get("AXLabel") or "").lower() in ("yattee dual", "yattee"))
                 and n.get("type") not in ("Application","Window")),None)


def picker(nodes):
    return find(nodes,"Import this page to Home")


def share_menu(nodes):
    # An empty PopoverDismissRegion alone also exists while Safari is laying
    # out the share sheet. Wait for content before interacting with it.
    return activity(nodes) or find(nodes,"AirDrop","Messages","Mail","Copy","More Apps","Add to Reading List","Apps","More","Get Started","Continue","Allow Once","Allow")


def swipe(x1,y1,x2,y2):
    axe("swipe","--start-x",str(round(x1)),"--start-y",str(round(y1)),
        "--end-x",str(round(x2)),"--end-y",str(round(y2)))


def open_picker():
    def toolbar(nodes):
        share=find(nodes,"Share")
        if share: return share
        # Screen-size fallback is specific to the portrait iPad mini.
        page=find(nodes,"Recommendation test","First coffee card")
        if page and bounds(nodes)==(744,1133):
            return {"frame":{"x":602,"y":32,"width":44,"height":44}}
        return None

    nodes=transition("Safari Share",toolbar,lambda ns: picker(ns) or share_menu(ns),
                     attempts=8,settle=13)
    capture("01a-share-menu")
    last_swipe = 0
    for attempt in range(22):
        if picker(nodes):
            capture("01c-extension")
            return
        consent=find(nodes,"Allow","Allow Once","Continue","Get Started","Not Now")
        if consent and not picker(nodes):
            tap(consent,"Sharing permission")
            time.sleep(1)
            nodes=screen()
            continue
        target=activity(nodes)
        if target:
            tap(target,"Open Yattee share extension")
            if wait_screen(picker,12):
                capture("01c-extension")
                return
        else:
            # First-use sharing prompts can cover the activity grid.
            more=find(nodes,"More Apps","More…","More...")
            if not more: more=find(nodes,"More")
            if more and not find(nodes,"Apps","Favorites","Suggestions"):
                tap(more,"More share apps")
            elif find(nodes,"Apps","Suggestions","Favorites") and not find(nodes,"Copy","Add to Reading List"):
                # Apps sheet: scroll its central app list toward the end.
                section=find(nodes,"Apps","Suggestions","Favorites")
                b=section["frame"]; w,h=bounds(nodes)
                x=min(w-40,max(w*.45,b["x"]+60))
                swipe(x,h*.72,x,h*.38)
            else:
                # Horizontal app strip, distinct from the vertical actions below it.
                icons=[n for n in (find(nodes,k) for k in ("AirDrop","Messages","Mail","Notes","Books","Reminders","Freeform")) if n]
                if icons:
                    b=icons[0]["frame"]; w,h=bounds(nodes)
                    y=b["y"]+b["height"]/2
                    right=min(w-18,max(b["x"]+b["width"]/2+130,
                                         max(n["frame"]["x"]+n["frame"]["width"] for n in icons)-3))
                    left=max(16,right-min(240,w*.35))
                    swipe(right,y,left,y)
                elif more:
                    tap(more,"More share apps")
                elif toolbar(nodes) and not share_menu(nodes) and attempt-last_swipe>2:
                    tap(toolbar(nodes),"Safari Share")
                    last_swipe=attempt
        time.sleep(.9)
        nodes=screen()
        if attempt in (2,7,14):
            capture("01b-share-apps-"+str(attempt))
            diagnostic("Share controls "+repr([n.get("AXLabel") for n in nodes if n.get("AXLabel")][:80]))
    raise RuntimeError("Safari extension picker did not open")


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

def import_into_home():
    trigger = lambda ns: find(ns,"Import this page to Home")
    continue_link = lambda ns: find(ns,"Continue in Yattee Dual")
    consent = lambda ns: find(ns,"Import from Safari")
    home = lambda ns: find(ns,"Select videos") and all(find(ns,title) for title in labels)
    intermediate = lambda ns: home(ns) or consent(ns) or continue_link(ns) or find(ns,"Open","Allow")
    transition("Import this page to Home",trigger,intermediate,settle=15)
    deadline=time.monotonic()+160
    while time.monotonic()<deadline:
        nodes=screen()
        if home(nodes):
            capture("02-imported-home")
            return
        choice=consent(nodes) or find(nodes,"Open","Allow","Continue") or continue_link(nodes)
        if choice:
            tap(choice)
            time.sleep(2)
        else:
            time.sleep(.7)
    raise RuntimeError("Safari recommendations did not reach the app Home")


def editor_order(nodes):
    rows=[find(nodes,title) for title in labels]
    if not all(rows): return []
    return [title for _,title in sorted((n["frame"]["y"],title) for n,title in zip(rows,labels))]


def ordered_playlist():
    selecting=lambda ns: find(ns,"Arrange",enabled=False)
    edit=lambda ns: find(ns,"Save") and find(ns,"Select videos for a playlist","Save and Play")
    home=lambda ns: find(ns,"Select videos")
    for round_number in range(4):
        nodes=transition("Select videos",home,selecting)
        # Selected cards keep their title AX label. The first pick enables
        # Arrange. Verify both picks and their precise order in the editor.
        if any(n.get("AXLabel")=="Arrange" and n.get("enabled") is False for n in nodes):
            transition("Pick second card",lambda ns:find(ns,labels[0]),lambda ns:any(
                n.get("AXLabel")=="Arrange" and n.get("enabled") is True for n in ns),attempts=3,settle=4)
        else:
            tap(wait_for([labels[0]]),"Pick second card")
        time.sleep(.7)
        tap(wait_for([labels[1]]),"Pick first card")
        time.sleep(.8)
        try:
            nodes=transition("Arrange",lambda ns:find(ns,"Arrange"),edit,attempts=2,settle=5)
        except RuntimeError:
            transition("Reset selection",lambda ns:find(ns,"Cancel"),home)
            continue
        if editor_order(nodes)==labels:
            capture("03-ordered-playlist")
            transition("Save playlist",lambda ns:find(ns,"Save"),lambda ns:not edit(ns) and not find(ns,"Save") and (home(ns) or find(ns,*labels)))
            verify_storage()
            return
        diagnostic("Selection did not reach the editor in requested order: "+repr(editor_order(nodes)))
        transition("Close playlist editor",lambda ns:find(ns,"Cancel"),lambda ns:not edit(ns) and (home(ns) or selecting(ns)))
        nodes=screen()
        if not home(nodes):
            transition("Reset selections",lambda ns:find(ns,"Cancel"),home)
    raise RuntimeError("Playlist editor did not show both fixture videos in reverse order")


def run():
    # LaunchServices can report ETIMEDOUT while Safari is still cold-starting.
    # Warm the browser before requesting navigation, then use a DOM-ready
    # signal from the page rather than treating the openurl response as proof.
    start_broker()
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
        import_into_home()
        ordered_playlist()
        print("PASS: Safari share, native extension, Home import and persisted playlist order",flush=True)


def check_topic_sidebar():
    add=lambda ns:find(ns,"topic.add","Add topic")
    field=lambda ns:find(ns,"topic.name","Topic name")
    detail=lambda ns:find(ns,"topic.refresh","Refresh recommendations")
    for _ in range(14):
        nodes=screen()
        if add(nodes):
            nodes=transition("Add topic",add,field)
            break
        control=find(nodes,"Show Sidebar","Toggle sidebar","Sidebar","Show the Sidebar")
        if control and (control.get("AXLabel","").lower().startswith("show") or not (find(nodes,"Sources") and find(nodes,"Settings"))):
            tap(control,"Show sidebar")
        elif find(nodes,"Playlists","Playlists list") and not find(nodes,"Topics","Fitness","Photography","Settings"):
            home=find(nodes,"Home")
            if home: tap(home)
        else:
            w,h=bounds(nodes)
            # Scroll the sidebar column, keeping the Home detail stationary.
            swipe(w*.17,h*.72,w*.17,h*.29)
        time.sleep(.8)
    else:
        raise RuntimeError("Add topic missing from iPad sidebar")
    requested="Field composition"
    for _ in range(4):
        node=field(nodes)
        if not node: raise RuntimeError("Missing topic name field")
        tap(node,"Focus topic name")
        time.sleep(.4)
        # Select all before retrying so a delayed receipt cannot duplicate text.
        axe("key-combo","--modifiers","227","--key","4")
        axe("type",requested)
        nodes=wait_screen(lambda ns: any(n.get("AXValue")==requested or n.get("AXLabel")==requested for n in ns),6)
        if nodes: break
        nodes=screen()
    else: raise RuntimeError("Topic text did not appear")
    transition("Save topic",lambda ns:find(ns,"topic.save","Save"),detail,settle=12)
    wait_for(["topic.model","Claude model","Sonnet"])
    wait_for([requested])
    capture("04-topic")
    print("PASS: sidebar topic creation and model selection controls",flush=True)


if __name__=="__main__":
    try:
        run()
        check_topic_sidebar()
    except Exception:
        try:
            screen()
            capture("failure")
        except Exception as e:
            diagnostic(f"Failure evidence: {e}")
        raise

