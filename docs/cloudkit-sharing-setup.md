# CloudKit Sharing Setup

InstaBlog uses the CloudKit container `iCloud.com.jonesthevan.blog.InstaBlog` for the app bundle identifier `com.jonesthevan.blog.InstaBlog`.

## Checked-in configuration

The repository contains:

- `AppCloudKitConfiguration.containerIdentifier` set to the container above.
- CloudKit, container, key-value-store, and development push entitlements in `InstaBlog.entitlements`.
- iCloud and Push Notifications target capability metadata.
- `CKSharingSupported = true` and the `remote-notification` background mode in `Info.plist`.

These files do not create the container, update the App ID, or generate a provisioning profile. Those are manual Apple Developer/Xcode actions.

## One-time Apple Developer and Xcode setup

1. In Certificates, Identifiers & Profiles, open the explicit App ID for `com.jonesthevan.blog.InstaBlog`.
2. Enable iCloud with CloudKit and Push Notifications. Create or select exactly `iCloud.com.jonesthevan.blog.InstaBlog`; do not select a differently named container.
3. Grant the App ID access to that container and save it.
4. Regenerate development and distribution provisioning profiles after changing capabilities, or allow Xcode automatic signing to refresh them.
5. In Xcode, select the InstaBlog target, then Signing & Capabilities. Confirm iCloud is enabled with CloudKit selected and the same container checked. Confirm Push Notifications is enabled.
6. Add Background Modes if Xcode does not already show it and select Remote notifications. The checked-in Info.plist already contains `remote-notification`.

Do not change the checked-in development team merely to resolve a local signing error. A team administrator must grant container access or refresh the correct profile.

## Development and production

For #487, bootstrap Development and confirm the shared BlogItem fields `isPublished` and `publicationUnconfirmed` before promoting the schema. Existing records decode both fields as false. Release the updated receiver and app together. Receiver startup resets previously published entries to private once per blog.

CloudKit development and production are separate environments with separate data. Debug/device development builds normally use the development environment. TestFlight and App Store builds use production.

Create representative development records first. Before distributing a build, use CloudKit Console to inspect the schema and deploy the development schema to production. Schema deployment does not copy records. Repeat deployment after later record-type or field changes.

Shared website settings add the `websiteServerAddress` and `websiteContactEmail` fields on `blogs` and the `blogWebsiteHeaders` record with its image asset. The Debug launch argument `-bootstrap-development-cloudkit-schema` seeds these in the development container along with the other journal types. Verify both fields and the record type in CloudKit Console before promoting the schema.

The shared `InstaBlog Live` scheme runs `scripts/verify-cloudkit-schema.sh` as a Release archive pre-action. The pre-action exports the Development and Production schemas with `cktool` and blocks the archive unless the files match. `cktool` must have an Apple Developer management token available through its keychain or the `CLOUDKIT_MANAGEMENT_TOKEN` environment variable. The team and container can be overridden with `CLOUDKIT_TEAM_ID` and `CLOUDKIT_CONTAINER_ID` when needed.

The checked-in `aps-environment` value supports development signing. Distribution signing/provisioning must supply the production push entitlement. Verify the archived app's signed entitlements before upload.

## Account and device behavior

CloudKit sharing requires an iCloud account. When signed out, InstaBlog remains local-first, but sharing and CloudKit synchronization are unavailable; the app must not discard local Blog data.

End-to-end share testing needs two different iCloud accounts, preferably on two physical devices. Simulator builds verify configuration and local presentation but do not establish that production signing, push delivery, or invitation handoff works on devices.

Suggested owner/invitee test:

1. On the owner device, create a Blog with text records and photos, and wait for synchronization.
2. Create a share and invite the second account.
3. Accept the invitation on the invitee device and verify the shared Blog becomes active while the invitee's former local Blog remains preserved but hidden.
4. On the invitee device, read existing records and photos, then add and edit text and photo content.
5. Verify the owner receives the writes and photo bytes, then edit on the owner device and verify the invitee receives those changes.
6. Relaunch both devices and repeat a write after an offline/online transition.

Verify that **Manage Sharing** opens the existing share on both devices. The owner can manage participants, and the invited user can leave the share.

## Photo sync tests

`PhotoSyncRoundTripTests` saves an entry without an open trip and checks it in a second database with its own photo directory. The test copies SQLite rows in two stages to simulate text arriving before the photo. It verifies the waiting state, downloaded bytes, caption and a repeat sync. The default test uses an in-memory stand-in for CloudKit.

To exercise Apple's asset storage, sign a simulator into a test iCloud account in Settings. Set `SIMULATOR_UDID` to its identifier from `xcrun simctl list devices available`. Run this from the repository root.

```sh
TEST_RUNNER_INSTABLOG_TEST_CLOUDKIT=1 xcodebuild test \
  -project InstaBlog/InstaBlog.xcodeproj -scheme InstaBlog \
  -destination "id=$SIMULATOR_UDID" -parallel-testing-enabled NO \
  -only-testing:InstaBlogTests/PhotoSyncRoundTripTests
```

Check that `developmentCloudKitPhotoTransfer` ran and passed. It requires InstaBlog Dev and the Development environment. It uploads a generated JPEG to a unique temporary private zone, fetches it through the app's media service and removes that zone. A missing account fails the opt-in run before it creates a zone.

Both tests simulate structured record delivery. To check that part too, sign two simulators into the same test account and run InstaBlog Dev normally on both. Save a photo with a caption while no trip is open. Check that the other simulator receives both text and photo, then relaunch and confirm the photo still opens. Use physical devices to check background delivery.

## Troubleshooting

- An error that the container is missing or unauthorized usually means the App ID is not associated with `iCloud.com.jonesthevan.blog.InstaBlog`, or the signed provisioning profile predates that association.
- If `codesign -d --entitlements :- InstaBlog.app` does not show the expected iCloud container, CloudKit service, key-value-store, push, and application identifier values, refresh signing assets rather than adding unrelated entitlements.
- If invitations arrive but content does not sync, confirm both accounts are signed into iCloud, the app environments match, and the CloudKit schema has been deployed for TestFlight/App Store testing.
- If background updates do not arrive, confirm Push Notifications, the `remote-notification` background mode, device network access, and the signed `aps-environment`.
- Entitlement/profile mismatch failures must be fixed in the Developer portal and provisioning profile. Do not hand-add unsupported entitlement keys to bypass signing validation.
