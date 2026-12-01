# Dead code audit — 1 December 2026

Checked the app, the fan helper, the code they share, and both test targets. The cleanup changed 50 files, with 199 lines removed and 41 added. App behavior is unchanged.

## How it was checked

1. **Index:** debug, test and Release builds were indexed, and the symbols were read with `libIndexStore`. Starting from where code begins running, the analysis followed every reference, including calls through protocols and from macOS. That finds unused code even when only other unused code refers to it. It was repeated after the first cleanup and found nothing new.
2. **Text:** a separate search listed every name that appears only once. Apart from known exceptions, it found nothing the index had missed.
3. **Source:** each result was checked in the source before anything was removed.

The first version of the check for properties that are never read found nothing. That was a fault: it counted each write as a read, because a write calls the setter. Initializer labels in the index aren't reads either. Fixing this found `isRemovable`, `isFullyCharged`, `MonitorLogRecord.date` and `WebApp.owner`.

## Removed

- **Never used:** `purgeableBytes()` and its protocol requirement, `AppUninstallerEngine.shared` and the Applications initializer that used it, `thermalExplanation`, `UsageMenuKind.hue`, `PhotosLibraryAccess.settingsURL`, `Color.init(hex:alpha:)`, one `TapeHeader` initializer, and `NeverCleanList.protectedFolders(inside:)`. Also the title, ID and conformances of `ProcessSort`, and `CaseIterable` on `AppSection`.
- **Duplicate constants:** `GeneralScanner.chromiumMarkers`, `DiskUsageScanner.minimumRowBytes` and `PhotoAnalyzer.blurrySharpness`. Their comments, where they had any, are now on the constants still in use.
- **Set but never read:** drives' removable status, which was also read from the hardware each time, the battery's fully charged status, the date on monitor log records (it's already in their values), and the name in `WebApp`, which is now just a list of folders.
- **Never set:** `CleanupEntry.inUseCheck`, as all 11 places that create an entry left it empty. Items still use their own check. Also the second line in `MonitorChart`, with the `DualSparkline` view and background option only it used, `TapeFigure.unitSuffix`, and `PermissionPromptView.onOpenSettings`.
- **Used only by tests:** `CPUCoreTopology.average`, `MenuBarItemLayout.contentWidth`, and `LargeFilesResult.reviewBytes`, which repeated the view model's total. `ProcessSnapshot.empty`, `ToolPaths.none` and `scanApplications()` moved to the test helpers. The tests now call the real `CleanupEntryBuilder.entries` instead of a wrapper.
- **Imports and headings:** 13 unneeded imports and 4 section headings with nothing under them. The compiler showed that a 14th import was needed, so it was kept.

## Kept

- **Used in ways the index doesn't show:** `CodingKeys` used by `Codable`, the app delegate property, `$showsOther`, settings choices shown through `allCases`, and the fan helper's XPC methods.
- **Needed as they are:** SMC fields that match the hardware's layout, and the helper's `setAutomatic`, for helper protocol compatibility.
- **Compared or kept in memory:** values used to tell whether a file has changed, values saved as JSON, and properties that keep menu bar items and observers alive.
- **Test support:** `FileKind.cachedExtensionCount`, which a test needs to check the limit on a private cache, and the memory a test fills on purpose to check it's released.
- **Style options:** settings such as `Spinner.color` and `Tape.height`. Nothing changes them, but their values are used for drawing.
- **The screenshot tour:** it's debug-only and started by hand, so nothing else in the project refers to its launch options.

## Tests

- All 507 unit tests pass. The core test now checks how cores are named, because the function it tested is gone. The Time Machine test keeps every expectation, without its stand-in for `purgeableBytes()`.
- The architecture check passes. Release builds of the app and fan helper for arm64 and x86_64, and the UI tests compile. There are no new compiler warnings.
- **UI tests weren't run**, because they take over the mouse and keyboard.
