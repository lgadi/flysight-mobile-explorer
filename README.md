# FlySight Mobile Explorer

An iOS 17+ SwiftUI app for connecting to FlySight 2 over Bluetooth, browsing
and transferring files, and safely editing `CONFIG.TXT`.

## Development

The Xcode project uses the sibling `../flysight-ios-core` Swift package. Open
`FlySightMobileExplorer.xcodeproj`, select the **FlySight** scheme, choose a
physical iPhone or iPad, and run. Bluetooth is unavailable in the simulator,
but the simulator build remains useful for compile and layout checks.

The app bundle identifier is `com.gadi.flysight.mobile`, the minimum deployment
target is iOS 17, and both iPhone and iPad are supported.

## V1 capabilities

- Pair, remember, reconnect, disconnect, and forget FlySight devices.
- Browse and refresh directories over BLE.
- Preview UTF-8 text up to 256 KiB.
- Download into the app's Documents container and export through the share sheet.
- Import and upload files, create directories, and delete entries with confirmation.
- Edit all scalar firmware configuration fields and repeated speech, alarm, and
  silence-window groups, or use the raw editor.
- Preserve comments, whitespace, line endings, ordering, repeated groups, and
  unknown settings when structured values are changed.
- Guard configuration saves with device/revision checks, a local backup,
  read-back verification, and one attempted restore.

Transfers are foreground-only in v1. Moving the app out of the foreground
cancels active upload/download work so the next device operation can recover.

## Verification

Run shared package tests:

```sh
cd ../flysight-ios-core
swift test
```

Compile the app without signing:

```sh
xcodebuild -project FlySightMobileExplorer.xcodeproj \
  -scheme FlySight -sdk iphonesimulator -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```

Real-device Bluetooth and destructive file/configuration operations remain a
manual release gate; see `RELEASE_CHECKLIST.md`.
