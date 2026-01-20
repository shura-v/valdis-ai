# Release Builds (App Review)

This project is a single multi-platform target. Build two archives: iOS and macOS.

Checklist
- Bump version/build in Xcode for the Valdis target.
- Update `docs/CHANGELOG.md` (newest entry first).
- Review `docs/app-review.md` and copy into App Review Notes.
- Signing set to Automatic for App Store distribution.

CLI archives
```sh
# iOS App Store archive
xcodebuild archive \
  -project Valdis.xcodeproj \
  -scheme Valdis \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/Valdis-iOS.xcarchive

# macOS App Store archive
xcodebuild archive \
  -project Valdis.xcodeproj \
  -scheme Valdis \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath build/Valdis-macOS.xcarchive
```

Upload to App Store Connect
- Open Xcode Organizer (Window -> Organizer), select the archive, then Distribute App -> App Store Connect -> Upload.
- If signing fails in CLI, re-run with `-allowProvisioningUpdates`.
