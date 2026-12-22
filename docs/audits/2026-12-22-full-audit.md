# Memory, CPU and reliability audit — 22 December 2026

Looked through the whole codebase for memory leaks, high memory use, wasted CPU, UI lag and other bugs. An optimized Debug build in demo mode went through every section over and over, while its memory, CPU use and main-thread stalls were logged. `leaks`, `sample`, `footprint` and `malloc_history` then showed where each cost came from. Problems found by reading the code were checked against the source, or in a small test program, before anything was changed.

## Results

Other work was running on the Mac, so treat these as approximate.

| Measured | Before | After |
| --- | --- | --- |
| Fan speed menu bar item, CPU use | 85% of a core | 0.7% |
| All nine menu bar items with the window hidden, CPU use | 89% of a core | 2.7% |
| System Monitor's CPU page while it's open, CPU use | 17.5% of a core | 2.5% |
| Memory after going through every section 5 times | 365 MB, still growing | 165 MB, steady (156–184 MB up to 9 times) |
| Comparing 2,000 photos of one shape in Duplicates | 93 s | 6.9 s |
| `leaks` after 9 times through | — | 0 |

The fan item was measured on a Mac with two displays, in demo mode. The two photo figures come from different sets of made-up photos.

## Memory

- **Rolling digits:** `.contentTransition(.numericText())` keeps graphics memory for every change and never gives it back: 110 MB after 40 changes in a test program, against none for `.identity`. Clean Up's totals change with every tick, so memory grew by about 50 MB each time through the app. All 19 uses are now `.steadyFigure()`, and `check-architecture.py` refuses new ones.
- **Files that aren't really PDFs:** opening one by its URL leaks a little inside macOS each time. Duplicates now opens it through a data provider first, which doesn't leak, and leaves it out.
- **Comparing photos:** each pair compared left about 436 bytes behind until the end, so thousands of photos took gigabytes. They're now released row by row. Project-build scans release each folder's leftovers too.

## CPU and lag

- **Fan item:** a text field inside a status bar button makes the menu bar draw itself again without end, hundreds of times a second. The speed is now part of the button's image, like the other items.
- **Bars with live readings:** each glided to its new value for 0.6 seconds of every second, laying itself out on every frame. Live bars now step to each value, as their numbers do.
- **Duplicates:** a photo's size, date and name are read first, and only photos that something could be a copy of are opened. Videos are treated the same way, by length.
- **Long lists:** Show All in Organize built every row at once, 2.3 seconds for 3,000 files. Those rows, and a set's copies in Duplicates, are now built as they scroll into view.
- **Folder walks:** Clean Up scans and sizing apps ran on Swift's shared threads, one per core, which also run the menu bar readings and the fan heat check. They now have threads of their own (`FolderWalkExecutor`).
- **Quick scan:** no longer measures the Trash and Mail attachments, which it doesn't show.
- **System Monitor:** its options menu is no longer rebuilt with every reading.

## Bugs that could remove or list the wrong thing

- **Likely copies, photos:** two receipts, forms or screenshots that differ in one line were listed as the "Same photo", because the check looked at 64 × 64 pixels. Matches are now checked again at up to 512 × 512, block by block. All white drawings on a clear background matched each other, and so did black video frames; pictures with nothing to compare no longer match anything.
- **Likely copies, dates:** a copy without a date could join two different shots into one set. Every two files in a set must now be able to match.
- **Likely copies, PDFs:** only three pages were read, so contracts that differed on another page matched, and so did one form filled in for two people. Every page's text, form fields and notes are now compared.
- **TypeScript:** Duplicates treated `.ts` files as videos.
- **Unavailable simulators:** one whose runtime was installed again after the scan could still be deleted. It's now kept.
- **Broken login items:** one whose app came back after the scan was still moved to the Trash. It's now kept.
- **Open browsers:** a Never Clean folder inside an open browser's caches unlocked the rest of that browser's line. Skipping "Web caches in apps" didn't leave out browsers' profile caches. A browser that opened again kept its tick and was ticked when it closed.
- **The clean's report:** a skipped browser shared an ID with what was cleaned, so one of the two was shown twice.
- **Quitting:** CachePop could quit halfway through a sort in Organize, or while Large Files, Duplicates or Photos were moving files, losing Undo and Put Back. It now finishes first.

## Other bugs

- **Network totals:** traffic while the display slept or another user was signed in was never counted, so a download left overnight was missing from Today and This month.
- **Rates:** a reading taken just after another gave wild CPU, drive and network rates for a moment. Within a quarter of a second, the last ones are now repeated.
- **Fan heat check:** on a chip CachePop doesn't know, there was no temperature to check, so held fans weren't handed back when it got hot. It now uses the hottest sensor.
- **Fan popup:** it didn't close with Esc, or with a click in another app.

## Not changed

- Opening a dialog holds the main thread for about 0.3 seconds. It happens with every dialog, whatever is in it, so it's most likely macOS's own opening animation. This wasn't confirmed.
- Known items left as they are: graphics memory kept while the window is hidden, and npm-style caches being measured twice.
- The window tests (`CachePopUITests`) weren't run, because they take over the mouse and keyboard. Handing fans back wasn't tried on real hot fans.
