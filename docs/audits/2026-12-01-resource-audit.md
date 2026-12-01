# Resource and reliability audit — 1 December 2026

Looked for memory leaks, high memory use, wasted CPU, UI lag and other bugs, starting with the installed app: `sample`, `heap`, `footprint` and `leaks` on a copy that had been running for 7 hours. Each reader was then timed using the app's own source. Problems found by reading the code were checked against the source before anything was changed.

## Results

Whole-app figures are from optimized Debug builds in demo mode, with the window hidden. Each run had about 35 seconds to settle, then 45 or 60 seconds of measuring. "Tools" are the `ps` and `top` processes the app starts. Other work was running on the Mac, so treat these as approximate.

| Menu bar items, plus CachePop's icon | Before | After |
| --- | --- | --- |
| CPU, Memory, Network, Temperature and Drive: CPU use, app and tools | 6.6–7.7% of a core | 3.8–4.4% |
| The same items: memory | 88–98 MB | 43–52 MB |
| Battery instead of Network: CPU use, app and tools | 31–36% of a core | 4.7–5.0% |
| Battery instead of Network: memory | 99–113 MB | 40–46 MB |

The worst cases below were measured on the same Mac, but the before and after figures come from different test setups.

| Worst case | Before | After |
| --- | --- | --- |
| Cleaning 200 downloads, with a stand-in for the Trash | 16.2 s | 0.09 s |
| Ticking a file in Large Files: 3,000 large files, 5,000 sets of copies, 10,000 ticked | 225 ms | 3.8 ms |
| Ticking an item in Clean Up with 10,000 entries ticked (reading the selection only) | 103 ms | 6.7 ms |
| Scanning 10,000 old logs with 1 Never Clean folder | 12.0 s | 2.1 s |
| The same scan with 10 Never Clean folders | 20.2 s | 1.9 s |

## Memory and CPU

- **Menu bar readings:** each was drawn with SwiftUI's `ImageRenderer` whenever it changed. In a test that drew four every second, memory stayed at 66–68 MB, compared with 8 MB for `MenuBarCanvas`, which now draws them. Their sizes and layout are the same, and the text is slightly bolder. An item's image and tooltip change only with its reading, so an open tooltip no longer disappears every second.
- **`top`:** ran back to back while the Battery item was on, using about 28% of a core. It now runs every minute in the background and every 5 seconds while its list is showing.
- **`ps`:** ran every second in the background, at about 30 ms of CPU time each. It now runs every 5 seconds there, and still runs every second while a process list is showing. Popups still open with rows ready.
- **`pmset -g log`:** ran every hour, taking about 5 seconds of CPU time to print 10 MB, plus 0.6 seconds to read it. It now runs after launch, and later only after a gap in battery readings, at most once an hour. Only the lines that are needed are kept, and it runs at a low priority.
- **IOReport:** setting up its subscription takes 270 ms of CPU time. That happened each time the reading loop restarted, for example when a popup opened or the page changed. It's now done once. Restarting the loop also no longer clears the process lists.
- **Drive processes:** the Drive menu bar item and popup read every process's disk use each second, though only the Drive page shows it. It's now read only for that page.
- **Fan icon:** limited to 30 frames a second. Small speed changes no longer restart its animation.
- **Redraws:** a new System Monitor reading redraws the page, but not the toolbar and its menu. The sidebar no longer animates when only hidden text changes, and cards that aren't raised no longer have a clear shadow.

## UI lag and slow work

- **Long lists:** Large Files, Photos and Clean Up work out their totals once per change, not each time the page reads them. Clean Up's segment totals are also worked out once per update, not twice.
- **Moving files:** Large Files and Photos check Never Clean folders off the main thread. Large Files also checks for a remaining copy there.
- **Never Clean:** listed folders are looked up once for each group scanned and each item cleaned, not once per file. The path being checked is still looked up each time. A step whose time grew with the square of the number of files is gone.
- **Cleaning:** before each item, CachePop reads only the process list or simulator sets that item's check uses. Items made of a single file or folder aren't measured twice.
- **Disk Usage:** finished sizes appear right away instead of waiting for a slow folder.
- **Large Files scan:** checking whether each folder is a project no longer creates a URL for each marker.

## Bugs

- **Always Skip, simulators:** a skipped simulator's ID changes when its runtime is removed. It was then listed and ticked, and a clean could delete it. Skipping it under either ID now keeps it, in both the scan and the clean.
- **Always Skip, shared rows:** a skipped download that was no longer among the 200 largest could be moved to the Trash with "Smaller downloads". Small leftovers of deleted apps had the same problem. Skipped items now never join a shared row.
- **Uninstalling:** you could uninstall an app before its Library files had been found, which left them behind. If they were found while the confirmation was open, they could be removed without being listed in it. Uninstall now waits for them, and removes only what the confirmation listed.
- **Application sizes:** choosing another app while the first one's Library files were loading could leave the first without a Library size.
- **Android:** an image used by an emulator stored somewhere else was offered as unused. If an emulator's settings can't be read, for example on a disk that isn't connected, no images are offered and a note explains why.
- **Battery history:** charges logged as `(Charge: 80)` were ignored. On the Mac tested, that was 123 of 184 log lines with a charge.
- **System Monitor:** leaving a page that doesn't list processes and quickly coming back to CPU could stop its process list from updating.
- **Clean Up dialogs:** a search stays visible while it has text, so it can always be cleared. Two folders from one deleted project no longer share an entry ID. A "Smaller downloads" row with one file no longer looks like a file.
- **Open apps:** an app that opens or quits while CachePop is checking for open apps is no longer missed.
- **Login Items:** if the Open at Login list can't be read, the page says so instead of saying nothing starts with the Mac. When access is denied, it shows the button to allow it.
- **Photos:** if only the Photos library was chosen and access is off, the page says nothing was checked instead of showing empty results.

## Switching launch daemons

Fixed after the rest of the audit. Switching a daemon froze CachePop's interface and menu bar until the password prompt and `launchctl` finished. That also stopped the app's check that hands fans back at 95 °C.

A second copy of CachePop's program now asks for the password, so the main app keeps running. Both were checked without showing a prompt:

- **Name:** in a small test app, macOS's authorization service logged the same `.app` bundle for the app and for a second copy of its program. The test asked for administrator rights with prompts turned off, so it was refused straight away.
- **Dock:** by default, the second copy registered as an ordinary app. With its activation policy set to `.prohibited` before the script runs, it registered as background-only.

The second copy makes only this kind of change, and only when CachePop starts it. It refuses any file that isn't directly inside `/Library/LaunchDaemons`; before, `..` in a path wasn't refused. Only one password prompt can be open at a time, and if CachePop quits, the second copy exits too. The small test app confirmed that it exits, using a harmless script without a password prompt.

## Leaks

No leaks in CachePop's own code were found, either in `leaks` or by reading how objects are owned:

- The installed app had 0 leaks after 7 hours. Over 3 minutes, its number of memory allocations stayed about the same.
- In some test launches, `leaks` reported a small one-time cycle inside macOS's XPC code (`LNDaemonApplicationInterface`): 10–13 KB in both the old and new builds. In the old build, where it was checked twice, it didn't grow over 80 seconds.

These were short checks of only some features, so they can't rule out every leak.

## Tests

- All 507 unit tests pass. 42 are new: 34 in the `ResourceAudit…Tests` suites and 8 in `DaemonSwitchTests`. Five existing tests were updated for the changes.
- Ten of the audit's fixes and four parts of the daemon fix were undone in separate copies of the project. One of those four put the main-thread wait back. The new tests caught all fourteen.
- The architecture check passes. Release builds for arm64 and x86_64, and the UI tests compile.

## Not verified

- **UI tests weren't run**, because they take over the mouse and keyboard.
- The System Monitor process list fix, redraw changes, card shadows and dialog layout have no unit tests. They compile, but weren't checked on screen.
- **No real password prompt was shown**, and no real daemon was switched. The name in the prompt, its focus, a brief Dock icon as the second copy starts, and the prompt closing when CachePop quits haven't been checked on screen.
- The fan animation wasn't watched on a Mac with fans. Only the rule for when it changes speed is tested.
- Real Photos libraries, slow external disks and Intel Macs weren't tested.

## Still open

- **Hidden window:** the installed app still held 41 MB of graphics memory with its window hidden, about the size of three buffers for that window. A small test app didn't reproduce it, so it's not known what would release it.
- **Online-only cloud folders:** scans might make iCloud Drive, Dropbox or Google Drive fetch folder listings. This hasn't been reproduced.
- **Measured twice:** items that list their contents separately, such as the npm cache, are still measured twice in the background. A 50,000-file cache adds about 0.25 seconds.
