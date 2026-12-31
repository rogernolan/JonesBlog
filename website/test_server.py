import base64
import hashlib
import html
from http.client import HTTPConnection
import json
from pathlib import Path
import socket
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from xml.etree import ElementTree

from server import MAX_UPLOAD, Publisher, PublishingServer, PublishError, blog_page, document


BLOG = "00000000-0000-0000-0000-000000000001"
FIRST = "00000000-0000-0000-0000-000000000002"
SECOND = "00000000-0000-0000-0000-000000000003"


def entry(identifier=FIRST, text="First", date=1):
    return {"id": identifier, "fingerprint": hashlib.sha256(text.encode()).hexdigest(),
            "date": date, "html": f"<article>{text}</article>", "assets": {}}


class PublisherTests(unittest.TestCase):
    def test_contact_link_on_existing_blogs_and_after_edit_or_clear(self):
        self.post([entry()])

        def save(contact):
            self.publisher.publish(BLOG, {"expectedRevision": self.publisher.manifest(BLOG)["revision"],
                                         "title": "Our Blog", "entries": [], "contactEmail": contact})

        def contact_link():
            page = blog_page(self.publisher.current(BLOG), "/rss.xml")
            self.assertIn('>RSS feed</a><a class="contact-link"', page)
            return page

        self.assertIn('href="#contact-error">Contact us</a>', contact_link())
        save("first@example.com")
        self.assertIn('href="mailto:first@example.com"', contact_link())
        save("first+blog@example.com , second@example.org")
        self.post([entry(SECOND)], title="Updated title")
        expected = 'href="mailto:first%2Bblog@example.com,second@example.org">Contact us</a>'
        self.assertIn(expected, contact_link())
        self.assertIn(expected, self.page())
        with self.assertRaises(PublishError):
            save("first@example.com,invalid")
        self.assertIn(expected, contact_link())
        save("")
        self.assertIn('href="#contact-error">Contact us</a>', contact_link())
        self.assertIn('>Contact email not configured.</p>', self.page())
        self.assertEqual(self.publisher.manifest(BLOG)["contactEmail"], "")

    def test_upgrade_clears_old_entries_once_and_preserves_title_and_header(self):
        self.post([entry()])
        path = Path(self.temporary.name) / BLOG / "current" / "manifest.json"
        old = json.loads(path.read_text())
        del old["entryPublishing"]
        old["headerImage"] = "a" * 64 + ".jpg"
        path.write_text(json.dumps(old))
        self.publisher = Publisher(self.temporary.name)
        migrated = self.publisher.current(BLOG)
        self.assertEqual(migrated["entries"], {})
        self.assertEqual(migrated["title"], old["title"])
        self.assertEqual(migrated["headerImage"], old["headerImage"])
        self.post([entry(SECOND)])
        self.assertEqual(list(Publisher(self.temporary.name).current(BLOG)["entries"]), [SECOND])

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.publisher = Publisher(self.temporary.name)

    def test_existing_location_labels_become_safe_map_links(self):
        page = document("Our Blog", '<p class="location">Harbour &amp; &lt;Pier&gt;</p>')
        self.assertIn('href="https://maps.apple.com/search?query=Harbour+%26+%3CPier%3E"', page)
        self.assertIn('target="_blank" rel="noopener noreferrer">Harbour &amp; &lt;Pier&gt;</a>', page)

    def post(self, entries, title="Our Blog"):
        return self.publisher.publish(BLOG, {
            "expectedRevision": self.publisher.manifest(BLOG)["revision"],
            "title": title, "entries": entries})

    def page(self):
        return (Path(self.temporary.name) / BLOG / "current" / "index.html").read_text()

    def test_new_unchanged_changed_and_subset_preserves_history(self):
        self.assertEqual(self.post([entry(), entry(SECOND, "Second", 2)]),
                         {"added": 2, "updated": 0, "unchanged": 0})
        revision = self.publisher.manifest(BLOG)["revision"]
        self.assertLess(self.page().index("Second"), self.page().index("First"))
        self.assertEqual(self.post([entry()])["unchanged"], 1)
        self.assertEqual(self.publisher.manifest(BLOG)["revision"], revision)
        self.assertEqual(self.post([entry(text="Edited", date=3)])["updated"], 1)
        self.assertNotIn("First", self.page())
        self.assertLess(self.page().index("Edited"), self.page().index("Second"))
        self.post([])
        self.assertIn("Second", self.page())

    def test_backfill_and_correction_preserve_entries_and_clear_unknown_flag(self):
        self.post([entry(), entry(SECOND, "Second")])
        before = self.publisher.manifest(BLOG)
        self.assertCountEqual(before["missingCountries"], [FIRST, SECOND])
        self.publisher.publish(BLOG, {"expectedRevision": before["revision"], "title": "Our Blog",
                                      "entries": [], "countries": {FIRST: "United Kingdom"}})
        after = self.publisher.manifest(BLOG)
        self.assertEqual(before["entries"], after["entries"])
        self.assertEqual(after["missingCountries"], [SECOND])
        self.assertIn("Unknown Country (1)", self.page())
        self.assertIn('<span class="unknown-country">Unknown Country</span>', self.page())
        self.post([dict(entry(SECOND, "Second"), country="France")])
        page = self.page()
        self.assertLess(page.index('value="France"'), page.index('value="United Kingdom"'))
        self.assertNotIn("Unknown Country", page)
        self.assertEqual(page.count(f'id="entry-{SECOND}"'), 1)
        self.post([entry(text="Edited by older app")])
        self.assertEqual(self.publisher.current(BLOG)["entries"][FIRST]["country"], "United Kingdom")

    def test_second_client_must_refresh_stale_manifest(self):
        stale_revision = self.publisher.manifest(BLOG)["revision"]
        self.post([entry()])
        with self.assertRaises(PublishError) as error:
            self.publisher.publish(BLOG, {"expectedRevision": stale_revision,
                                          "title": "Our Blog", "entries": [entry(SECOND)]})
        self.assertEqual(error.exception.status, 409)
        self.assertEqual(len(self.publisher.manifest(BLOG)["entries"]), 1)
        self.post([entry(SECOND)])
        self.assertEqual(len(self.publisher.manifest(BLOG)["entries"]), 2)

    def test_trip_links_follow_public_entries_and_support_metadata_only_updates(self):
        trip = {"id": BLOG, "title": "Coast & Isles"}
        self.post([entry(), entry(SECOND, "Second")])

        def update(assignments):
            self.publisher.publish(BLOG, {"expectedRevision": self.publisher.manifest(BLOG)["revision"],
                                          "title": "Our Blog", "entries": [], "entryTrips": assignments})

        update({FIRST: trip, SECOND: trip})
        page = self.page()
        self.assertLess(page.index(">Trips<"), page.index(">All posts<"))
        self.assertLess(page.index(">All posts<"), page.index(">Coast &amp; Isles<"))
        self.assertLess(page.index(">Coast &amp; Isles<"), page.index(">Countries<"))
        self.assertEqual(page.count(f'href="?trip={BLOG}"'), 1)
        before = self.publisher.manifest(BLOG)
        update({FIRST: trip})
        self.assertEqual(self.publisher.manifest(BLOG), before)
        self.post([entry(text="Updated from an older client")])
        self.assertEqual(self.publisher.manifest(BLOG)["entryTrips"], {FIRST: trip, SECOND: trip})
        update({FIRST: None})
        self.assertIn("Coast &amp; Isles", self.page())
        update({SECOND: None})
        self.assertNotIn("Coast &amp; Isles", self.page())
        with self.assertRaises(PublishError):
            update({"unpublished": trip})

    def test_failed_snapshot_does_not_change_page_or_manifest(self):
        self.post([entry()])
        previous_page = self.page()
        previous_manifest = self.publisher.manifest(BLOG)
        with patch("server.os.replace", side_effect=OSError("Disk full")):
            with self.assertRaises(OSError):
                self.post([entry(text="Edited")])
        self.assertEqual(self.page(), previous_page)
        self.assertEqual(self.publisher.manifest(BLOG), previous_manifest)
        self.post([entry(text="Edited")])
        self.assertIn("Edited", self.page())

    def test_invalid_batch_never_partially_publishes(self):
        self.post([entry()])
        invalid = entry(SECOND)
        invalid["assets"] = {"../../outside.jpg": "abc"}
        with self.assertRaises(PublishError):
            self.post([entry(text="Edited"), invalid])
        self.assertIn("First", self.page())
        self.assertNotIn("Edited", self.page())

    def test_images_are_verified_and_kept_after_update(self):
        data = b"\xff\xd8\xfftest-image"
        name = hashlib.sha256(data).hexdigest() + ".jpg"
        photo = entry()
        photo["html"] = f'<article><img src="assets/{name}" alt="Coast"></article>'
        photo["assets"] = {name: base64.b64encode(data).decode()}
        self.post([photo])
        asset_path = Path(self.temporary.name) / BLOG / "assets" / name
        self.assertEqual(asset_path.read_bytes(), data)
        bad = entry(text="New photo")
        bad["assets"] = {name: base64.b64encode(b"wrong").decode()}
        with self.assertRaises(PublishError):
            self.post([bad])
        self.assertEqual(asset_path.read_bytes(), data)
        self.assertIn(name, self.page())

    def test_missing_image_is_rejected(self):
        post = entry()
        post["html"] = '<img src="assets/' + "a" * 64 + '.jpg">'
        with self.assertRaises(PublishError):
            self.post([post])
        self.assertIsNone(self.publisher.manifest(BLOG)["revision"])

    def test_restart_recovers_manifest_and_titles_are_escaped(self):
        self.post([entry()], title="A <script> & B")
        restarted = Publisher(self.temporary.name)
        self.assertEqual(restarted.manifest(BLOG), self.publisher.manifest(BLOG))
        self.assertIn("A &lt;script&gt; &amp; B", self.page())

    def test_title_only_revision_updates_gradient_without_losing_entries(self):
        self.post([entry()], title="My Blog")
        self.post([], title="Scotland & the Isles")
        self.assertIn('<header class="gradient-header"><h1>Scotland &amp; the Isles</h1></header>', self.page())
        self.assertIn("<article>First</article>", self.page())
        self.assertEqual(self.publisher.manifest(BLOG)["title"], "Scotland & the Isles")


class HTTPTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.server = PublishingServer(("127.0.0.1", 0), self.temporary.name, "test-publishing-key")
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.url = f"http://127.0.0.1:{self.server.server_port}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.temporary.cleanup()

    def feed(self):
        with urlopen(self.url + f"/blogs/{BLOG}/rss.xml", timeout=5) as response:
            return ElementTree.fromstring(response.read()).find("channel")

    def publish(self, entries, title="Our Blog"):
        if len(entries) > 1:
            for item in entries:
                self.publish([item], title)
            return
        api = self.url + f"/api/blogs/{BLOG}"
        headers = {"Authorization": "Bearer test-publishing-key", "Content-Type": "application/json"}
        with urlopen(Request(api + "/manifest", headers=headers), timeout=5) as response:
            revision = json.load(response)["revision"]
        payload = {"expectedRevision": revision, "title": title, "entries": entries}
        path = f"/entries/{entries[0]['id']}/publish" if entries else "/publish"
        request = Request(api + path, json.dumps(payload).encode(), headers)
        with urlopen(request, timeout=5) as response:
            return json.load(response)

    def test_feed_starts_public_and_is_linked_from_the_blog(self):
        self.server.origin = "https://jonesblog.hatbat.net"
        path = f"/blogs/{BLOG}/"
        with self.assertRaises(HTTPError) as error:
            urlopen(self.url + path + "rss.xml", timeout=5)
        self.assertEqual(error.exception.code, 404)

        self.publish([entry()])
        request = Request(self.url + path + "rss.xml", headers={"Host": "wrong.example"})
        with urlopen(request, timeout=5) as response:
            self.assertEqual(response.headers.get_content_type(), "application/rss+xml")
            feed = ElementTree.fromstring(response.read())
        self.assertEqual(feed.attrib["version"], "2.0")
        blog = self.server.origin + path
        self.assertEqual(feed.findtext("channel/link"), blog)
        item = feed.find("channel/item")
        self.assertEqual(item.findtext("link"), f"{blog}#entry-{FIRST}")
        self.assertEqual(item.findtext("guid"), f"urn:uuid:{FIRST}")
        self.assertEqual(item.find("guid").attrib["isPermaLink"], "false")
        self.assertEqual(item.findtext("pubDate"), "Thu, 01 Jan 1970 00:00:01 GMT")
        with urlopen(self.url + path, timeout=5) as response:
            page = response.read().decode()
        self.assertIn(f'rel="alternate" type="application/rss+xml" title="RSS" href="{path}rss.xml"', page)
        feed_link = f'<a href="{path}rss.xml">RSS feed</a>'
        self.assertEqual(page.count(feed_link), 1)
        contact_link = '<a class="contact-link" href="#contact-error">Contact us</a>'
        self.assertIn(f'</h1>{feed_link}{contact_link}', page)
        self.assertLess(page.index(contact_link), page.index('<h2 id="countries">Countries</h2>'))
        self.assertIn(f'id="entry-{FIRST}"', page)

    def test_contact_decoder_policy_uses_only_configured_origin_for_configured_contacts(self):
        self.publish([entry()])
        page = Request(self.url + f"/blogs/{BLOG}/", headers={"Host": "wrong.example"})

        def script_sources():
            with urlopen(page, timeout=5) as response:
                policy = response.headers["Content-Security-Policy"]
            return next(part.split()[1:] for part in policy.split(";") if part.strip().startswith("script-src "))

        self.server.origin = "https://journal.example"
        original = script_sources()
        self.assertEqual(len(original), 1)
        self.assertTrue(original[0].startswith("'sha256-"))
        self.server.publisher.publish(BLOG, {"expectedRevision": self.server.publisher.manifest(BLOG)["revision"],
                                            "title": "Our Blog", "entries": [], "contactEmail": "hello@example.org"})
        self.assertEqual(script_sources(), original + ["https://journal.example/cdn-cgi/scripts/"])
        self.server.origin = None
        self.assertEqual(script_sources(), original)

    def test_entry_switch_adds_trip_and_withdrawing_last_post_removes_it(self):
        api = self.url + f"/api/blogs/{BLOG}/entries"
        headers = {"Authorization": "Bearer test-publishing-key", "Content-Type": "application/json"}
        trip = {"id": BLOG, "title": "Coast & Isles"}
        for action, key, visible in [("publish", FIRST, True), ("publish", SECOND, True),
                                     ("withdraw", FIRST, True), ("withdraw", SECOND, False)]:
            revision = self.server.publisher.manifest(BLOG)["revision"]
            payload = {"expectedRevision": revision, "title": "Our Blog", "entries": []}
            if action == "publish":
                payload.update(entries=[entry(key)], entryTrips={key: trip})
            with urlopen(Request(f"{api}/{key}/{action}", json.dumps(payload).encode(), headers)) as response:
                self.assertEqual(response.status, 200)
            with urlopen(self.url + f"/blogs/{BLOG}/") as response:
                page = response.read().decode()
            self.assertEqual(f'href="?trip={BLOG}"' in page, visible)
            if visible:
                self.assertLess(page.index(">RSS feed<"), page.index(">Trips<"))

    def test_feed_escapes_text_and_uses_the_journal_excerpt(self):
        title = "Coast < café & friends"
        post = entry()
        post["html"] = (f'<article id="entry-{FIRST}"><p class="metadata">Other metadata</p>'
                        '<p class="text">Café &amp; &lt;b&gt;<br>'
                        '<a href="https://example.org/">Harbour</a>\x0b ' + "x" * 300 + '</p></article>')
        self.publish([post], title)
        channel = self.feed()
        self.assertEqual(channel.findtext("title"), title)
        description = channel.findtext("item/description")
        self.assertTrue(description.startswith("Café &amp; &lt;b&gt; Harbour "))
        self.assertTrue(description.endswith("…"))
        self.assertEqual(len(html.unescape(description)), 240)
        self.assertEqual(channel.findtext("link"), self.url + f"/blogs/{BLOG}/")

    def test_feed_preserves_history_order_and_identity_through_edits_and_retries(self):
        third = "00000000-0000-0000-0000-000000000004"
        first, second, newest = entry(), entry(SECOND, "Second", 2), entry(third, "Newest", 3)
        self.publish([second, first])
        earlier_item = self.feed().find("item")
        self.publish([second, newest])
        revised = entry(SECOND, "Edited second", 2)
        self.publish([revised])
        feed = self.feed()
        self.assertEqual([item.findtext("description") for item in feed.findall("item")],
                         ["Newest", "Edited second", "First"])
        edited_item = feed.findall("item")[1]
        self.assertEqual(edited_item.findtext("guid"), earlier_item.findtext("guid"))
        self.assertEqual(edited_item.findtext("link"), earlier_item.findtext("link"))
        self.assertEqual(self.publish([revised]), {"added": 0, "updated": 0, "unchanged": 1})
        self.assertEqual(ElementTree.tostring(self.feed()), ElementTree.tostring(feed))

    def test_failed_publication_leaves_the_previous_feed(self):
        self.publish([entry()])
        before = ElementTree.tostring(self.feed())
        with patch("server.os.replace", side_effect=OSError("Disk full")):
            with self.assertLogs(level="ERROR"):
                with self.assertRaises(HTTPError) as error:
                    self.publish([entry(text="Edited")])
        self.assertEqual(error.exception.code, 500)
        self.assertEqual(ElementTree.tostring(self.feed()), before)

    def test_oversized_publication_is_rejected_before_reading_the_body(self):
        connection = HTTPConnection(*self.server.server_address, timeout=5)
        self.addCleanup(connection.close)
        with self.assertLogs(level="WARNING"):
            connection.request("POST", f"/api/blogs/{BLOG}/publish", headers={
                "Authorization": "Bearer test-publishing-key",
                "Content-Length": str(MAX_UPLOAD + 1),
            })
            with connection.getresponse() as response:
                self.assertEqual(response.status, 413)
                self.assertIn("maximum upload", json.load(response)["error"])

    def test_idle_connection_does_not_block_publishing_manifest(self):
        with socket.create_connection(self.server.server_address, timeout=2):
            request = Request(self.url + f"/api/blogs/{BLOG}/manifest",
                              headers={"Authorization": "Bearer test-publishing-key"})
            with urlopen(request, timeout=2) as response:
                self.assertEqual(json.load(response)["entries"], {})

    def test_home_opens_existing_blog_with_default_header_without_republishing(self):
        with urlopen(self.url) as response:
            self.assertIn(b"No entries have been published yet", response.read())
        self.server.publisher.publish(BLOG, {"expectedRevision": None, "title": "My Blog", "entries": [entry()]})
        current = Path(self.temporary.name) / BLOG / "current"
        manifest = current / "manifest.json"
        legacy = json.loads(manifest.read_text())
        del legacy["headerImage"]
        manifest.write_text(json.dumps(legacy))
        snapshot = current / "index.html"
        snapshot.write_text("<h1>Old snapshot</h1>")
        with urlopen(self.url) as response:
            self.assertEqual(response.url, self.url + f"/blogs/{BLOG}/")
            page = response.read()
            self.assertIn(b"<title>My Blog</title>", page)
            self.assertIn(b'<header class="gradient-header"><h1>My Blog</h1></header>', page)
            self.assertIn(b"background: linear-gradient(", page)
            self.assertIn(b"<article>First</article>", page)
        with self.assertRaises(HTTPError) as removed:
            urlopen(self.url + f"/blogs/{BLOG}/jones-parked.jpg")
        self.assertEqual(removed.exception.code, 404)
        self.assertEqual(snapshot.read_text(), "<h1>Old snapshot</h1>")

    def test_custom_header_can_be_set_retried_and_reset_independently_of_entries(self):
        headers = {"Authorization": "Bearer test-publishing-key", "Content-Type": "application/json"}
        endpoint = self.url + f"/api/blogs/{BLOG}"
        blog_url = self.url + f"/blogs/{BLOG}/"
        photo = b"\xff\xd8\xffheader-image"
        filename = hashlib.sha256(photo).hexdigest() + ".jpg"

        def manifest():
            with urlopen(Request(endpoint + "/manifest", headers=headers)) as response:
                return json.load(response)

        def publish(current, **changes):
            payload = {"expectedRevision": current["revision"], "title": "Our Blog", "entries": [], **changes}
            path = f"/entries/{payload['entries'][0]['id']}/publish" if payload["entries"] else "/publish"
            with urlopen(Request(endpoint + path, json.dumps(payload).encode(), headers)) as response:
                return json.load(response)

        publish(manifest(), entries=[entry()])
        original = manifest()
        encoded = base64.b64encode(photo).decode()
        self.assertEqual(publish(original, headerImage=encoded), {"added": 0, "updated": 0, "unchanged": 0})
        custom = manifest()
        self.assertNotEqual(custom["revision"], original["revision"])
        self.assertEqual(custom["headerImage"], filename)
        with urlopen(blog_url) as response:
            self.assertIn(f'<header><h1>Our Blog</h1><img src="assets/{filename}" alt=""></header>'.encode(),
                          response.read())
        with urlopen(blog_url + "assets/" + filename) as response:
            self.assertEqual(response.headers.get_content_type(), "image/jpeg")
            self.assertEqual(response.read(), photo)
        publish(custom, headerImage=encoded)
        self.assertEqual(manifest(), custom)
        publish(custom, entries=[entry(SECOND, "Second")])  # An older app leaves the header alone.
        current = manifest()
        self.assertEqual(current["headerImage"], filename)
        with self.assertRaises(HTTPError) as invalid:
            publish(current, headerImage="invalid-image")
        self.assertEqual(invalid.exception.code, 400)
        self.assertEqual(manifest(), current)
        publish(current, headerImage=None)
        self.assertIsNone(manifest()["headerImage"])
        with urlopen(blog_url) as response:
            page = response.read()
            self.assertIn(b'<header class="gradient-header"><h1>Our Blog</h1></header>', page)
            self.assertIn(b"<article>First</article>", page)
            self.assertIn(b"<article>Second</article>", page)

    def test_two_devices_withdrawal_retry_and_shared_image_visibility(self):
        api = self.url + f"/api/blogs/{BLOG}"
        headers = {"Authorization": "Bearer test-publishing-key", "Content-Type": "application/json"}
        def change(path, entries, revision):
            payload = {"title": "Our Blog", "entries": entries, "expectedRevision": revision}
            request = Request(api + path, json.dumps(payload).encode(), headers)
            with urlopen(request) as response:
                return json.load(response)

        first, second = entry(), entry(SECOND, "Second")
        with self.assertRaises(HTTPError) as legacy:
            change("/publish", [first, second], None)
        self.assertEqual(legacy.exception.code, 409)
        photo = b"\xff\xd8\xffshared"
        name = hashlib.sha256(photo).hexdigest() + ".jpg"
        for post in (first, second):
            post["html"] += f'<img src="assets/{name}">'
            post["assets"][name] = base64.b64encode(photo).decode()
            self.publish([post])
        asset_url = self.url + f"/blogs/{BLOG}/assets/{name}"
        revision = lambda: self.server.publisher.manifest(BLOG)["revision"]
        stale = revision()
        withdraw = f"/entries/{FIRST}/withdraw"
        change(withdraw, [], stale)
        change(withdraw, [], revision())
        for rev in (stale, revision()):
            with self.assertRaises(HTTPError) as conflict:
                change(f"/entries/{FIRST}/edit", [first], rev)
            self.assertEqual(conflict.exception.code, 409)
        self.assertEqual(len(self.feed().findall("item")), 1)
        with urlopen(asset_url) as response:
            self.assertEqual(response.read(), photo)
        change(f"/entries/{SECOND}/withdraw", [], revision())
        with self.assertRaises(HTTPError) as missing:
            urlopen(asset_url)
        self.assertEqual(missing.exception.code, 404)
        self.assertEqual(self.feed().findall("item"), [])
        change(f"/entries/{FIRST}/publish", [first], revision())
        self.assertEqual(len(self.feed().findall("item")), 1)

    def test_configured_web_maps_preserve_saved_coordinates_and_legacy_search(self):
        coordinate_link = ('<p class="location"><a href="https://maps.apple.com/place?'
                           'coordinate=51.25,0.75&amp;name=Coast" target="_blank">Coast</a></p>')
        post = entry()
        post["html"] = coordinate_link + '<p class="location">Harbour &amp; Pier</p>'
        self.server.publisher.publish(BLOG, {"expectedRevision": None, "title": "Our Blog", "entries": [post]})
        blog_url = self.url + f"/blogs/{BLOG}/"
        with urlopen(blog_url) as response:
            self.assertIn(b"https://maps.apple.com/place?", response.read())
        with self.assertRaises(HTTPError) as error:
            urlopen(self.url + "/map?query=Coast")
        self.assertEqual(error.exception.code, 503)

        (Path(self.temporary.name) / "mapkit-token.txt").write_text("test.mapkit.token")
        with urlopen(blog_url) as response:
            page = response.read()
            self.assertIn(b'href="/map?coordinate=51.25,0.75&amp;name=Coast" target="_blank"', page)
            self.assertIn(b'href="/map?query=Harbour+%26+Pier" target="_blank"', page)
            self.assertNotIn(b"test.mapkit.token", page)
            self.assertNotIn("apple-mapkit.com", response.headers["Content-Security-Policy"])
        with urlopen(self.url + "/map?query=Coast") as response:
            page = response.read().decode()
            self.assertIn('data-token="test.mapkit.token"', page)
            nonce = page.split('nonce="', 1)[1].split('"', 1)[0]
            self.assertIn(f"'nonce-{nonce}'", response.headers["Content-Security-Policy"])

    def test_authenticated_publish_static_read_and_private_files(self):
        manifest_url = self.url + f"/api/blogs/{BLOG}/manifest"
        with self.assertRaises(HTTPError) as error:
            urlopen(manifest_url)
        self.assertEqual(error.exception.code, 401)
        headers = {"Authorization": "Bearer test-publishing-key", "Content-Type": "application/json"}
        request = Request(manifest_url, headers=headers)
        with urlopen(request) as response:
            manifest = json.load(response)
        payload = {"expectedRevision": manifest["revision"], "title": "Our Blog", "entries": [entry()]}
        request = Request(self.url + f"/api/blogs/{BLOG}/entries/{FIRST}/publish", json.dumps(payload).encode(), headers)
        with urlopen(request) as response:
            self.assertEqual(json.load(response)["added"], 1)
        with urlopen(self.url + f"/blogs/{BLOG}/") as response:
            self.assertIn(b"First", response.read())
            self.assertIn("default-src 'none'", response.headers["Content-Security-Policy"])
        for path in (f"/blogs/{BLOG}/current/manifest.json", "/publishing-key.txt", "/../server.py"):
            with self.assertRaises(HTTPError) as error:
                urlopen(self.url + path)
            self.assertEqual(error.exception.code, 404)


if __name__ == "__main__":
    unittest.main()
