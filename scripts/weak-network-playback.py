"""Local iPad playback fixture: two temporary failures, then slow media."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import time

PORT = 18772
MOVIE = (Path(__file__).resolve().parents[1] / "YatteeTests/SeekColors.mp4").read_bytes()


class Handler(BaseHTTPRequestHandler):
    attempts = 0

    def do_GET(self):
        if self.path.split("?")[0] == "/api/v1/videos/slowNetwork":
            Handler.attempts += 1
            if Handler.attempts <= 2:
                self.send_error(503)
                return
            body = json.dumps({
                "videoId": "slowNetwork", "title": "Slow playback", "author": "Fixture",
                "authorId": "test", "lengthSeconds": 30,
                "formatStreams": [{"url": f"http://127.0.0.1:{PORT}/clip.mp4",
                                   "itag": "18", "type": "video/mp4", "container": "mp4",
                                   "resolution": "360p"}],
            }).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
        elif self.path == "/clip.mp4":
            start = int(self.headers.get("Range", "bytes=0-").split("=")[1].split("-")[0])
            if start >= len(MOVIE):
                self.send_error(416)
                return
            if start == 0:
                time.sleep(12)
            body = MOVIE[start:]
            self.send_response(206 if "Range" in self.headers else 200)
            if "Range" in self.headers:
                self.send_header("Content-Range", f"bytes {start}-{len(MOVIE)-1}/{len(MOVIE)}")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Type", "video/mp4")
        else:
            self.send_error(404)
            return
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
