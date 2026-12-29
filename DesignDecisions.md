# Design Decisions

Date: 2026-06-15

Product name note: `InstaBlog` is the settled working title for requirements and design discussions. It is not the marketing name and should not be treated as final external branding.

## Open Decisions

The following design decisions are important enough to document before or during early implementation. They are intentionally marked **OPEN** until the codebase has enough shape for a concrete decision.

### Navigation Structure

Status: **Accepted for the main shell checkpoint**

The iPhone main shell uses the five-position bottom navigation recorded in `docs/superpowers/specs/2026-06-22-main-view-iphone-ux-checkpoint.md`.

The iPad main shell uses the adaptive sidebar-led model recorded in `docs/superpowers/specs/2026-06-22-main-view-ipad-shell-design.md`. App destinations are persistently visible in a leading sidebar when width allows and become transient in portrait or narrower layouts. Compose remains an action and moves between the sidebar and portrait toolbar as space changes.

The Journal is one continuous scrolling narrative. DayPosts are chapter sections within that flow, not separately selected destinations, so iPad has no persistent DayPost navigation column or DayPost picker.

Exact `NavigationSplitView` collapse behavior, multitasking-width adaptation, and BlogItem detail coexistence still require SwiftUI prototype validation before their implementation details are considered settled.

### Conflict and Deletion Semantics

Status: **OPEN**

Decide the exact conflict policy and deletion model for shared records. The likely direction is last-saved-version-wins for edited fields and soft delete for BlogItems and related media until CloudKit sharing behavior is proven.

### DayPost, Trip, and Multi-Photo Derivation Rules

Status: **Accepted**

DayPosts remain derived, non-persisted display objects. They group non-deleted BlogItems by the BlogItem's `localDay`, retain `itemDate` as the historical ordering date, and expose those entries as `blogItems: [BlogItemDisplay]`.

Trips contain descriptive fields and a local-day start/end range, but do not own or place BlogItems. Trip content is constructed on demand from BlogItems whose `localDay` falls inside the Trip's inclusive range. BlogItems outside every non-deleted Trip appear in the derived Unassigned Trip.

Gallery, DayItem, BlogItemPlacement, and their grouping settings are removed. There is no recovery state for unplaced BlogItems because every non-deleted BlogItem participates directly in date derivation.

A BlogItem may contain zero or more PhotoItems. PhotoItems sort by `photoDate`, `createdAt`, and `id`. Library multi-selection creates one BlogItem containing all selected photos. The earliest selected photo initializes BlogItem date, time zone, and available location metadata. Later additions and removals do not change that BlogItem metadata; replacing the only photo adopts the replacement photo's metadata.

PhotoItems removed individually from a post are hard-deleted because they can be recreated. Soft-deleting a BlogItem retains all its PhotoItems and media so the post can be recovered intact. Permanently deleting an already-deleted BlogItem hard-deletes its PhotoItems. A removed PhotoItem's MediaAsset and local file are deleted only when neither another PhotoItem nor a Trip hero references that MediaAsset.

### Map Posts (issue #450)

Status: **Accepted**

`BlogItem.showMap` is persisted and defaults to false for existing databases, archives, and editor drafts. A map can be the only content of a post. A post with coordinates shows one pin; a post without coordinates derives pins from the non-deleted located posts in its blog day. The editor disables Show Map when neither the entry nor another post that day has coordinates.

On first save, a new map-only post without coordinates uses 00:00:01 in its selected time zone. Subsequent edits retain the chosen entry date. Maps appear after photos and before text, square and within normal content padding. Display and email snapshots share the same bounds with at least 5km of padding around the pins. Email uses native MapKit snapshots with drawn pins and inline PNG attachments; snapshot failures are logged and shown before presenting a draft.

Entries containing only a map hide the author/date label and the add-entry button in Journal and trip cards.

## Storage and Sync

Status: Accepted for v1

### Decision

InstaBlog uses SQLiteData backed by SQLite/GRDB for two physically separate stores: a permanent single-user local journal and a CloudKit-backed shared-journal store. Only the latter is attached to SQLiteData's CloudKit metadatabase and SyncEngine.

The shared Blog will be represented as CloudKit-shareable structured records. PhotoItems associate one or more MediaAssets with each BlogItem and the media bytes sync through CloudKit assets. DayPosts and the Unassigned Trip are derived display concepts and are not stored as first-class records.

SQLiteData is an approved external dependency for this project.

SQLiteData is the Swift persistence wrapper layer used by this project. It sits above SQLite/GRDB and provides the app-facing table, query, and sync APIs.

### Context

The PRD's decisive storage requirement is shared, offline-capable collaboration:

- A user may keep a permanent single-user local journal without creating an iCloud Blog.
- CloudKit Blogs are multi-user by default once a shared journal is selected.
- All Bloggers can create, edit, and delete shared Blog data in v1.
- BlogItems, Trips, locations, weather, media, settings, and the subscriber list must sync automatically.
- Sync should be prompt when connected, but live cursor-style collaboration is not required.
- Concurrent edits may use last-saved-version-wins conflict behavior in v1.
- The app should prefer free storage and native Apple options where practical.

A plain local database is not enough because the Blog must be shared between devices and users. A hosted backend is not needed for v1 because CloudKit can provide the required shared Apple-native sync layer without a separate service.

### Why SQLiteData

SQLiteData is the best fit for v1 because it provides:

- Local-first writes and reads, so capture remains fast and works offline.
- Type-safe SQLite tables and queries.
- Value-type models that work well with Swift 6 concurrency.
- Good performance for deriving Trip, DayPost, and itinerary views from BlogItems.
- Explicit foreign keys and query control for date, location, author, and Trip queries.
- CloudKit SyncEngine support, including sharing.

SwiftData was not chosen as the default because its strongest path is simple CRUD with private CloudKit sync. InstaBlog needs shared Blog collaboration and more explicit control over sync state and shared records.

Core Data with CloudKit remains a viable fallback if SQLiteData becomes unsuitable, but it would add more object-context complexity and is less pleasant for a new SwiftUI app.

Hosted services such as Firebase and Supabase are not part of the storage architecture. The optional local website publisher described below receives explicitly selected content; it does not replace SQLiteData or CloudKit.

### Storage Locations

The app should use different storage locations for different data shapes:

- Local-only and CloudKit-backed SQLite databases: separate paths in `Library/Application Support`
- Local-only and CloudKit-backed durable media: separate paths in `Library/Application Support`
- Cloud-synced media representation: CloudKit assets associated with BlogItem records
- Generated thumbnails and resized email/export images: `Library/Caches`
- Temporary image-processing and email-composition files: `tmp`

No user-created Blog data should live only in `Caches` or `tmp`.

### Development First-Run Data

Debug builds seed the Provence sample journal into SQLiteData only when bootstrap creates a genuinely new Blog workspace. Existing databases are never populated or overwritten by the sample seed, and repeated bootstrap calls are idempotent. Release builds create the minimal Blog, Blogger, and mailing-list workspace without development journal content.

### Build and CloudKit Environment Isolation

Status: **Accepted**

The app uses separate install identities for development and distribution so installing from Xcode never reuses a TestFlight app sandbox or its SQLiteData synchronization metadata:

- `Debug`: `com.jonesthevan.blog.InstaBlog.Debug`, displayed as **InstaBlog Dev**, using the CloudKit Development environment.
- `Live Debug`: `com.jonesthevan.blog.InstaBlog.LiveDebug`, displayed as **InstaBlog Live**, using the same CloudKit Production environment and iCloud container as TestFlight.
- `Release`: `com.jonesthevan.blog.InstaBlog`, displayed as **InstaBlog**, using CloudKit Production for TestFlight and the App Store.

Live Debug is an explicit production-data tool, not the default development configuration. Every Live Debug launch presents a warning that edits affect TestFlight/App Store data. Schema development, destructive testing, and sample data remain in ordinary Debug.

The `InstaBlog Live` Xcode scheme checks that CloudKit Development and Production schemas match before its Release archive. Routine development builds do not run this archive-only check.

All three App IDs use `iCloud.com.jonesthevan.blog.InstaBlog`. A fresh side-by-side installation has independent local-only and CloudKit-backed SQLite databases. At launch, a valid CloudKit-delivered Blog cached in the CloudKit-backed database is selected immediately unless the local-only store has unadopted entries for that root; those entries keep the local journal selected only until the arrival/adoption workflow has attempted their structured copy and switched to the cached root. A Blog row alone is insufficient: its SyncEngine metadata must prove that the root was written by CloudKit. When no valid cached root exists, bootstrap opens the permanent local-only journal immediately and does not start CloudKit synchronization or attach CloudKit metadata to that database. This protects offline first use—including a device awaiting an accepted share—from accidental upload. A later connectivity-driven sync, remote-root detection, local-content adoption, and workspace switch are handled by the arrival/adoption workflow. The future user-initiated promotion of a standalone journal to a new CloudKit journal is tracked separately. Explicit sharing and media synchronization requests use one serialized gate so they cannot concurrently submit the same structured CloudKit records.

On connectivity, the arrival workflow explicitly synchronizes the separate CloudKit-backed store. A valid CloudKit-delivered root is detected silently; only then does the app announce the download. It keeps the local journal visible while it attempts every local Blogger, BlogItem, PhotoItem, and MediaAsset copy with fresh UUIDs using a local idempotency ledger. Local trips, lists, and subscribers are not copied. The app then switches to the received root without modifying its title, trips, lists, subscribers, or existing entries, whether the structured copy succeeded or reported failures. Any failure is captured with individual record details, shown in an apology modal, and leaves the original local journal intact for recovery while the CloudKit download continues in the background. Structured entries are displayed as soon as the workspace switches; original media files copy and synchronize afterwards and do not block the structured journal.

### Manual Static Website Publishing (#97)

Website publishing is a deliberate action from the generated-post preview. It adds or replaces individual BlogItems and retains previously published entries. Copy and Email keep their existing rendering and chronological ordering. The website uses absolute dates and orders all previously published entries newest first by entry date, with UUID as a deterministic tie-breaker.

The app retains the selected Blog and entries with the generated preview, compares their stable content fingerprints against the server manifest, then renders/uploads only changed entries. Fingerprints include visible metadata, text, ordered photo captions and original-image hashes, map pins and a rendering version. They exclude device-local paths, sync status and relative dates. Unavailable photos or failed image/map rendering fail the publication rather than replacing complete entries with placeholders.

Published location labels open a map in a separate tab or window. The link uses the entry’s saved coordinates when available and a place-name search otherwise. The link is included in the content fingerprint. Older publications that only stored the label can use a name search until their entries are posted again. A MapKit JS token enables the local server’s browser map page for current and future posts; permanent deployments should restrict it to their domain. The stored static HTML uses direct Apple Maps links for export and for servers without a token.

The Python standard-library server is the authority for publication state, keyed by Blog UUID and BlogItem UUID. A revision precondition prevents a stale client from overwriting a concurrent publication. The user can retry after refreshing that state. Each upload preserves existing entries outside the submitted set. The server writes immutable content-addressed images first, then atomically switches one symlink to the complete page and manifest. The public RSS feed reads that active manifest and uses each BlogItem UUID for a stable GUID and entry link. A lost response is safe to retry. The server retains historical snapshots and images.

The server requires a publishing key for API reads and writes. The app stores each key in iCloud Keychain under its server origin. The key can sync between devices on the same Apple Account. A change to the server scheme, host, or port requires a key for the new origin before Post appears. Local-network access is explained in Info.plist. The app accepts HTTP for local addresses and requires HTTPS for other addresses. The home deployment uses a dedicated LXC and the Caddy gateway at `https://jonesblog.hatbat.net`. Anyone can read the home deployment's pages and feeds.

The journal stores its title and server address on the Blog and shares the header through a separate `BlogWebsiteHeader` record. SQLiteData syncs the JPEG as a CloudKit asset. Keeping the photo in a separate record lets collaborators edit the address and header independently. A saved gradient selection clears the shared photo. Saving title or header edits updates the configured website using an empty entry batch and the server's current revision. Editing only the photo preserves the website title, and editing only the title preserves the website photo. Post also reads the current journal title and header. The server uses a gradient with the blog title when the active revision has no photo. A journal without a header preference leaves the published header in place. Saving settings on a device with a previous configuration can seed the shared fields that are still unset. Journal archives include the title, address and header. Publishing credentials stay in Keychain.

No new CloudKit tables or dependencies are required. PublishEvent remains email-specific. The server and its data/key stay outside the app target; local data and credentials are ignored by Git. See `website/README.md` for setup, protocol and backup details.

### Cross-Environment Blog Archive

The manual `.instablogarchive` transfer format exists for one-time Development-to-Production recovery. It contains a versioned JSON manifest and original media files. It preserves timestamps and record relationships, but every imported domain record receives a new UUID. It deliberately excludes SQLiteData sync metadata, CloudKit record/asset identifiers, sync errors, local paths, and CloudKit share metadata.

Import validates the archive version, record relationships, filenames, media counts, and SHA-256 hashes before presenting the destructive confirmation. After explicit **Erase and Import** confirmation, the app stops the current sync engine, closes the database, and releases the runtime; deletes the SQLite database, SQLiteData metadata, media directory, private CloudKit zone, and accepted/shared CloudKit zone; then explicitly recreates the empty private zone and creates a fresh database. While that database is still empty, the app starts SQLiteData only long enough to acknowledge the committed zone transition, then stops it again. This reset barrier prevents a late zone-deletion event from erasing imported local records. The archive import itself performs no CloudKit synchronization or sharing: the stopped SyncEngine's installed triggers queue every imported record as an unsynchronized local record. Imported media is stored under its content hash. A subsequent app launch explicitly starts normal private synchronization, and sharing must be created again by the user.

### Sync Architecture

The app should follow an offline-first sync model:

1. Save user changes to SQLiteData first.
2. Queue changes for CloudKit SyncEngine.
3. Show local data immediately.
4. Pull remote changes in the background.
5. Merge fetched changes into the local database.

For v1, conflict handling can be last-saved-version-wins, matching the PRD. The app should still track sync state so UI can indicate pending upload, download, failed sync, or fully synced states.

### CloudKit Sharing Model

Status: Accepted for v1

CloudKit sharing should be used for Blog collaboration. `Blog` is the CloudKit share root. Prefer the default CloudKit zone for v1 if SQLiteData sharing supports it; if CloudKit sharing requires a custom zone, use the simplest Blog-scoped custom zone needed to make sharing correct. A Blog owner creates the shared Blog, presents the native sharing UI, and invited Bloggers accept the share. In v1, all accepted Bloggers have read/write access to all Blog child records. The product model has no private BlogItems.

Manage Sharing loads the existing share from CloudKit and opens the native sharing controller. The app reads from the owner's private database or the invited Blogger's shared database. If the share is unavailable, Settings offers a retry.

`AppWorkspace` is device-local within each store and selects the Blog currently shown by that store. `AppBlogIdentity` is also store-local and maps a Blog to the local Blogger identity. Neither table is registered with SyncEngine or included in a Blog share. The local-only store is never attached to a CloudKit metadatabase, so its workspace and identity can never be uploaded.

If an `AppBlogIdentity` references a Blogger that is no longer present, startup must not guess another identity or crash. The app blocks normal workspace startup and asks the user to choose from the Bloggers still available for that Blog, with an option to create a new Blogger. The chosen or newly created Blogger is persisted to `AppBlogIdentity` before journal and CloudKit services start.

Other database preparation failures show a recoverable startup screen and are captured in Sentry with the underlying error. Retrying reopens and prepares the existing database. Debug and Live Debug additionally offer an explicitly confirmed **Reset Database** action that stops synchronization, closes and deletes this build's local database, sync metadata, and media, deletes its CloudKit records and shares, and bootstraps a new empty Blog under a paused SyncEngine. Normal private synchronization starts explicitly on the next app launch; because the paused engine's triggers tracked the replacement records, an empty production zone causes an upload rather than deleting the local Blog. Release and TestFlight do not compile this reset action, and startup never deletes data automatically.

If live Blog or journal observation stops, the app presents one “Blog Updates Paused” notice for the outage. Each failed observation retries quietly with an increasing delay, capped at five minutes. The notice becomes eligible to appear again only after every failed observation has recovered.

Accepting a shared Blog changes the active selection but preserves the previously active local Blog in the database. That Blog becomes hidden rather than deleted and can be selected again by a future workspace-management UI.

The app accepts CloudKit share invitations through the UIKit scene-delegate callback. This is a deliberately narrow lifecycle interoperability island; SwiftUI continues to own the app shell.

The current Manage Sharing action is a placeholder until native participant-management presentation is completed.

Each BlogItem row should expose enough local sync state for the UI to show when that item has not yet successfully uploaded to CloudKit. The indication should cover both the BlogItem record and any required MediaAsset upload for that BlogItem.

### Location and Weather Enrichment

Status: Accepted for v1

BlogItem creation should be save-first. The app should write the BlogItem locally without blocking on location permission, reverse geocoding, network availability, or WeatherKit availability.

Location, place-name, and weather enrichment should run opportunistically after the BlogItem exists, with retry state stored alongside the item or in related sync/enrichment metadata. This keeps capture fast and reliable while still allowing the app to fill in missing enrichment when permissions and network conditions allow.

For the current implementation checkpoint, fields 3 and 4 on the BlogItem decoration are populated from WeatherKit current conditions using a one-shot current location request after the BlogItem has been written locally. The stored weather condition code is the WeatherKit `WeatherCondition.rawValue`, which the app maps to a display symbol and accessibility label at render time.

Any screen showing WeatherKit-derived data should also show Apple Weather attribution linked to the legal attribution URL.

BlogItem altitude is stored in whole meters. Fractional values from EXIF GPS metadata, Photo Library asset locations, and manual editing are rounded away at every entry point (`AltitudeValue.normalized`), and migration 010 rounds previously stored values. The column remains `REAL` so no CloudKit schema change is required; only the values are guaranteed integral.

### Media Lifecycle

Status: Accepted for v1

CloudKit assets are the durable shared source once upload is confirmed. Local original files should be durable while upload is pending. Once a large local media asset is confirmed uploaded to CloudKit, the local original or large cached copy should be evicted. Lightweight generated thumbnails and email-sized renders remain ordinary cache files.

Full-size photo bytes are never stored in SQLite. Originals live in `Library/Application Support/BlogItemMedia` under content-addressed SHA-256 filenames. SQLite stores the stable `MediaAsset.id`, content hash, device-local file reference, and the remote CloudKit asset identifier/hash. CloudKit assets are transferred as external objects; an item is not shown as uploaded until both its structured record and the matching-hash external asset are confirmed. Lightweight thumbnails may use separate storage, and generated cache files remain disposable.

### Media Import and Save Responsiveness

Status: Accepted for v1

Saving a new entry must not block the user on photo import or enrichment work. The photo picker returns immediately with a small preview and photo-library metadata for each selection, plus a lazy loader that can fetch the full-resolution original later. The editor loads each full-resolution original in the background, updating the photo's draft when it arrives; Save is disabled until every added photo's original is loaded (or the photo is marked failed). Originals are written once at save time to their content-addressed location.

Weather and location enrichment for a new entry is fire-and-forget: the entry is created and the UI dismisses first, with enrichment (current or historical WeatherKit) running afterward and any failure surfaced through telemetry and retry state rather than blocking the save or dismissal.

### App Architecture and State Boundaries

Status: Accepted for v1

SwiftUI views should talk to app capabilities through small injected services for persistence, sync, location, WeatherKit, photos, mail composition, clocks, and other system boundaries.

Business logic should stay out of SwiftUI view bodies. Views can own presentation state and call focused services, while shared workflows live in testable service methods or small view models where a screen genuinely needs coordination state.

Do not add a separate repository layer for v1. Repositories over the service layer would be extra indirection unless implementation reveals repeated query or mapping complexity.

### Dependency Injection and Test Strategy

Status: Accepted for v1

Use protocol-based dependency injection at the service boundaries. Persistence, sync, location, WeatherKit, photo import/media processing, mail composition, clocks, and other system-facing capabilities should each expose small protocols shaped around the app's use cases.

Production code should inject concrete service implementations through initializers, environment values, or a lightweight app dependency container. Tests should use mocked or fake implementations of the same protocols so model logic, workflows, and view models can be exercised without real CloudKit, WeatherKit, location, photo library, mail, clock, or file-system side effects.

### Model Shape

This is the intended v1 persistence shape. Names may change during implementation, but the responsibilities should stay close to this split.

#### Blog

Represents one complete shared blog workspace.

Suggested fields:

- `id: UUID`
- `title: String`
- `createdAt: Date`
- `updatedAt: Date`
- `syncMetadataID`

Notes:

- Each app instance can view and edit one Blog at a time.
- Accepting a shared Blog hides any local Blog after a warning.
- Blog settings can live directly on `Blog` for v1 unless they grow enough to justify a separate table.
- The active Trip is derived from Trips whose date range has no `endLocalDay`; do not store a separate `activeTripID`.

#### Blogger

Represents a contributor to a Blog.

Suggested fields:

- `id: UUID`
- `blogID: Blog.ID`
- `displayName: String`
- `createdAt: Date`
- `updatedAt: Date`
- `cloudKitParticipantIdentifier: String?`
- `syncMetadataID`

Notes:

- v1 permissions are intentionally flat: every Blogger can edit everything in the shared Blog.
- Future public versions may add role and permission fields.

#### BlogItem

Represents atomic authored content. Its Journal day and Trip membership are derived from its retained date fields.

Suggested fields:

- `id: UUID`
- `blogID: Blog.ID`
- `authorID: Blogger.ID`
- `lastEditorID: Blogger.ID?`
- `blogText: String?`
- `createdAt: Date`
- `updatedAt: Date`
- `lastEditedAt: Date?`
- `itemDate: Date`
- `itemTimeZoneIdentifier: String?`
- `localDay: String`
- `latitude: Double?`
- `longitude: Double?`
- `locationName: String?`
- `countryCode: String?`
- `weatherTemperatureCelsius: Double?`
- `weatherConditionCode: String?`
- `deletedAt: Date?`
- `syncMetadataID`

Notes:

- A persisted BlogItem must have non-empty `blogText` or at least one PhotoItem.
- `lastEditorID` and `lastEditedAt` record the most recent user-driven edit. They remain nil on creation and are not changed by automatic location or weather enrichment.
- `itemDate` is the absolute datetime used for ordering.
- `itemDate` cannot be in the future.
- `localDay` uses canonical ISO 8601 calendar-date format, `YYYY-MM-DD`.
- `itemTimeZoneIdentifier` and `localDay` allow the app to reconstruct the DayPost date even when the device timezone changes later.
- The BlogItem UI should show a small not-yet-uploaded indication when the BlogItem, any PhotoItem, or any required MediaAsset has pending or failed CloudKit upload state.
- Prefer deriving this indication from SQLiteData/CloudKit sync metadata rather than adding a separate user-editable model field.
- BlogItems use soft delete via `deletedAt` for sync conflict tolerance and user recovery. Recovery clears `deletedAt`; permanent deletion is only available for an already-deleted BlogItem.

#### PhotoItem

Represents one photo belonging to a BlogItem.

Suggested fields:

- `id: UUID`
- `blogID: Blog.ID`
- `blogItemID: BlogItem.ID`
- `mediaAssetID: MediaAsset.ID`
- `photoCaption: String?`
- `photoDate: Date`
- `createdAt: Date`
- `updatedAt: Date`
- `syncMetadataID`

Notes:

- PhotoItems are displayed in ascending `photoDate`, `createdAt`, and `id` order.
- PhotoItems are hard-deleted when removed individually from a post or when their already-deleted BlogItem is permanently deleted. They remain attached while the BlogItem is soft-deleted.
- PhotoItem has no persisted position; chronological metadata is the stable ordering rule.
- Multi-photo sync treats the BlogItem, its PhotoItems, and their MediaAssets as one user-visible aggregate.

#### MediaAsset

Represents a durable media file associated with a BlogItem or Trip.

Suggested fields:

- `id: UUID`
- `blogID: Blog.ID`
- `kind: String`
- `localOriginalPath: String?`
- `cloudAssetIdentifier: String?`
- `filename: String`
- `mimeType: String`
- `pixelWidth: Int?`
- `pixelHeight: Int?`
- `createdAt: Date`
- `updatedAt: Date`
- `syncMetadataID`

Notes:

- v1 supports photos only.
- The only allowed v1 `kind` value is `photo`.
- Future video support can reuse this table by adding video-specific metadata.
- Thumbnails should be generated cache files, not source-of-truth records.

#### Trip

Represents a user-defined date range and metadata for grouping DayPosts.

Suggested fields:

- `id: UUID`
- `blogID: Blog.ID`
- `title: String`
- `description: String`
- `startLocalDay: String`
- `endLocalDay: String?`
- `heroImageAssetID: MediaAsset.ID?`
- `createdAt: Date`
- `updatedAt: Date`
- `closedAt: Date?`
- `syncMetadataID`

Notes:

- A Blog may store multiple Trips.
- Trips in the same Blog must not have overlapping local date ranges.
- An open Trip has no `endLocalDay`, so no later Trip can start until the open Trip is closed.
- A Trip contains zero or more DayPosts, one for each local midnight-to-midnight period in its date range that contains at least one BlogItem.

#### MailingList

Represents the single shared mailing list for a Blog in v1.

Suggested fields:

- `id: UUID`
- `blogID: Blog.ID`
- `name: String`
- `createdAt: Date`
- `updatedAt: Date`
- `syncMetadataID`

Notes:

- v1 has exactly one MailingList per Blog.
- Multiple mailing lists are out of scope for v1.
- The MailingList gives publish history a stable list reference even if recipients change later.

#### Subscriber

Represents one shared mailing-list recipient.

Suggested fields:

- `id: UUID`
- `blogID: Blog.ID`
- `mailingListID: MailingList.ID`
- `emailAddress: String`
- `displayName: String?`
- `createdAt: Date`
- `updatedAt: Date`
- `syncMetadataID`

Notes:

- Subscribers belong to the Blog's single v1 MailingList.
- The subscriber list is shared Blog data.
- Sending email remains a deliberate native compose action, not automatic background publishing.

#### PublishEvent

Represents one initiated DayPost email send.

Suggested fields:

- `id: UUID`
- `blogID: Blog.ID`
- `tripID: Trip.ID?`
- `localDay: String`
- `mailingListID: MailingList.ID`
- `initiatedAt: Date`
- `initiatedByBloggerID: Blogger.ID`
- `recipientCount: Int`
- `syncMetadataID`

Notes:

- PublishEvent is included in v1 so the app can detect that a DayPost has already been sent and avoid accidental duplicate mails.
- A PublishEvent records the date, the MailingList used, and the Blogger who initiated the send.
- `tripID` is optional so a DayPost can be sent even if it belongs to the unassigned holding area rather than a formal Trip. If v1 later forbids sending unassigned DayPosts, make this non-optional.
- PublishEvent stores send metadata only. It does not store the generated email body or rendered DayPost content; the sender's sent mailbox is the content record for v1.
- The app should allow an intentional resend, but it must be an explicit action in response to an existing PublishEvent.
- The resend warning should indicate whether the DayPost content appears to have changed since the previous send. This can be derived by comparing the previous PublishEvent's `initiatedAt` with the latest `updatedAt` across all leaf BlogItems included in that DayPost.

### Derived Views

#### DayPost

DayPost is not stored in v1.

It is a display object representing one local midnight-to-midnight period. For a given Blog and local day, there is zero or one DayPost. It contains the non-deleted BlogItems for that local day, ordered by `itemDate` and stable identity, as `blogItems: [BlogItemDisplay]`.

The itinerary is derived from the ordered locations of the DayPost's BlogItems. The summary weather condition is derived from the weather fields on the DayPost's BlogItems.

#### Unassigned Trip

The Unassigned Trip is not stored in v1.

It is derived from non-deleted BlogItems whose `localDay` is outside every stored, non-deleted Trip date range. There is no separate placement or recovery state.

### Constraints and Indexes

The initial database schema should include indexes for the main read paths:

- `BlogItem(blogID, localDay, itemDate)`
- `BlogItem(blogID, itemDate)`
- `BlogItem(authorID)`
- `PhotoItem(blogItemID, photoDate, createdAt, id)`
- `PhotoItem(mediaAssetID)`
- `PhotoItem(blogID)`
- `Trip(blogID, startLocalDay, endLocalDay)`
- `MailingList(blogID)`
- `Subscriber(mailingListID, emailAddress)`
- `PublishEvent(blogID, localDay)`
- `PublishEvent(mailingListID, initiatedAt)`
- `MediaAsset(blogID)`

Recommended constraints:

- BlogItem must have either non-empty blog text or at least one PhotoItem.
- There should be exactly one MailingList per Blog in v1.
- Subscriber email should be unique per MailingList, case-insensitively if practical.
- Trips for the same Blog must not have overlapping local date ranges, enforced in app logic first and with database constraints if practical.

### Migration Posture

The issue 195 model is a pre-release reset point. Historical migrations and data-conversion code are removed, and development local/CloudKit data is reset rather than migrated. The database has one baseline migration that creates the complete multi-photo schema.

Schema changes after this baseline should use explicit migrations unless Rog/Jane approve another pre-release reset. Keep the schema small and avoid speculative tables for future public permissions, rich text, web publishing, or video.

### Open Implementation Questions

- Exact media upload lifecycle and retry behavior for large photos.
- Exact duplicate-send and resend warning copy.
- Exact warning text and data handling when accepting a shared Blog hides the local Blog.

## UI Stack

Status: Accepted for v1

### Decision

InstaBlog will use SwiftUI as its primary UI stack.

UIKit will be used only for targeted interoperability where Apple framework surfaces require it or where UIKit remains plainly stronger than SwiftUI for a specific feature.

### Context

InstaBlog is a new native iOS and iPadOS app targeting iOS 27.0+. Its main interface is data-driven:

- Trip lists and completed Trip browsing.
- BlogItem creation, detail, edit, and delete flows.
- Derived Trip and DayPost presentation with multi-photo BlogItems.
- Subscriber list management.
- Sync and sharing status.
- Manual DayPost email composition.

The app does not have an existing UIKit codebase, so there is no migration value in starting with UIKit. The product also needs adaptive iPhone and iPad layouts, modern navigation, previews, and tight integration with observable app state.

### Why SwiftUI

SwiftUI is the best default because it provides:

- Modern Apple-native UI for new iOS and iPadOS apps.
- Declarative views that fit SQLiteData-backed query state and derived display models.
- Strong support for adaptive layouts across iPhone and iPad.
- Native integration with Swift concurrency and observable state.
- Fast iteration through previews for Trip, BlogItem, DayPost, and settings states.
- Good alignment with modern HIG patterns, SF Symbols, toolbars, sheets, and navigation.

SwiftUI should own the app shell, navigation structure, lists, forms, editors, detail views, settings, and status surfaces.

### UIKit Interoperability

UIKit should be treated as an interoperability island, not a competing app architecture.

Expected UIKit bridge cases:

- `MFMailComposeViewController` for composing DayPost HTML email.
- `UICloudSharingController` for CloudKit share invitation and participant management.
- `UIViewControllerRepresentable` wrappers for UIKit controllers used from SwiftUI.
- TextKit/UIKit only if rich text or advanced text editing becomes a real requirement.
- Other UIKit components only when a required Apple API has no adequate SwiftUI surface.

UIKit bridge code should stay small, focused, and isolated behind SwiftUI-facing views or services.

### Non-Goals

- Do not build the app shell in UIKit.
- Do not introduce UIKit view controllers for ordinary list, form, navigation, or detail screens.
- Do not use UIKit just to avoid learning SwiftUI layout, navigation, or state patterns.
- Do not add a separate UI architecture framework.

### Open Implementation Questions

- Exact iPad navigation structure: likely `NavigationSplitView`, but confirm against the first real Trip and BlogItem flows.
- Whether BlogItem blog-text editing needs plain SwiftUI text editing for v1 or a future TextKit-backed editor for rich text.
- How much Liquid Glass adoption is appropriate for iOS 26.5 while preserving readability over photos.

### Journal Inline Text Editing (iPad)

Status: Accepted for v1 (issue #299)

On iPad, blog-item text in the Journal list is editable inline to keep the narrative flow without opening the detail view.

- Tapping a blog item's text enters an inline editor instead of navigating to the detail view. The editor is a SwiftUI `TextEditor` (not a `TextField(axis: .vertical)`): `TextField` renders a `VerticalTextView` that uses the hardware-only `presses` API, so a hardware-keyboard Return submits and loses focus instead of inserting a newline (FB17642828). `TextEditor` inserts a newline on Return for both software and hardware keyboards. The editor auto-grows with its text via a hidden measuring `Text` + `GeometryReader`, clamped to a few lines, with a custom placeholder overlay.
- Text-only entries show a trailing disclosure (chevron) button that opens the detail view, since tapping their text edits instead of navigating. Photo entries keep the whole-card tap-to-navigate behaviour.
- Edits commit on focus loss (tap elsewhere, scroll, or the software keyboard's dismiss button). Unchanged text exits without a mutation. With a hardware keyboard, Return inserts a newline without releasing focus, and Esc (via `.onKeyPress` on the card) releases focus and commits. A hidden `keyboardShortcut(.escape)` button was tried and rejected; the hardware-keyboard Esc path needs manual verification on device, since the iPad simulator cannot inject hardware keys in UI tests.
- If an item has no photos and its text is emptied, focus loss silently deletes the entry (soft delete via `deleteBlogItem`). There is no confirmation dialog, so the action is intentionally destructive; photo entries keep an empty caption.
- Committing an inline edit goes through a dedicated text-only store path (`updateBlogItemText(id:blogText:)`) that writes only the text plus edit metadata (`updatedAt`, `lastEditorID`, `lastEditedAt`). It does not reuse `BlogItemUpdateRequest`, so it can never rewrite fields (date, location, weather, or the retained-photo set) from a stale display snapshot or corrupt `weatherConditionCode` with a display description. The retained-photo set is untouched, so photos added on another device can never be deleted by a text edit.
- Inline editing is gated to iPad; iPhone keeps the existing tap-to-navigate behavior.

### Email Publishing Format

Status: Accepted for v1

V1 email should be simple HTML, not plain text plus attachments. Inline images are part of the v1 reading experience.

Target clients are Apple Mail, Gmail, and free Outlook-family clients. The HTML should be deliberately boring: simple document structure, paragraphs, headings if needed, inline images, conservative inline styles, no JavaScript, no remote assets, no complex responsive layout, and no dependence on web fonts or advanced CSS.

Images should be included in the email and pre-scaled to roughly match Apple Mail's "Large" image size behavior on desktop. The app should generate those resized images locally before presenting the compose sheet.

Use native Apple mail composition rather than a third-party mail provider or custom SMTP. The expected implementation surface is `MFMailComposeViewController` with `setMessageBody(..., isHTML: true)` and attached/embedded image data. If there is no standard Apple HTML composer beyond MessageUI, do not build one for v1.

Known limitation: `MFMailComposeViewController` is available only when the device can send mail through a configured Mail account. For v1, handle unavailable mail composition with a clear in-app message rather than adding a third-party mail provider.

The exact HTML template, image dimensions/compression policy, inline-image attachment mechanism, and duplicate-send warning copy can be chosen during implementation within this decision. The warning should distinguish between resending unchanged content and resending after one or more leaf BlogItems changed.

## Implementation Setup Notes

Document the required Apple capabilities and privacy strings when implementation reaches each service: CloudKit, WeatherKit, location, photo library access, and mail composition. This should include development versus production CloudKit setup and any manual Apple Developer configuration steps.

For parallel builds, create explicit App IDs for `com.jonesthevan.blog.InstaBlog.Debug` and `com.jonesthevan.blog.InstaBlog.LiveDebug` in Certificates, Identifiers & Profiles. Enable iCloud with CloudKit support, associate both with the existing `iCloud.com.jonesthevan.blog.InstaBlog` container, and enable Push Notifications and WeatherKit to match the main App ID. Refresh Xcode's managed provisioning profiles afterward. Live Debug uses development APNs because it is development-signed, while its explicit iCloud container environment is Production.

The legacy Development-to-Production migration is complete. The temporary **InstaBlog Migration Export** scheme and its build variant, which exported pre-isolation Development data through the legacy `com.jonesthevan.blog.InstaBlog` bundle identifier with CloudKit Development, were removed after the transfer finished (issue #374).

## References

- `Product Requirements Document.md`
- `.agents/skills/axiom-data/SKILL.md`
- `.agents/skills/axiom-data/skills/sqlitedata.md`
- `.agents/skills/axiom-data/skills/cloud-sync.md`
- `.agents/skills/axiom-data/skills/cloudkit-ref.md`
- `.agents/skills/axiom-data/skills/storage.md`
- `.agents/skills/axiom-swiftui/SKILL.md`
- `.agents/skills/axiom-design/SKILL.md`
- `axiom-uikit/SKILL.md`
