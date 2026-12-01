# Functional audit and Clean Up coverage — 29 November 2026

Checked that each feature does what it says: what Clean Up finds, ticks and removes, which files count as duplicates, what uninstalling an app takes with it, and whether the figures shown are right. Clean Up's results were then compared with another cleaner's to find caches it missed.

## Clean Up

- **Never Clean:** the list now covers actions run by tools (Homebrew, Docker, simulators). If a tool would change a listed folder, the whole item is left out.
- **Changed files:** old logs and Mail attachments that change after the scan are kept.
- **Simulators:** unavailable simulators start ticked only when their runtime is really gone. No runtime is called unused if the simulators can't be listed. A runtime that `simctl` lists twice is counted once.
- **Deleted apps:** a lone preference file or group container isn't treated as a leftover. Group containers that an installed app is signed to use belong to that app.
- **Developer caches:** more package caches are listed. Caches that need a command or a long download to get back have moved out of App caches, which starts ticked. Items now say what isn't downloaded again.
- **Other fixes:** Safari's cache in its container is included. Ollama models that share all their files are listed. Time Machine snapshots claim no size. A folder left behind in `/Volumes` isn't treated as a connected drive.
- **Emptying the Trash:** this now also deletes items whose names are protected elsewhere, such as photo libraries.
- **Results:** freed space is zero when nothing was deleted. Trash moves are counted from what actually moved, and a file already removed by hand isn't an error. After Stop, the item in progress reports what was really removed. Results stay available if you open another section before the clean finishes. History leaves out failed items, and cleans that removed nothing.

### Caches that were missing

- Each open app with at least 10 MB of caches gets a locked row that unlocks when the app quits. Smaller ones are mentioned in a note. App extensions no longer lock their app's caches, and rows are named after the app, not its helper.
- Added a short list of macOS caches, Xcode's device install files, clang's module cache, and third-party apps' folders in the account's cache folder under `/var/folders`. Other Apple caches are still left alone. Each `PathSafety` exception covers one exact folder or a narrowly defined type of folder.
- The clang, SwiftPM and pip caches start ticked, whatever their size. No other developer cache does.

### Downloads

Downloads is now its own section, with installers included. Every finished download has its own row with its size and modification date, largest first. Past 200 rows, the rest share one row. Hidden files, symbolic links and unfinished downloads are left out. Nothing starts ticked, and downloads only go to the Trash. If someone chose **Always Skip** for the old row that grouped installers (`general.installers`), their installers are still left out.

## Other features

- **Large Files:** empty files and files with a resource fork are never treated as duplicates. When dates match, Finder copies aren't kept in place of the original. Hard links count as one file, and copies that may share storage are marked. If the copy to keep changed after the scan, the ticked copies stay. Never Clean folders and Music and TV media are left alone. Folder names such as "Build" are skipped only inside projects, and sizes use decimal megabytes.
- **Photos:** Never Clean folders are left out when scanning and moving files. A RAW file and its JPEG or HEIC count as one shot, and files stored only in iCloud aren't opened. In Large Files and Photos, Put Back restores the duplicate sets and similar groups.
- **Applications:** files shared with another app or another copy of the same app start unticked. Version-numbered folders are matched only to their own app. Apps one folder down are listed. Last-opened dates come from Spotlight. An app this account can't move isn't quit, and nothing moves while something inside the app is still running or that can't be checked.
- **Login Items:** items that are switched on but not loaded by macOS show as off, with a pointer to System Settings. Turned-off apps on a disk that isn't connected are remembered.
- **Disk Usage:** the four parts always add up to the size of the disk. Going back to a folder whose listing was released measures it again.
- **System Monitor:** GPU power is counted once, and the startup disk's details come from its data volume. Free space matches Finder's where macOS reports it. Process lists work in regions that use decimal commas, the energy list leaves out `top`, and charts start again after a pause.
- **Open at login:** no longer turns on or locks **Show CachePop in the menu bar**. CachePop can also be opened from the Dock.

## Tests

- Added five `FunctionalAudit…Tests` suites and `CleanUpCoverageTests`, and updated the tests for the changes above.
- Checked which changed lines in non-view code no unit test ran, and added tests for the gaps that were safe to cover. These cover browser profiles added to Never Clean after the scan, files that couldn't be moved, sizes shown as an upper limit, whether the History total counts as measured, partial app-name matches, app groups in signatures, the message when running programs can't be checked, and which Downloads rows are single files.
- The test for a runtime listed twice relied on dictionary order, so it only sometimes checked replacing the unusable entry with the ready one. A new test always checks both orders.
- Two System Monitor tests failed if a reading took more than 500 ms. They include real hardware readings, so one of them sometimes failed on a busy Mac. Both now check that no slow query finished before the reading came back.
- The test that sampling time counts toward the one-second refresh interval now leaves over a second to spare instead of 0.35 seconds. It still fails if sampling time is added to the interval.
- Added a UI test for the Downloads list. The test for choosing entries now uses the Trash row, because the grouped installers row is gone.

## Verification

- All 466 unit tests in 64 suites passed in one serial run.
- The app, unit tests and UI tests compile.
- The Downloads list was checked with demo data in light and dark mode, including an installer package, a disk image, a folder, a small file and a very long name.
- A scan of a real Mac, before the Downloads section's final layout and the new ticked caches, was read-only. `PathSafety` refused none of the files in its dry run, and nothing was deleted.

Not verified:

- **UI tests weren't run**, including the new and changed ones, because they control the mouse and keyboard.
- The new cache items were deleted only in tests, never on a real Mac.
- The Open at login change was covered by unit tests but not tried by logging in again.
- A few steps can't be unit-tested safely: macOS's own list of installed copies of an app, the administrator password prompt for system login items, dragging an item out of the menu bar, and adding the account's real `/var/folders` caches to a scan. The path rules for those caches do have tests.
