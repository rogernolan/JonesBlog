#!/usr/bin/env python3
"""InstaBlog publisher and public website."""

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
from datetime import date, datetime, timezone
from email.utils import formatdate
from html.parser import HTMLParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
from urllib.parse import quote, urlencode, urlsplit
import uuid
from xml.etree import ElementTree


MAX_UPLOAD = 64 * 1024 * 1024
MAX_HEADER_IMAGE = 4 * 1024 * 1024
UUID = r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}"
ASSET = r"[0-9a-f]{64}\.(?:jpg|png)"
WEATHER_MARK = Path(__file__).with_name("apple-weather.png")
MAP_PAGE = Path(__file__).with_name("map.html")
MAP_LINK = re.compile(rb'(<p class="location"><a href=")https://maps\.apple\.com/(?:search|place)\?')
ENTRY_TEXT = re.compile(r'<p class="text">(.*?)</p>', re.DOTALL)
XML_INVALID = re.compile(r"[^\x09\x0a\x0d\x20-\ud7ff\ue000-\ufffd\U00010000-\U0010ffff]")
EMAIL_ATOM = r"[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+"
DOMAIN_LABEL = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
CONTACT_EMAIL = re.compile(rf"{EMAIL_ATOM}(?:\.{EMAIL_ATOM})*@{DOMAIN_LABEL}(?:\.{DOMAIN_LABEL})+")
HOST_PORT = re.compile(r"(?:[A-Za-z0-9][A-Za-z0-9.-]*|\[[0-9A-Fa-f:]+\])(?::[0-9]{1,5})?")
CSS = """:root { color-scheme: light; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif; color: #222; background: #f5f4f0; }
* { box-sizing: border-box; }
body { margin: 0; }
main { --entry-padding: 24px; max-width: 1200px; margin: auto; padding: 0 20px 60px; }
main > header { padding: 10px var(--entry-padding) 24px; border-bottom: 1px solid #adaaa3; }
h1 { margin: 0 0 8px; text-align: center; color: #da781b; font-size: clamp(1.5rem, 4vh, 2rem); overflow-wrap: anywhere; }
.gradient-header h1 { display: grid; place-items: center; min-height: clamp(140px, 24vw, 260px); padding: 24px; margin: 0; border-radius: 12px; color: white; background: linear-gradient(125deg, #17475a, #24345a 56%, #5f315d); }
article { margin: 24px 0; padding: var(--entry-padding); border-radius: 18px; background: white; overflow-wrap: anywhere; }
article + article { position: relative; }
article + article::before { content: ''; position: absolute; top: -13px; inset-inline: 0; border-top: 1px solid #c8c5be; }
.photos { display: flex; align-items: flex-start; gap: 12px; overflow-x: auto; overflow-y: hidden; overscroll-behavior-x: contain; }
.photos > figure { flex: 0 0 min(300px, calc(100% - 44px)); min-width: 0; margin: 0; }
.photos > figure:only-child { flex-basis: 100%; }
.photos > figure:not(:only-child) > img { aspect-ratio: 4 / 3; object-fit: cover; }
.photos.can-drag > figure { cursor: grab; }
.photos img { cursor: zoom-in; }
.photos.dragging, .photos.dragging > figure { cursor: grabbing; user-select: none; }
img { display: block; width: 100%; height: auto; border-radius: 12px; }
figcaption { display: inline-block; margin: 8px 0; padding: 5px 10px; background: #efede9; border-radius: 12px; }
.metadata { color: #626262; font-size: .875rem; line-height: 1.6; }
.text { white-space: pre-wrap; line-height: 1.5; }
.location, a { color: #176b3c; }
.location > a { display: inline-flex; align-items: flex-start; gap: .4em; max-width: 100%; }
.location > a::before {
    content: '';
    flex: none;
    width: .9em;
    height: 1em;
    margin-top: .08em;
    background:
        radial-gradient(circle closest-side, currentColor 90%, transparent) center top / .44em .44em,
        linear-gradient(currentColor, currentColor) center .37em / .1em .42em,
        radial-gradient(ellipse closest-side, transparent 65%, currentColor 75% 90%, transparent) center bottom / 100% .38em;
    background-repeat: no-repeat;
}
.map { margin-top: 12px; }
footer { font-size: .8rem; color: #626262; }
footer img { width: 110px; height: 20px; border-radius: 0; margin-bottom: 8px; }
.gallery-page { height: 100dvh; display: flex; flex-direction: column; background: #171717; }
.gallery-page h1 { margin: 0; padding: 8px; color: white; font-size: 1.125rem; }
.viewer { flex: 1; min-height: 0; display: flex; overflow-x: auto; scroll-snap-type: x mandatory; overscroll-behavior: contain; }
.viewer figure { margin: 0; flex: none; width: 100%; height: 100%; scroll-snap-align: center; display: flex; flex-direction: column; align-items: center; justify-content: center; }
.viewer img { min-height: 0; height: 100%; object-fit: contain; border-radius: 0; }
.viewer.dragging { scroll-snap-type: none; user-select: none; cursor: grabbing; }
.viewer figcaption { flex: none; max-width: 100%; }
@media (max-width: 480px) { main { --entry-padding: 16px; padding: 0 12px 40px; } }
.blog { display: grid; max-width: 1500px; grid-template-columns: minmax(0, 1fr) minmax(0, 4fr); column-gap: 28px; }
.sidebar { display: contents; }
.blog nav { padding-top: 18px; }
.weather-credit { font-size: .625rem; line-height: 1.4; }
.weather-credit img { margin-bottom: 2px; }
@media (min-width: 701px) {
    .blog { grid-template-rows: auto 1fr; padding-bottom: 0; }
    .blog .entries { padding-bottom: 60px; }
    .sidebar { grid-area: 1 / 1 / 3 / 2; display: flex; flex-direction: column; position: sticky; top: 0; align-self: start; height: 100dvh; padding-bottom: 12px; }
    .sidebar nav { overflow-y: auto; }
    .sidebar .weather-credit { margin-top: auto; padding-top: 12px; }
}
.blog nav h1 { text-align: left; }
.blog nav a { display: block; width: fit-content; color: #984b09; }
.blog nav a[href$="rss.xml"], .blog nav .contact-link { font-size: .875rem; }
.blog nav a[href$="rss.xml"] + .contact-link { margin-top: .75rem; }
#contact-error:not(:target) { display: none; }
.blog nav h2 { font-size: 1.18rem; color: #494949; margin: 2.25rem 0 .5rem; }
.blog nav button, .trip-links a { display: block; max-width: 100%; padding: .45rem .6rem; border: 0; background: transparent; color: #984b09; text-align: left; text-decoration: underline; text-underline-offset: .15em; font: inherit; overflow-wrap: anywhere; cursor: pointer; }
.blog nav button[aria-pressed=true], .trip-links a[aria-current=page] { font-weight: bold; background: #e7e4dc; border-radius: .3rem; }
.blog nav select { display: none; max-width: 100%; font: inherit; }
.blog > header, .blog .entries { grid-column: 2; min-width: 0; }
.blog > header h1 { display: none; }
.blog > .gradient-header::before { content: ''; display: block; height: clamp(140px, 24vw, 260px); border-radius: 12px; background: linear-gradient(125deg, #17475a, #24345a 56%, #5f315d); }
.entries section { padding: 24px 0; border-bottom: 1px solid #c8c5be; }
.entries section article { margin: 0; }
.unknown-country { display: inline-block; margin: .5rem var(--entry-padding) 0; color: #70431c; font-size: .9rem; }
@media (max-width: 700px) {
    .blog { display: flex; flex-direction: column; }
    .blog nav { order: -1; padding-bottom: 12px; }
    .blog nav h2 { display: inline; margin-right: .5em; }
    .blog nav select { display: inline-block; }
    .blog nav button { display: none; }
    .sidebar .weather-credit { order: 1; margin-top: 16px; }
    .trip-links { display: flex; flex-wrap: wrap; margin-bottom: .75rem; }
}
"""

GALLERY_SCRIPT = Path(__file__).with_name("gallery.js").read_text(encoding="utf-8")
GALLERY_SCRIPT_HASH = base64.b64encode(hashlib.sha256(GALLERY_SCRIPT.encode()).digest()).decode()


def document(title, body, header_image=None, navigation=""):
    # Older posts contain an escaped location label but no map link or coordinates.
    def link_location(match):
        label = match[1]
        query = urlencode({"query": html.unescape(label)})
        return (f'<p class="location"><a href="https://maps.apple.com/search?{query}" '
                f'target="_blank" rel="noopener noreferrer">{label}</a></p>')

    body = re.sub(r'<p class="location">([^<]+)</p>', link_location, body)
    heading = f'<h1>{html.escape(title)}</h1>'
    if header_image:
        header = f'<header>{heading}<img src="assets/{header_image}" alt=""></header>'
    else:
        header = f'<header class="gradient-header">{heading}</header>'
    credit = ('<footer class="weather-credit"><img src="apple-weather.png" alt="Apple Weather">'
              '<a href="https://developer.apple.com/weatherkit/data-source-attribution/">Weather data sources</a></footer>')
    sidebar = f'<aside class="sidebar">{navigation}{credit}</aside>' if navigation else ''
    return ('<!doctype html><html lang="en"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1">'
            f'<title>{html.escape(title)}</title><style>{CSS}</style></head>'
            f'<body><main class="{"blog" if navigation else "index"}">{header}{sidebar}<div class="entries">' + body +
            ('' if navigation else credit) + f'</div></main><script>{GALLERY_SCRIPT}</script></body></html>')


class ExcerptParser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.parts = []

    def handle_data(self, data):
        self.parts.append(data)

    def handle_starttag(self, tag, attrs):
        if tag in {"br", "div", "p", "article", "li"}:
            self.parts.append(" ")

    def handle_endtag(self, tag):
        if tag in {"div", "p", "article", "li"}:
            self.parts.append(" ")


def excerpt(fragment):
    # The app puts journal text in this paragraph. Older fragments can omit it.
    text = ENTRY_TEXT.search(fragment)
    parser = ExcerptParser()
    parser.feed(text[1] if text else fragment)
    parser.close()
    summary = " ".join(XML_INVALID.sub("", "".join(parser.parts)).split())
    return summary[:239].rstrip() + "…" if len(summary) > 240 else summary


def ordered_entries(entries):
    return sorted(entries.items(), key=lambda pair: (pair[1]["date"], pair[0]), reverse=True)


def entry_fragment(entry_id, fragment):
    anchor = f'entry-{entry_id}'
    if f'id="{anchor}"' in fragment:
        return fragment
    return f'<span id="{anchor}"></span>{fragment}'


def rss_document(publication, blog_url):
    def field(parent, name, value, **attributes):
        ElementTree.SubElement(parent, name, attributes).text = XML_INVALID.sub("", value)

    rss = ElementTree.Element("rss", version="2.0")
    channel = ElementTree.SubElement(rss, "channel")
    field(channel, "title", publication["title"])
    field(channel, "link", blog_url)
    field(channel, "description", "Published journal entries.")
    for entry_id, entry in ordered_entries(publication["entries"]):
        item = ElementTree.SubElement(channel, "item")
        date = datetime.fromtimestamp(entry["date"], timezone.utc)
        summary = excerpt(entry["html"])
        field(item, "title", f"Journal entry · {date:%Y-%m-%d}")
        field(item, "guid", f"urn:uuid:{entry_id}", isPermaLink="false")
        field(item, "link", f"{blog_url}#entry-{entry_id}")
        field(item, "pubDate", formatdate(entry["date"], usegmt=True))
        # RSS readers can interpret descriptions as HTML. Keep the excerpt as text.
        field(item, "description", html.escape(summary or "Journal entry.", quote=False))
    return ElementTree.tostring(rss, encoding="utf-8", xml_declaration=True)


def public_origin(value):
    try:
        url = urlsplit(value)
        if (url.scheme in {"http", "https"} and HOST_PORT.fullmatch(url.netloc)
                and url.path in {"", "/"} and not url.query and not url.fragment
                and url.port != 0):
            return f"{url.scheme}://{url.netloc}"
    except ValueError:
        pass
    raise argparse.ArgumentTypeError("Expected an HTTP or HTTPS origin with no path, query, or credentials.")


class PublishError(Exception):
    def __init__(self, status, message):
        self.status = status
        super().__init__(message)


def blog_page(manifest, feed_path=None):
    countries = set()
    trips = {}
    unknown = 0
    posts = []
    for entry_id, entry in ordered_entries(manifest["entries"]):
        country = entry.get("country") or ""
        if country:
            countries.add(country)
        else:
            unknown += 1
        flag = '' if country else '<span class="unknown-country">Unknown Country</span>'
        fragment = entry_fragment(entry_id, entry["html"])
        trip_id = ""
        if trip := entry.get("trip"):
            trip_id = trip["id"]
            trips[trip_id] = trip["title"]
        posts.append(f'<section data-country="{html.escape(country)}" data-trip="{html.escape(trip_id)}">{fragment}{flag}</section>')

    choices = [("*", "All countries")] + [(c, c) for c in sorted(countries, key=str.casefold)]
    if unknown:
        choices.append(("", f"Unknown Country ({unknown})"))
    buttons, options = [], []
    for value, label in choices:
        value, label = html.escape(value), html.escape(label)
        pressed = "true" if value == "*" else "false"
        buttons.append(f'<button value="{value}" aria-pressed="{pressed}">{label}</button>')
        options.append(f'<option value="{value}">{label}</option>')
    feed_link = f'<a href="{html.escape(feed_path)}">RSS feed</a>' if feed_path else ''
    recipients = manifest.get("contactEmail", "")
    if recipients:
        destination = "mailto:" + ",".join(quote(address.strip(), safe="@") for address in recipients.split(","))
        contact = f'<a class="contact-link" href="{destination}">Contact us</a>'
    else:
        contact = ('<a class="contact-link" href="#contact-error">Contact us</a>'
                   '<p id="contact-error" tabindex="-1">Contact email not configured.</p>')
    trip_links = ['<a href="?" aria-current="page">All posts</a>']
    for trip_id, title in trips.items():
        trip_links.append(f'<a href="?trip={html.escape(trip_id)}" data-trip="{html.escape(trip_id)}">{html.escape(title)}</a>')
    trip_nav = '<h2>Trips</h2><div class="trip-links">' + ''.join(trip_links) + '</div>' if trips else ''
    navigation = (f'<nav aria-label="Journal navigation"><h1>{html.escape(manifest["title"])}</h1>{feed_link}{contact}{trip_nav}<h2 id="countries">Countries</h2>'
                  + ''.join(buttons) + '<select aria-labelledby="countries">' + ''.join(options) + '</select></nav>')
    return document(manifest["title"], "\n".join(posts), manifest.get("headerImage"), navigation)


class Publisher:
    def __init__(self, directory):
        self.directory = Path(directory)
        self.directory.mkdir(parents=True, exist_ok=True)
        # Finish conversion before accepting any public requests. Each blog's
        # active revision is also its durable migration marker.
        for blog in self.directory.iterdir():
            if re.fullmatch(UUID, blog.name):
                current = self.current(blog.name)
                if current["revision"] and not current.get("entryPublishing"):
                    self.publish(blog.name, {"expectedRevision": current["revision"],
                                             "title": current["title"], "entries": []}, reset=True)

    def current(self, blog_id):
        path = self.directory / blog_id / "current" / "manifest.json"
        if not path.exists():
            return {"revision": None, "title": None, "entries": {}}
        return json.loads(path.read_text())

    def manifest(self, blog_id):
        current = self.current(blog_id)
        return {"revision": current["revision"], "title": current["title"],
                "entryPublishing": True,
                "headerImage": current.get("headerImage"),
                "contactEmail": current.get("contactEmail", ""),
                "entryTrips": {key: entry["trip"] for key, entry in current["entries"].items() if entry.get("trip")},
                "entryDays": {key: entry["localDay"] for key, entry in current["entries"].items() if entry.get("localDay")},
                "missingCountries": [key for key, entry in current["entries"].items() if not entry.get("country")],
                "entries": {key: value["fingerprint"] for key, value in current["entries"].items()}}

    def publish(self, blog_id, request, *, reset=False, withdraw=None):
        if not isinstance(request, dict):
            raise PublishError(400, "Expected a publishing request.")
        current = self.current(blog_id)
        if "expectedRevision" not in request or request["expectedRevision"] != current["revision"]:
            raise PublishError(409, "Another device changed the website. Refresh and retry.")
        title, incoming = request.get("title"), request.get("entries")
        if not isinstance(title, str) or not title.strip() or len(title) > 500:
            raise PublishError(400, "A blog title is required (up to 500 characters).")
        if not isinstance(incoming, list):
            raise PublishError(400, "Entries must be a list.")
        contact = request.get("contactEmail", current.get("contactEmail", ""))
        if not isinstance(contact, str):
            raise PublishError(400, "Invalid contact email.")
        if contact:
            addresses = [address.strip(" ") for address in contact.split(",")]
            if not all(CONTACT_EMAIL.fullmatch(address) for address in addresses):
                raise PublishError(400, "Invalid contact email.")
            contact = ", ".join(addresses)
        entries = {} if reset else dict(current["entries"])
        removed = entries.pop(withdraw, None) is not None
        countries = request.get("countries", {})
        if not isinstance(countries, dict):
            raise PublishError(400, "Invalid country updates.")
        filled = 0
        for key, country in countries.items():
            if key not in entries or not isinstance(country, str) or not 1 <= len(country) <= 100:
                raise PublishError(400, "Invalid country update.")
            if not entries[key].get("country"):
                entries[key] = dict(entries[key], country=country)
                filled += 1
        assets, seen = {}, set()
        header_image = current.get("headerImage")
        if "headerImage" in request:
            encoded_header = request["headerImage"]
            header_image = None
            if encoded_header is not None:
                if not isinstance(encoded_header, str) or len(encoded_header) > 4 * ((MAX_HEADER_IMAGE + 2) // 3):
                    raise PublishError(400, "The header image must be a JPEG of at most 4 MB.")
                try:
                    image = base64.b64decode(encoded_header, validate=True)
                except ValueError as error:
                    raise PublishError(400, "Invalid header image encoding.") from error
                if len(image) > MAX_HEADER_IMAGE or not image.startswith(b"\xff\xd8\xff"):
                    raise PublishError(400, "The header image must be a JPEG of at most 4 MB.")
                header_image = hashlib.sha256(image).hexdigest() + ".jpg"
                assets[header_image] = image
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
            local_day = entry.get("localDay")
            if local_day is not None:
                try:
                    if date.fromisoformat(local_day).isoformat() != local_day:
                        raise ValueError
                except (TypeError, ValueError):
                    raise PublishError(400, "Invalid entry local day.")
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
            country = entry.get("country", (previous or {}).get("country", ""))
            if not isinstance(country, str) or len(country) > 100:
                raise PublishError(400, "Invalid country.")
            if previous and local_day is None and previous["date"] == entry["date"]:
                local_day = previous.get("localDay")
            if (previous and previous["fingerprint"] == fingerprint and country == previous.get("country", "")
                    and local_day == previous.get("localDay")):
                unchanged += 1
                continue
            added += previous is None
            updated += previous is not None
            entries[entry_id] = dict(previous or {}, **{key: entry[key] for key in ("fingerprint", "date", "html")})
            entries[entry_id]["country"] = country
            entries[entry_id]["localDay"] = local_day

        trip_updates = request.get("entryTrips", {})
        if not isinstance(trip_updates, dict):
            raise PublishError(400, "Invalid trip updates.")
        trips_changed = False
        for entry_id, trip in trip_updates.items():
            if entry_id not in entries or (trip is not None and not (
                isinstance(trip, dict) and set(trip) == {"id", "title"}
                and isinstance(trip["id"], str) and re.fullmatch(UUID, trip["id"])
                and isinstance(trip["title"], str) and trip["title"].strip()
            )):
                raise PublishError(400, "Invalid published entry trip.")
            if entries[entry_id].get("trip") != trip:
                entries[entry_id] = dict(entries[entry_id], trip=trip)
                trips_changed = True

        if (not reset and not removed and not trips_changed and not filled and not added and not updated and title == current["title"]
                and header_image == current.get("headerImage") and contact == current.get("contactEmail", "")):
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
        manifest = {"entryPublishing": True, "revision": revision, "title": title, "headerImage": header_image,
                    "contactEmail": contact, "entries": entries}
        try:
            (snapshot / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            (snapshot / "index.html").write_text(blog_page(manifest), encoding="utf-8")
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
    def __init__(self, address, directory, key, *, origin=None):
        self.publisher = Publisher(directory)
        self.key = key
        self.origin = origin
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

    def log_message(self, format, *args):
        # The default request log includes untrusted URLs and malformed request lines.
        pass

    def blog_url(self, blog_id):
        origin = self.server.origin
        if origin is None:
            try:
                origin = public_origin("http://" + self.headers.get("Host", ""))
            except argparse.ArgumentTypeError:
                origin = f"http://localhost:{self.server.server_port}"
        return f"{origin}/blogs/{blog_id}/"

    def reply(self, status, data, content_type="application/json", *, map_nonce=None, contact_link=False):
        if content_type == "application/json":
            data = json.dumps(data).encode()
        elif isinstance(data, str):
            data = data.encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store" if content_type == "application/json" else "no-cache")
        self.send_header("X-Content-Type-Options", "nosniff")
        restrictions = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; "
        if map_nonce:
            apple = "https://*.apple-mapkit.com"
            policy = (f"script-src 'nonce-{map_nonce}' 'wasm-unsafe-eval'; "
                      f"style-src 'nonce-{map_nonce}'; img-src {apple} blob:; "
                      f"connect-src {apple} blob:; worker-src {apple} blob:; frame-src {apple}")
        else:
            scripts = f"'sha256-{GALLERY_SCRIPT_HASH}'"
            if contact_link and self.server.origin:
                # Cloudflare serves its email link decoder under a versioned path here.
                scripts += f" {self.server.origin}/cdn-cgi/scripts/"
            policy = (f"script-src {scripts}; "
                      "img-src 'self'; style-src 'unsafe-inline'")
        self.send_header("Content-Security-Policy", restrictions + policy)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def authorized(self):
        actual = self.headers.get("Authorization", "").encode()
        if hmac.compare_digest(actual, ("Bearer " + self.server.key).encode()):
            return True
        self.reply(401, {"error": "The publishing key was not accepted."})
        return False

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path = urlsplit(self.path).path
        try:
            if match := re.fullmatch(f"/api/blogs/({UUID})/manifest", path):
                if self.authorized():
                    self.reply(200, self.server.publisher.manifest(match[1]))
            elif path == "/":
                blogs = []
                for blog in sorted(self.server.publisher.directory.iterdir()):
                    if re.fullmatch(UUID, blog.name):
                        title = self.server.publisher.current(blog.name)["title"]
                        if title:
                            blogs.append((blog.name, title))
                primary = blogs if len(blogs) == 1 else [
                    (blog, title) for blog, title in blogs if title in ("My Blog", "Jones Blog")]
                if len(primary) == 1:
                    self.send_response(302)
                    self.send_header("Location", f"/blogs/{primary[0][0]}/")
                    self.end_headers()
                    return
                links = "".join(f'<p><a href="/blogs/{blog}/">{html.escape(title)}</a></p>'
                                for blog, title in blogs)
                self.reply(200, document("InstaBlog", links or "<p>No entries have been published yet.</p>"), "text/html; charset=utf-8")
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
                manifest = self.server.publisher.current(match[1])
                if manifest["revision"] is None:
                    raise FileNotFoundError
                blog_path = f"/blogs/{match[1]}/rss.xml"
                data = blog_page(manifest, blog_path).encode()
                if MAP_LINK.search(data) and self.server.mapkit_token():
                    data = MAP_LINK.sub(rb'\g<1>/map?', data)
                discovery = f'<link rel="alternate" type="application/rss+xml" title="RSS" href="{blog_path}">'
                data = data.replace(b"</head>", discovery.encode() + b"</head>", 1)
                self.reply(200, data, "text/html; charset=utf-8", contact_link=bool(manifest.get("contactEmail")))
            elif match := re.fullmatch(rf"/blogs/({UUID})/rss\.xml", path):
                publication = self.server.publisher.current(match[1])
                if publication["revision"] is None:
                    raise FileNotFoundError
                self.reply(200, rss_document(publication, self.blog_url(match[1])), "application/rss+xml; charset=utf-8")
            elif match := re.fullmatch(f"/blogs/({UUID})/assets/({ASSET})", path):
                current = self.server.publisher.current(match[1])
                if current.get("headerImage") != match[2] and not any(
                    f'src="assets/{match[2]}"' in entry["html"] for entry in current["entries"].values()
                ):
                    raise FileNotFoundError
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
        match = re.fullmatch(f"/api/blogs/({UUID})/(publish|entries/({UUID})/(publish|edit|withdraw))", urlsplit(self.path).path)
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
                if not isinstance(request, dict):
                    raise PublishError(400, "Expected a publishing request.")
                incoming = request.get("entries")
                if match[3]:
                    if match[4] == "withdraw":
                        valid = incoming == []
                    else:
                        valid = (isinstance(incoming, list) and len(incoming) == 1 and
                                 isinstance(incoming[0], dict) and incoming[0].get("id") == match[3])
                    if not valid:
                        raise PublishError(400, "Expected only the selected entry.")
                    if match[4] == "edit" and match[3] not in self.server.publisher.current(match[1])["entries"]:
                        raise PublishError(409, "This entry was withdrawn.")
                elif incoming:
                    raise PublishError(409, "Update InstaBlog to publish individual entries.")
                result = self.server.publisher.publish(match[1], request, withdraw=match[3] if match[4] == "withdraw" else None)
            self.reply(200, result)
        except PublishError as error:
            logging.warning("Publish rejected: %s", error)
            self.reply(error.status, {"error": str(error)})
        except (ValueError, UnicodeError):
            logging.warning("Invalid publishing request")
            self.reply(400, {"error": "Invalid publishing request."})
        except Exception:
            logging.exception("Publishing failed")
            self.reply(500, {"error": "Publishing failed. Retry to check which entries were saved."})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--data", type=Path, default=Path(__file__).parent / ".local")
    parser.add_argument("--public-origin", type=public_origin, help="Canonical public origin for RSS links")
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
    server = PublishingServer((args.host, args.port), args.data, key, origin=args.public_origin)
    print(f"InstaBlog server listening on {args.host}:{args.port}", flush=True)
    print(f"Publishing key: {key_path.resolve()} (paste its contents into Settings → Configure web server)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
