"""Stage authentic public videos and their captions for hosted iPad playback tests."""
import argparse
import concurrent.futures
import functools
import hashlib
import http.server
import json
import os
import re
import subprocess
import shutil
import tempfile
import tarfile
import time
import urllib.parse
import urllib.request
from pathlib import Path

VIDEO_ID = "zjkBMFhNj_g"
COLD_BREW_ID = "c1UbW3cKGe0"
UPSTREAM = "https://yt.chocolatemoo53.com"
PORT = 18765
BASE = f"http://127.0.0.1:{PORT}"
BLOCK = 2 * 1024 * 1024
ROOT = Path(__file__).resolve().parents[1]
MIRROR_PATH = f"AndrejKarpathy/[1hr Talk] Intro to Large Language Models [{VIDEO_ID}].mp4"
MIRROR_URL = "https://huggingface.co/buckets/chr1ce/VideodrData/resolve/" + urllib.parse.quote(MIRROR_PATH)
MIRROR_SIZE = 139_637_240
MIRROR_SHA256 = "272b1eafaed2b2adfb4ce7efde29bc4d3e7badd971f6ee4edfa89a1eddbbafeb"


def curl(url, *args, timeout=20):
    return subprocess.check_output(
        ["curl", "-fsSL", "--connect-timeout", "5", "--max-time", str(timeout), *args, url],
        stderr=subprocess.DEVNULL, timeout=timeout + 2,
    )


def retry(fn, label, deadline):
    for attempt in range(3):
        if time.monotonic() >= deadline:
            break
        try:
            return fn()
        except (OSError, ValueError, subprocess.SubprocessError):
            if attempt < 2:
                time.sleep(1 + attempt)
    raise RuntimeError(f"Unable to stage {label} after bounded retries")


def download_track(track, dest, deadline):
    url = track["url"]
    total = int(track["clen"])
    remote = urllib.parse.urlsplit(url)
    if not (0 < total <= 160_000_000 and remote.scheme == "https"):
        raise ValueError("Unexpected media format")
    proxy = UPSTREAM + remote.path + "?" + remote.query
    candidates = list(dict.fromkeys([url, proxy]))
    # Some Invidious instances return the complete media file for a Range request.
    # Accept a verified full response as the app's background downloader does.
    for origin in candidates:
        try:
            curl(origin, "--output", str(dest), "--max-filesize", str(total), timeout=40)
            if dest.stat().st_size == total:
                with dest.open("rb") as f:
                    if f.read(8)[4:] == b"ftyp":
                        print(f"Staged complete itag {track['itag']}, {total} bytes", flush=True)
                        return
        except (OSError, subprocess.SubprocessError):
            pass
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp, dest.open("wb") as output:
        headers = Path(tmp) / "headers"
        part = Path(tmp) / "part"
        for start in range(0, total, BLOCK):
            end = min(start + BLOCK, total) - 1

            def read_range():
                # Keep using whichever origin served the previous verified range.
                for origin in list(candidates):
                    try:
                        curl(origin, "--range", f"{start}-{end}", "--max-filesize", str(BLOCK),
                             "--dump-header", str(headers), "--output", str(part), timeout=15)
                        ranges = re.findall(r"(?im)^content-range:\s*bytes (\d+)-(\d+)/(\d+)\s*$",
                                            headers.read_text(encoding="latin-1"))
                        if (not ranges or tuple(map(int, ranges[-1])) != (start, end, total)
                                or part.stat().st_size != end - start + 1):
                            continue
                        candidates.remove(origin)
                        candidates.insert(0, origin)
                        return part.read_bytes()
                    except (OSError, subprocess.SubprocessError):
                        continue
                raise ValueError("Unverified media range")

            data = retry(read_range, f"{dest.name} bytes {start}-{end}", deadline)
            if start == 0 and data[4:8] != b"ftyp":
                raise ValueError("The selected stream is not an MP4 container")
            output.write(data)
    print(f"Staged itag {track['itag']}, {total} bytes", flush=True)


def movie_duration(file, size):
    # Read the MP4 movie header without installing a media toolkit on the Xcode runner.
    end = size
    while file.tell() + 8 <= end:
        start = file.tell()
        length = int.from_bytes(file.read(4), "big")
        kind = file.read(4)
        if length == 1:
            length = int.from_bytes(file.read(8), "big")
        if length == 0:
            length = end - start
        if length < file.tell() - start or start + length > end:
            break
        if kind == b"moov":
            end = start + length
        elif kind == b"mvhd":
            version = file.read(1)
            if version not in (b"\x00", b"\x01"):
                break
            width = 4 if version == b"\x00" else 8
            file.seek(3 + 2 * width, 1)
            scale = int.from_bytes(file.read(4), "big")
            ticks = int.from_bytes(file.read(width), "big")
            if scale:
                return ticks / scale
            break
        else:
            file.seek(start + length)
    raise ValueError("Missing MP4 movie header")


def stage_mirror(folder, details):
    # The bucket is mutable. Pin the decoded and inspected AV1/AAC asset by its raw SHA-256.
    # The bucket's Xet identifier is a different digest from the hash of the downloaded MP4.
    path = folder / "video.mp4"
    retry(lambda: curl(MIRROR_URL, "--max-filesize", str(MIRROR_SIZE), "--output", str(path), timeout=120),
          "public lecture mirror", time.monotonic() + 260)
    if path.stat().st_size != MIRROR_SIZE:
        raise ValueError("Incomplete mirrored lecture")
    digest = hashlib.sha256()
    with path.open("rb") as file:
        duration = movie_duration(file, MIRROR_SIZE)
        file.seek(0)
        for block in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != MIRROR_SHA256 or abs(duration - int(details["lengthSeconds"])) > 1:
        raise ValueError("Mirrored lecture failed source hash or duration verification")
    (folder / "audio.m4a").unlink(missing_ok=True)
    details["adaptiveFormats"] = []
    details["formatStreams"] = [{
        "url": BASE + "/video.mp4", "container": "mp4", "encoding": "av1",
        "type": 'video/mp4; codecs="av01, mp4a.40.2"', "resolution": "1080p", "size": "1920x1080", "fps": 30,
    }]
    print(f"Staged verified muxed mirror for {VIDEO_ID}: {MIRROR_SIZE} bytes, {duration:.3f}s", flush=True)


def stage_original_media(folder, details, deadline, media_prefix):
    formats = details.get("adaptiveFormats", [])
    video = next((item for item in formats if str(item["itag"]) == "134"), None)
    audio = [item for item in formats if str(item["itag"]) == "140"]
    def audio_priority(item):
        tags = urllib.parse.unquote(item["url"])
        return ("lang=en" not in tags and not (item.get("audioTrack") or {}).get("audioIsDefault"), "drc=1" in tags)

    if video and audio:
        selected = [(video, "video.mp4"), (min(audio, key=audio_priority), "audio.m4a")]
        details["adaptiveFormats"] = [item for item, _ in selected]
        details["formatStreams"] = []
    else:
        muxed = next((item for item in details.get("formatStreams", []) if str(item["itag"]) == "18"), None)
        if not muxed:
            raise ValueError("No 360p AVC video/AAC audio or muxed MP4")
        muxed.setdefault("clen", urllib.parse.parse_qs(urllib.parse.urlsplit(muxed["url"]).query).get("clen", [0])[0])
        selected = [(muxed, "video.mp4")]
        details["adaptiveFormats"] = []
        details["formatStreams"] = [muxed]

    with concurrent.futures.ThreadPoolExecutor(max_workers=len(selected)) as pool:
        jobs = [pool.submit(download_track, item, folder / filename, deadline) for item, filename in selected]
        for future in jobs:
            future.result()
    for item, filename in selected:
        item["url"] = BASE + media_prefix + "/" + filename


def prepare_video(folder, video_id, translator):
    folder.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + 420
    details = retry(lambda: json.loads(curl(f"{UPSTREAM}/api/v1/videos/{video_id}")), f"{video_id} metadata", deadline)
    duration = int(details["lengthSeconds"])
    if details.get("videoId") != video_id or (video_id == VIDEO_ID and duration < 1800) or duration <= 0:
        raise ValueError("Wrong source video")
    en = next(track for track in details["captions"] if track["language_code"].split("-")[0] == "en")
    source = urllib.parse.urljoin(UPSTREAM, en["url"])
    def fetch_captions():
        body = curl(source, "--max-filesize", "6000000")
        if not body.startswith(b"WEBVTT") or b"-->" not in body:
            raise ValueError("Missing English transcript")
        (folder / "en.vtt").write_bytes(body)

    retry(fetch_captions, "English captions", deadline)
    try:
        stage_original_media(folder, details, deadline, "" if video_id == VIDEO_ID else "/" + video_id)
    except (OSError, ValueError, RuntimeError) as error:
        if video_id != VIDEO_ID:
            raise
        print(f"Original streams unavailable ({error}). Loading the verified mirror.", flush=True)
        stage_mirror(folder, details)
    # Match the full opening and closing transcript against this video's duration.
    subprocess.run([translator, folder / "en.vtt", folder / "zh.vtt", str(duration)], check=True, timeout=240)
    captions = f"/api/v1/captions/{video_id}"
    details["captions"] = [
        dict(en, url=captions + "?lang=en"),
        {"label": "Simplified Chinese (Google translation)", "language_code": "zh-Hans", "url": captions + "?lang=zh-Hans"},
    ]
    for key in ["dashUrl", "hlsUrl", "storyboards", "recommendedVideos"]:
        details.pop(key, None)
    (folder / "details.json").write_text(json.dumps(details), encoding="utf-8")
    print(f"Ready: {details['title']}, {details['lengthSeconds']} seconds", flush=True)


def prepare(folder):
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        exe = Path(tmp) / "translate"
        source_files = [ROOT / "scripts/stage-lecture-captions.swift"]
        source_files += [ROOT / f"Yattee/Services/Player/{name}.swift" for name in
                         ["BilingualSubtitleDocument", "GoogleSubtitleTranslation", "YouTubeTranslatedCaptions"]]
        source_files += [ROOT / f"Yattee/Models/{name}.swift" for name in ["Caption", "DualSubtitlePreferences"]]
        source_files += sorted((ROOT / "Yattee/ThirdParty/YouTubeTranscript").glob("*.swift"))
        subprocess.run(["xcrun", "swiftc", "-whole-module-optimization", "-swift-version", "6", *source_files, "-o", exe], check=True, timeout=420)
        prepare_video(folder, VIDEO_ID, exe)
        try:
            prepare_video(folder / COLD_BREW_ID, COLD_BREW_ID, exe)
        except (OSError, ValueError, RuntimeError, LookupError, subprocess.SubprocessError) as error:
            print(f"Could not stage cold brew ({error}). Its tests will request the public source.", flush=True)


def import_media(folder):
    # Only a repository owner can supply the asset and the ephemeral passphrase.
    # The passphrase and expected archive digest travel via a masked CI secret.
    asset = os.environ["MEDIA_ASSET"]
    if not re.fullmatch(r"[0-9]{1,24}", asset):
        raise ValueError("Invalid asset ID")
    access = json.loads(os.environ.pop("MEDIA_KEY"))
    if access["asset"] != asset:
        raise ValueError("Temporary media grant is for another asset")
    password, expected = access["password"], access["digest"]
    location = urllib.parse.urlsplit(access["location"])
    if location.scheme != "https" or location.hostname not in {"release-assets.githubusercontent.com", "objects.githubusercontent.com"}:
        raise ValueError("Unexpected asset storage host")
    if not re.fullmatch(r"[0-9a-f]{64}", password) or not re.fullmatch(r"[0-9a-f]{64}", expected):
        raise ValueError("Missing temporary test-media credentials")
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        sealed, archive = Path(tmp) / "sealed", Path(tmp) / "media.tar"
        with urllib.request.urlopen(access["location"], timeout=120) as response, sealed.open("wb") as output:
            if not 0 < int(response.headers["Content-Length"]) < 350_000_000:
                raise ValueError("Unexpected encrypted media size")
            shutil.copyfileobj(response, output)
        subprocess.run(["openssl", "enc", "-d", "-aes-256-cbc", "-pbkdf2", "-iter", "200000",
                        "-pass", "env:MEDIA_PASSWORD", "-in", sealed, "-out", archive],
                       env={**os.environ, "MEDIA_PASSWORD": password}, check=True)
        with archive.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != expected:
                raise ValueError("Test media archive digest mismatch")
        files = {"details.json", "video.mp4", "audio.m4a", "en.vtt", "zh.vtt"}
        allowed = files | {COLD_BREW_ID + "/" + name for name in files}
        with tarfile.open(archive) as tar:
            for member in tar:
                if not member.isfile() or member.name not in allowed or member.size > 160_000_000:
                    raise ValueError("Unexpected item in the test archive")
                tar.extract(member, folder, filter="data")
    for video_id in [VIDEO_ID, COLD_BREW_ID]:
        source = folder if video_id == VIDEO_ID else folder / video_id
        data = json.loads((source / "details.json").read_text())
        if data["videoId"] != video_id or not (source / "video.mp4").is_file():
            raise ValueError("Prepared test media is incomplete")
        print(f"Verified temporary media for {video_id}, {data['lengthSeconds']} seconds", flush=True)


class Handler(http.server.BaseHTTPRequestHandler):
    def __init__(self, *args, folder, **kwargs):
        self.folder = folder
        super().__init__(*args, **kwargs)

    def do_HEAD(self):
        self.respond(False)

    def do_GET(self):
        self.respond(True)

    def respond(self, send_body):
        request = urllib.parse.urlsplit(self.path)
        paths = {"/health": ("details.json", "application/json")}
        caption_folders = {}
        for video_id in (VIDEO_ID, COLD_BREW_ID):
            prefix = "" if video_id == VIDEO_ID else video_id + "/"
            paths[f"/api/v1/videos/{video_id}"] = (prefix + "details.json", "application/json")
            for asset, mime in (("video.mp4", "video/mp4"), ("audio.m4a", "audio/mp4")):
                paths["/" + prefix + asset] = (prefix + asset, mime)
            for route in ("/api/v1/captions/", "/companion/api/v1/captions/"):
                caption_folders[route + video_id] = prefix
        if request.path in caption_folders:
            query = urllib.parse.parse_qs(request.query)
            lang = query.get("tlang", query.get("lang", ["en"]))[0]
            if lang not in ("zh-Hans", "en"):
                self.send_error(404)
                return
            name, mime = caption_folders[request.path] + ("zh.vtt" if lang == "zh-Hans" else "en.vtt"), "text/vtt; charset=utf-8"
        elif request.path in paths:
            name, mime = paths[request.path]
        else:
            self.send_error(404)
            return
        path = self.folder / name
        if not path.is_file():
            self.send_error(404)
            return
        size = path.stat().st_size
        first, last = 0, size - 1
        value = self.headers.get("Range")
        if value is not None:
            match = re.fullmatch(r"bytes=(\d*)-(\d*)", value)
            if match and any(match.groups()):
                low, high = match.groups()
                first = int(low) if low else max(0, size - int(high))
                last = min(last, int(high)) if low and high else last
            else:
                first = size
            if first > last:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.end_headers()
                return
        self.send_response(206 if value is not None else 200)
        self.send_header("Content-Type", mime)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(last - first + 1))
        if value is not None:
            self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
        self.end_headers()
        if send_body:
            with path.open("rb") as f:
                f.seek(first)
                remaining = last - first + 1
                try:
                    while remaining:
                        block = f.read(min(remaining, 64 * 1024))
                        if not block:
                            break
                        self.wfile.write(block)
                        remaining -= len(block)
                except (BrokenPipeError, ConnectionResetError):
                    pass  # Normal when mpv seeks and closes a previous range.


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("prepare", "import", "serve"))
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    if args.action == "prepare":
        prepare(args.folder)
    elif args.action == "import":
        import_media(args.folder)
    else:
        if not (args.folder / "details.json").is_file():
            raise SystemExit("Stage the lecture before starting the HTTP server")
        handler = functools.partial(Handler, folder=args.folder)
        with http.server.ThreadingHTTPServer(("127.0.0.1", PORT), handler) as server:
            server.serve_forever()
