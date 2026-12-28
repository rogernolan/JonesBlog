#!/usr/bin/env python3
"""Local InstaBlog publisher. Readers receive static HTML and image files."""

import argparse
import base64
import hashlib
import hmac
import html
import json
import logging
import os
from pathlib import Path
import re
import secrets
import shutil
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
from urllib.parse import urlencode, urlsplit
import uuid


MAX_UPLOAD = 64 * 1024 * 1024
UUID = r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}"
ASSET = r"[0-9a-f]{64}\.(?:jpg|png)"
WEATHER_MARK = Path(__file__).with_name("apple-weather.png")
MAP_PAGE = Path(__file__).with_name("map.html")
MAP_LINK = re.compile(rb'(<p class="location"><a href=")https://maps\.apple\.com/(?:search|place)\?')
CSS = """:root { color-scheme: light; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif; color: #222; background: #f5f4f0; }
* { box-sizing: border-box; }
body { margin: 0; }
main { max-width: 760px; margin: auto; padding: 32px 20px 60px; }
h1 { font-size: 2rem; overflow-wrap: anywhere; }
article { margin: 24px 0; padding: 24px; border-radius: 18px; background: white; overflow-wrap: anywhere; }
.photos { display: flex; align-items: flex-start; gap: 12px; overflow-x: auto; overflow-y: hidden; overscroll-behavior-x: contain; }
.photos > figure { flex: 0 0 min(300px, calc(100% - 44px)); min-width: 0; margin: 0; }
.photos > figure:only-child { flex-basis: 100%; }
.photos > figure:not(:only-child) > img { aspect-ratio: 4 / 3; object-fit: cover; }
.photos.can-drag > figure { cursor: grab; }
.photos.dragging, .photos.dragging > figure { cursor: grabbing; user-select: none; }
img { display: block; width: 100%; height: auto; border-radius: 12px; }
figcaption { display: inline-block; margin: 8px 0; padding: 5px 10px; background: #efede9; border-radius: 12px; }
.metadata { color: #626262; font-size: .875rem; line-height: 1.6; }
.text { white-space: pre-wrap; line-height: 1.5; }
.location, a { color: #176b3c; }
.map { margin-top: 12px; }
footer { font-size: .8rem; color: #626262; }
footer img { width: 110px; height: 20px; border-radius: 0; margin-bottom: 8px; }
@media (max-width: 480px) { main { padding: 20px 12px 40px; } article { padding: 16px; } }
"""

GALLERY_SCRIPT = """
for (const strip of document.querySelectorAll('.photos')) {
    if (strip.children.length < 2) continue;

    strip.setAttribute('role', 'group');
    strip.setAttribute('aria-label', 'Photo gallery');
    new ResizeObserver(() => {
        const overflows = strip.scrollWidth > strip.clientWidth;
        strip.classList.toggle('can-drag', overflows);
        strip.tabIndex = overflows ? 0 : -1;
    }).observe(strip);

    let drag;
    strip.addEventListener('pointerdown', event => {
        if (event.pointerType !== 'mouse' || event.button !== 0
            || !event.target.closest('figure') || strip.scrollWidth <= strip.clientWidth) return;

        event.preventDefault();
        drag = { id: event.pointerId, x: event.clientX, left: strip.scrollLeft };
        strip.setPointerCapture(drag.id);
        strip.classList.add('dragging');
    });
    strip.addEventListener('pointermove', event => {
        if (drag?.id === event.pointerId) {
            strip.scrollLeft = drag.left + drag.x - event.clientX;
        }
    });
    strip.addEventListener('lostpointercapture', event => {
        if (drag?.id === event.pointerId) {
            drag = undefined;
            strip.classList.remove('dragging');
        }
    });
}
"""
GALLERY_SCRIPT_HASH = base64.b64encode(hashlib.sha256(GALLERY_SCRIPT.encode()).digest()).decode()


def document(title, body):
    # Older posts contain an escaped location label but no map link or coordinates.
    def link_location(match):
        label = match[1]
        query = urlencode({"query": html.unescape(label)})
        return (f'<p class="location"><a href="https://maps.apple.com/search?{query}" '
                f'target="_blank" rel="noopener noreferrer">{label}</a></p>')

    body = re.sub(r'<p class="location">([^<]+)</p>', link_location, body)
    return ('<!doctype html><html lang="en"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1">'
            f'<title>{html.escape(title)}</title><style>{CSS}</style></head>'
            f'<body><main><h1>{html.escape(title)}</h1>{body}'
            '<footer><img src="apple-weather.png" alt="Apple Weather">'
            '<a href="https://developer.apple.com/weatherkit/data-source-attribution/">Weather data sources</a>'
            f'</footer></main><script>{GALLERY_SCRIPT}</script></body></html>')


class PublishError(Exception):
    def __init__(self, status, message):
        self.status = status
        super().__init__(message)


class Publisher:
    def __init__(self, directory):
        self.directory = Path(directory)
        self.directory.mkdir(parents=True, exist_ok=True)

    def current(self, blog_id):
        path = self.directory / blog_id / "current" / "manifest.json"
        if not path.exists():
            return {"revision": None, "title": None, "entries": {}}
        return json.loads(path.read_text())

    def manifest(self, blog_id):
        current = self.current(blog_id)
        return {"revision": current["revision"], "title": current["title"],
                "entries": {key: value["fingerprint"] for key, value in current["entries"].items()}}

    def publish(self, blog_id, request):
        if not isinstance(request, dict):
            raise PublishError(400, "Expected a publishing request.")
        current = self.current(blog_id)
        if "expectedRevision" not in request or request["expectedRevision"] != current["revision"]:
            raise PublishError(409, "Another device changed the website. Tap Post again to refresh and retry.")
        title, incoming = request.get("title"), request.get("entries")
        if not isinstance(title, str) or not title.strip() or len(title) > 500:
            raise PublishError(400, "A blog title is required (up to 500 characters).")
        if not isinstance(incoming, list):
            raise PublishError(400, "Entries must be a list.")
        entries = dict(current["entries"])
        assets, seen = {}, set()
        added = updated = unchanged = 0
        for entry in incoming:
            if not isinstance(entry, dict):
                raise PublishError(400, "Invalid entry.")
            entry_id = entry.get("id", "")
            fingerprint = entry.get("fingerprint", "")
            if not isinstance(entry_id, str) or not re.fullmatch(UUID, entry_id) or entry_id in seen:
                raise PublishError(400, "Each entry needs a unique UUID.")
            seen.add(entry_id)
            if not isinstance(fingerprint, str) or not re.fullmatch(r"[0-9a-f]{64}", fingerprint):
                raise PublishError(400, "Invalid entry fingerprint.")
            if not isinstance(entry.get("date"), (int, float)) or not (-62135596800 <= entry["date"] <= 253402300799):
                raise PublishError(400, "Invalid entry date.")
            if not isinstance(entry.get("html"), str) or not entry["html"].strip():
                raise PublishError(400, "Entry HTML is required.")
            if not isinstance(entry.get("assets"), dict):
                raise PublishError(400, "Entry images are required.")
            for name, encoded in entry["assets"].items():
                if not re.fullmatch(ASSET, name) or not isinstance(encoded, str):
                    raise PublishError(400, "Invalid image name.")
                try:
                    data = base64.b64decode(encoded, validate=True)
                except ValueError as error:
                    raise PublishError(400, "Invalid image encoding.") from error
                signature = b"\xff\xd8\xff" if name.endswith(".jpg") else b"\x89PNG\r\n\x1a\n"
                if hashlib.sha256(data).hexdigest() != name.split(".")[0] or not data.startswith(signature):
                    raise PublishError(400, "Image contents do not match their name or format.")
                assets[name] = data
            # Every referenced image must be provided or already present, never a phone-local path.
            for name in re.findall(r'src="assets/([^"<>]+)"', entry["html"]):
                if not re.fullmatch(ASSET, name) or (name not in assets and not (self.directory / blog_id / "assets" / name).is_file()):
                    raise PublishError(400, "An entry image is missing.")
            previous = entries.get(entry_id)
            if previous and previous["fingerprint"] == fingerprint:
                unchanged += 1
                continue
            added += previous is None
            updated += previous is not None
            entries[entry_id] = {key: entry[key] for key in ("fingerprint", "date", "html")}

        if not added and not updated and title == current["title"]:
            return {"added": 0, "updated": 0, "unchanged": unchanged}

        blog = self.directory / blog_id
        asset_directory = blog / "assets"
        asset_directory.mkdir(parents=True, exist_ok=True)
        for name, data in assets.items():
            destination = asset_directory / name
            if not destination.exists():
                temporary = asset_directory / (name + ".tmp")
                temporary.write_bytes(data)
                os.replace(temporary, destination)

        revision = uuid.uuid4().hex
        snapshot = blog / "revisions" / revision
        snapshot.mkdir(parents=True)
        manifest = {"revision": revision, "title": title, "entries": entries}
        body = "\n".join(value["html"] for _, value in sorted(
            entries.items(), key=lambda pair: (pair[1]["date"], pair[0]), reverse=True))
        try:
            (snapshot / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            (snapshot / "index.html").write_text(document(title, body), encoding="utf-8")
            shutil.copyfile(WEATHER_MARK, snapshot / "apple-weather.png")
            # One pointer switches the HTML and manifest together. Interrupted uploads remain invisible.
            pointer = blog / "next"
            pointer.unlink(missing_ok=True)
            pointer.symlink_to(Path("revisions") / revision)
            os.replace(pointer, blog / "current")
        except Exception:
            shutil.rmtree(snapshot)
            raise
        return {"added": added, "updated": updated, "unchanged": unchanged}


class PublishingServer(ThreadingHTTPServer):
    def __init__(self, address, directory, key):
        self.publisher = Publisher(directory)
        self.key = key
        # Serialize writes so the revision check and page replacement stay atomic.
        self.publish_lock = Lock()
        super().__init__(address, Handler)

    def mapkit_token(self):
        try:
            token = (self.publisher.directory / "mapkit-token.txt").read_text().strip()
        except FileNotFoundError:
            return None
        return token if re.fullmatch(r"[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+){2}", token) else None


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(30)

    def reply(self, status, data, content_type="application/json", *, map_nonce=None):
        if content_type == "application/json":
            data = json.dumps(data).encode()
        elif isinstance(data, str):
            data = data.encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache")
        self.send_header("X-Content-Type-Options", "nosniff")
        restrictions = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; "
        if map_nonce:
            apple = "https://*.apple-mapkit.com"
            policy = (f"script-src 'nonce-{map_nonce}' 'wasm-unsafe-eval'; "
                      f"style-src 'nonce-{map_nonce}'; img-src {apple} blob:; "
                      f"connect-src {apple} blob:; worker-src {apple} blob:; frame-src {apple}")
        else:
            policy = (f"script-src 'sha256-{GALLERY_SCRIPT_HASH}'; "
                      "img-src 'self'; style-src 'unsafe-inline'")
        self.send_header("Content-Security-Policy", restrictions + policy)
        self.end_headers()
        self.wfile.write(data)

    def authorized(self):
        actual = self.headers.get("Authorization", "").encode()
        if hmac.compare_digest(actual, ("Bearer " + self.server.key).encode()):
            return True
        self.reply(401, {"error": "The publishing key was not accepted."})
        return False

    def do_GET(self):
        path = urlsplit(self.path).path
        try:
            if match := re.fullmatch(f"/api/blogs/({UUID})/manifest", path):
                if self.authorized():
                    self.reply(200, self.server.publisher.manifest(match[1]))
            elif path == "/":
                links = []
                for blog in sorted(self.server.publisher.directory.iterdir()):
                    if re.fullmatch(UUID, blog.name):
                        title = self.server.publisher.current(blog.name)["title"]
                        if title:
                            links.append(f'<p><a href="/blogs/{blog.name}/">{html.escape(title)}</a></p>')
                self.reply(200, document("InstaBlog", "".join(links) or "<p>No entries have been published yet.</p>"), "text/html; charset=utf-8")
            elif re.fullmatch(f"(?:/blogs/{UUID})?/apple-weather.png", path):
                self.reply(200, WEATHER_MARK.read_bytes(), "image/png")
            elif path == "/map":
                token = self.server.mapkit_token()
                if token:
                    nonce = secrets.token_urlsafe(18)
                    page = MAP_PAGE.read_text(encoding="utf-8").replace("__NONCE__", nonce)
                    page = page.replace("__MAPKIT_TOKEN__", token)
                    self.reply(200, page, "text/html; charset=utf-8", map_nonce=nonce)
                else:
                    self.reply(503, {"error": "Apple Maps has not been configured on this server."})
            elif match := re.fullmatch(f"/blogs/({UUID})/(?:index.html)?", path):
                data = (self.server.publisher.directory / match[1] / "current" / "index.html").read_bytes()
                if MAP_LINK.search(data) and self.server.mapkit_token():
                    data = MAP_LINK.sub(rb'\g<1>/map?', data)
                self.reply(200, data, "text/html; charset=utf-8")
            elif match := re.fullmatch(f"/blogs/({UUID})/assets/({ASSET})", path):
                data = (self.server.publisher.directory / match[1] / "assets" / match[2]).read_bytes()
                self.reply(200, data, "image/jpeg" if match[2].endswith(".jpg") else "image/png")
            else:
                self.reply(404, {"error": "Not found."})
        except FileNotFoundError:
            self.reply(404, {"error": "Not published yet."})
        except Exception:
            logging.exception("Could not read published content")
            self.reply(500, {"error": "The published content could not be read."})

    def do_POST(self):
        match = re.fullmatch(f"/api/blogs/({UUID})/publish", urlsplit(self.path).path)
        if not match:
            self.reply(404, {"error": "Not found."})
            return
        if not self.authorized():
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_UPLOAD:
                raise PublishError(413, "Publish a smaller date range (maximum upload is 64 MB).")
            raw = self.rfile.read(length)
            if len(raw) != length:
                raise PublishError(400, "The upload was interrupted. Please retry.")
            request = json.loads(raw)
            with self.server.publish_lock:
                result = self.server.publisher.publish(match[1], request)
            self.reply(200, result)
        except PublishError as error:
            logging.warning("Publish rejected: %s", error)
            self.reply(error.status, {"error": str(error)})
        except (ValueError, UnicodeError):
            logging.exception("Invalid publishing request")
            self.reply(400, {"error": "Invalid publishing request."})
        except Exception:
            logging.exception("Publishing failed")
            self.reply(500, {"error": "Publishing failed. Retry to check which entries were saved."})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--data", type=Path, default=Path(__file__).parent / ".local")
    args = parser.parse_args()
    args.data.mkdir(parents=True, exist_ok=True)
    key_path = args.data / "publishing-key.txt"
    if not key_path.exists():
        descriptor = os.open(key_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "w") as file:
            file.write(secrets.token_urlsafe(32))
    key = key_path.read_text().strip()
    if not key:
        parser.error("The publishing key file is empty.")
    server = PublishingServer((args.host, args.port), args.data, key)
    print(f"InstaBlog server listening on {args.host}:{args.port}", flush=True)
    print(f"Publishing key: {key_path.resolve()} (paste its contents into Settings → Configure website)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
