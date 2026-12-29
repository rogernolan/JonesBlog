# Website publishing

## Local development

Run from the repository root with Python 3.9 or later. No packages are required:

```sh
python3 website/server.py --host 0.0.0.0 --port 8765
```

Keep this process running while posting. The Mac and iPhone/iPad must be on the same trusted local network. Allow incoming connections if macOS asks. This is a local development server, not an internet deployment; HTTP carries the publishing key and selected content without encryption. Do not forward its port to the internet.

The server creates `website/.local/publishing-key.txt` on first start. This key and all published data are ignored by Git. The key file is readable only by its owner. Do not put it in source control or a URL.

1. Find the Mac's name with `scutil --get LocalHostName`. Its address is `http://<name>.local:8765` (or use the Mac's local IP address).
2. Open **Settings → Configure web server** in InstaBlog. Enter that address and paste the contents of the key file into **Publishing key**. Save. The address follows the shared journal. The key follows your Apple Account through iCloud Keychain.
3. Select a date range and tap **Generate post**, then **Post**. Allow local-network access if asked. **Post** appears once the server address and publishing key are saved.
4. **Open website** opens the published blog. On the Mac, `http://localhost:8765/` opens the blog when there is a single published blog. If several blogs are published and there is no unique main blog, the home page lists them.

The default website header is a gradient with the blog title. Set **Blog title** in **Settings → Configure web server**. A blank title uses **My Blog**. Tap **Replace header image** to choose a photo or **Delete header image** to restore the gradient. **Save** stores your edits in the shared journal and applies them to the configured website without posting journal entries. If the server is unavailable, you can retry Save from the settings screen. Opening settings refreshes the shared header. If the journal has no header preference, the preview can show the photo already on the configured website.

To share the publishing key, add an entry in Apple's Passwords app for the server's address, with the publishing key in the password field. Move the entry to a shared password group for the people who publish to the server. In InstaBlog, tap **Publishing key**, choose the entry using Password AutoFill, then tap **Save**.

Click a gallery photo to open the enlarged viewer. Swipe, drag horizontally or use the arrow keys to move between photos. The browser supplies the window controls. The viewer fits the published images to the window.

Use **Countries** to filter published entries. **All countries** includes every entry. **Unknown Country** marks entries whose country could not be identified. When the updated app opens a configured journal or its website settings, it matches previously published entries to the journal by ID and sends available country information. This also works for entries outside the current posting date range. No repost is required.

The website shows entries newest first. Copy and Email retain their existing oldest-first format. Posting is manual: editing or deleting an entry in the app never changes the website until Post is used. Deleted entries are not automatically unpublished. Selecting fewer dates does not remove older published entries.

If photos have not downloaded, wait for them to appear in the journal and generate the post again. Failed uploads leave the last complete page available. If another phone publishes at the same time, tap Post again to compare against its changes. If the connection fails after the server saved a post, retrying detects those entries as unchanged.

## Apple Maps in the browser

Create a [MapKit JS token](https://developer.apple.com/documentation/mapkitjs/creating-a-maps-token). For local testing with `localhost` or `.local` addresses, choose no domain restriction and renew the token after seven days. Non-expiring tokens require a domain restriction and a domain you control. Save the token in `website/.local/mapkit-token.txt`, or in the directory specified by `--data`. The token is sent to browsers on the map page; use a domain-restricted token for a permanent deployment.

Refresh the blog after adding the token. Location links on the local server will open an interactive map in a separate browser tab, using saved coordinates or a place-name search. With no token file, links open Apple Maps directly. Static exports use direct links.

## Files and protocol

`--data <directory>` changes the storage location; the default is `website/.local`.

- Each Blog UUID has its own directory and public URL `/blogs/<blog-id>/`.
- `<blog-id>/assets/` contains immutable JPEG/PNG images named by SHA-256. These can be cached or copied independently.
- `<blog-id>/revisions/<revision>/` contains a complete `index.html` and private `manifest.json`.
- `<blog-id>/current` is an atomically replaced symlink to the active revision. It switches the page and manifest together.
- Old snapshots and assets are retained in this initial local implementation. Back up the data directory to retain the published website independently of iCloud.

The receiver serves a public RSS 2.0 feed at `/blogs/<blog-id>/rss.xml` and links to it from the blog page. It reads the same active revision as the website. Entries appear newest first with a short text excerpt and a link to the entry on the blog page. Each entry keeps its GUID and link when edited. Set `--public-origin https://jonesblog.hatbat.net` behind the home gateway so feed URLs use the public HTTPS address. Local development uses the request's host and port.

For ordinary static hosting, copy each blog's `current/index.html`, `current/apple-weather.png`, and `assets/` into one directory. The receiver applies the current design to older revisions immediately. Static exports use the design from the time of publication. Keep the key and manifests outside public web roots. The receiver handles new posts and serves the feed. The Apple Weather mark is the same bundled official attribution asset used in the app.

Authenticated endpoints require `Authorization: Bearer <publishing-key>`:

- `GET /api/blogs/<blog-id>/manifest` returns `{revision, title, entries, headerImage}`, where entries maps BlogItem UUIDs to content fingerprints. An unpublished blog has `revision: null`. The header image is its asset filename, or `null` for the gradient.
- `POST /api/blogs/<blog-id>/publish` accepts `{expectedRevision, title, entries, headerImage}`. Each entry has `id`, `fingerprint`, `date` (Unix seconds), `html` and `assets` (filename to base64 bytes). Only new/changed entries need sending. `expectedRevision` must be present, including when null. Omit `headerImage` to keep the current header, send `null` for the gradient, or send a base64-encoded JPEG up to 4 MB.
- Successful publication returns `{added, updated, unchanged}`. A stale revision returns HTTP 409; incorrect credentials return 401; requests larger than 64 MB return 413.

The app fingerprints stable published content, including original photo hashes and map coordinates, not local file paths, sync state or relative dates. Images are resized to JPEG at up to 1280 pixels before uploading. A changed photo between comparison and rendering aborts the upload.

## Home hosting

Set the InstaBlog server address to `https://jonesblog.hatbat.net`. The same address serves the public pages and feeds. The receiver checks the bearer key for manifest reads and uploads. See `services/jonesblog/README.md` in the home server project for deployment and data recovery. [tob-lxc-setup](https://github.com/rogernolan/tob-lxc-setup)

## Tests

```sh
python3 -m unittest discover -s website -v
```

These tests use temporary directories and a loopback server. They do not publish real journal data.

The optional `InstaBlogWebsitePublishingUITests.testPublishToLocalServerAndRepostUnchanged` integration test posts individual days, retries an unchanged post, and posts the overlapping two-day range. It uses a separate server with disposable data:

```sh
python3 -c 'from website.server import PublishingServer; PublishingServer(("127.0.0.1", 8766), "/tmp/instablog-publishing-tests", "test-publishing-key").serve_forever()'
```

Set `TEST_RUNNER_INSTABLOG_WEBSITE_TEST_SERVER=http://localhost:8766` when invoking `xcodebuild test` for that UI test. Without this environment variable, it is explicitly skipped. Never point this test at a real publishing server.
