# Dead code audit — 22 December 2026

Checked the app, the fan helper, the code they share, and both test targets, the same way as the [audit of 1 December](2026-12-01-dead-code-audit.md): Debug, test and Release builds were indexed, and every reference was followed from where code starts running. Text searches looked for names, parameters and options used only once. Imports and protocol conformances were also tried without, in a scratch copy, to see which ones the compiler needs. App behavior is unchanged.

## Removed

- **Never used:** `OrganizeViewModel.isBusy`, `AppTheme.Typography.figure` and `Hue.wash`.
- **IDs nothing reads:** `Identifiable` and `id` on `AppFilter`, `MaintenanceTaskID`, `PhotoIssue`, `PhotosViewModel.Tab`, `SmartScanViewModel.Category`, `FanControlViewModel.Mode`, `MonitorPage` and `FeatureIntroPoint`.
- **Used only by tests:** `LargeFilesScanner.hashContents`, the two-argument `LeftoversScanner.isOwned`, and `menuBarFanSpeed` for a whole snapshot. The tests now call what the app uses.
- **Never set:** the `gap` option of `BreakdownGeometry.widths`. It's now a constant that the bar uses too.
- **Imports:** AppKit in `AdminMaintenance` and `MenuBarItemLayout`. Three view models imported SwiftUI but only need Foundation and Observation.

## Kept

- **Counters for tests:** `isReadingDisk`, `listingsMade`, `retainedPhotoCount`, `inUse`, `waitingCount`, `cachedExtensionCount`, and `count` on `FixedFolders` and `AppGroupSignatures`. Tests need them to check limits on private storage.
- **Used in ways the index doesn't show:** `CodingKeys`, settings choices listed through `allCases`, the app delegate, `$showsOther`, and SMC fields that match the hardware's layout.
- **Imports that name a framework the file uses,** such as QuartzCore and DiskArbitration, though it would compile without them.

## Tests

All 711 unit tests pass, Release builds for arm64 and x86_64, and the architecture check passes. A second scan found nothing more. The UI tests compile but weren't run, because they take over the mouse and keyboard.
