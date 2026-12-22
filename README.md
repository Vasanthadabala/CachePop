<div align="center">

<img src="CachePop/Assets.xcassets/CachePop.imageset/CachePop.png" width="120" alt="CachePop logo" />

# CachePop

**Free up space on your Mac, safely.**

A native macOS app that finds the gigabytes developers and everyday apps leave behind (Xcode builds, simulators, package caches, old logs, leftovers of deleted apps) and lets you clean them with a clear view of what comes back and what doesn't.

![macOS](https://img.shields.io/badge/macOS-26.4%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)
![Tests](https://img.shields.io/badge/tests-Swift%20Testing-2F6BF0)

</div>

<p align="center">
  <img src="docs/screenshots/smart-scan.png" width="48%" alt="Smart Scan: a quick scan of app caches and logs, with what's safe to clean on four tiles" />
  <img src="docs/screenshots/large-files.png" width="48%" alt="Large Files: big files and exact duplicates, with the newest copy kept" />
</p>

<p align="center">
  <img src="docs/screenshots/system-monitor.png" width="48%" alt="System Monitor: CPU, GPU, memory, drive, battery and sensors, with live histories" />
  <img src="docs/screenshots/maintenance.png" width="48%" alt="Maintenance: six fixes, each with when to use it and Run" />
</p>

---

## Contents

- [Why CachePop](#why-cachepop)
- [What's inside](#whats-inside)
- [How it works](#how-it-works)
- [How a clean works](#how-a-clean-works)
- [Getting started](#getting-started)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Project structure](#project-structure)
- [Development](#development)

---

## Why CachePop

Most cleaners show one big number and a "Clean" button. CachePop shows you **what each thing is, how big it is, and whether it comes back**, and nothing is removed until you confirm.

- 🧹 **Built for developers.** Knows Xcode, simulators, Android emulators, npm, Gradle, CocoaPods, Docker, Homebrew and more.
- 🔍 **Honest about every item.** Each one is labelled *Comes back automatically*, *Downloaded again when needed*, *Moved to the Trash* or *Doesn't come back*.
- 🛡️ **Safe by design.** Paths are re-checked right before deletion, anything in use is skipped, and you can mark folders as *Never Clean*.
- 📏 **Real numbers.** Freed space is measured from the disk afterwards, not guessed from file sizes.

---

## What's inside

| Section | What it does |
|---|---|
| ✨ **Smart Scan** | The page CachePop opens on. One button runs a quick scan of app caches and logs, shows what's safe to clean, and opens the details of each line in place. |
| 🗑️ **Clean Up** | Scans for caches and junk, groups them by type, and cleans only what you tick. |
| 📄 **Large Files** | Finds big files in your personal folders and moves the ones you choose to the Trash. |
| 📑 **Duplicates** | Finds identical videos, photos, installers, PDFs and Word documents in your personal folders, keeps the newest of each, and moves the extra copies you choose to the Trash. |
| 🗂️ **Organize** | Sorts a folder's loose files into Images, Videos, Audio, Documents, Installers and Archives folders inside it, after showing where each one goes. Undo puts them all back. |
| 🖼️ **Photos** | Finds similar shots and blurry, too-dark or overexposed photos in your Photos library and folders. |
| 📈 **System Monitor** | CPU, GPU, Memory, Drive, Battery and Sensors, with live histories and busy processes. |
| 🥧 **Disk Usage** | Shows what's taking up space, folder by folder. |
| 🧩 **Applications** | Uninstalls apps together with the settings and caches they leave in your Library. |
| ⏻ **Login Items** | Lists everything that starts on its own and lets you switch it off. |
| 🛠️ **Maintenance** | Six specific fixes (DNS, Open With, Quick Look, fonts, Spotlight, cached memory) in one short list: a name, when to use it, and **Run**. |
| ⚙️ **Settings** | Appearance, startup, alerts, the menu bar, what starts ticked, and your Never Clean list. |

### What Clean Up finds

| Group | Examples |
|---|---|
| **Xcode** | Derived data, extra app builds and UI-test runners, iOS device support, device install files, old device crash logs, Xcode caches, archives older than 3 months |
| **Simulators & emulators** | Parallel-testing clones, SwiftUI preview simulators, broken simulators, unused runtimes, every simulator and Android emulator (erase or delete), unused Android system images |
| **Developer caches** | npm, Yarn, Bun, Gradle, SwiftPM, clang, CocoaPods, Carthage, pip, Poetry, Go, Cargo, Maven, Flutter, Android SDK, Playwright, Cypress, Deno, Codex, Docker, Colima, Lima, Homebrew, `~/.cache`, and local AI models from Ollama, LM Studio and llama.cpp. Only the clang, SwiftPM and pip caches start ticked, whatever their size |
| **Project builds** | Build output inside your project folders, one row per project: Xcode derived data kept beside a project (`-derivedDataPath`), SwiftPM's `.build`, `node_modules`, Next.js and Turborepo output, Gradle builds, CocoaPods and Cargo's `target`. Never ticked for you, and only ever moved to the Trash |
| **AI tool history** | Codex and Claude Code conversations nobody has continued for over a month, and images Codex generated in them. Never ticked for you, and only ever moved to the Trash |
| **iPhone & iPad** | Device backups Finder made, and iOS update files |
| **Deleted apps & projects** | Data left by apps you've removed, broken login items, and Claude Code, Codex and editor data for project folders that no longer exist |
| **App caches, logs & Trash** | App caches (an open app's caches stay locked until you quit it, and show the app's own icon), browser caches (Safari, Chrome, Brave, Firefox and others, one line per browser, listed apart from apps'), Android Studio and JetBrains indexes, installed sandboxed-app caches, macOS caches that are safe to clear, web caches inside apps (Claude, VS Code, Slack…), Mail attachments, old logs and crash reports, Time Machine local snapshots, the Trash |
| **Downloads** | Every download on its own line, installers included, with its size and date, largest first. Downloads a browser gave up on more than a day ago are listed too, marked **Unfinished**. Never ticked for you, and only ever moved to the Trash |

Clean Up doesn't clean the history, cookies, bookmarks or saved passwords of browsers on your Mac, only their caches. Data left by a browser you've deleted can still appear under **Deleted apps & projects**, and only goes to the Trash.

Extra app builds are copies registered with macOS under Xcode build-product folders or a project's `build` folder, including custom locations on other disks. These can cause repeated app results in search. Each starts unticked, shows its path, and offers **Show in Finder** from its context menu. Selected copies move to Trash with Put Back support; installed applications, running copies and release archives are kept. Space is freed when the Trash is emptied.

App cache discovery covers standard Library/Caches folders, known Android Studio and JetBrains index/cache folders, readable cache directories of installed third-party sandboxed apps, and third-party apps' folders in the account's cache folder under `/var/folders`. Of Apple's own caches, only a short list is cleaned: photo analysis, Maps, Memoji, Help, Siri suggestions, Python and Tips. Caches for accounts, Wallet, iCloud, fonts and icons are left alone. Web caches also include persistent GPU caches and positively identified Chromium browser profiles, including profiles below shared vendor folders. Local History, plugins, settings, chats, credentials, IndexedDB and Service Worker offline storage are kept. Each folder's actual app is checked again before cleaning, so one open app does not hide another app's eligible caches. Unknown cache layouts are left alone. IDE re-indexing can take a while afterwards.

Some items have rules of their own:

- **Downloads:** files, folders and installers are listed one per line in the Downloads dialog. Hidden files and symbolic links are left out. So is an unfinished browser download (`.crdownload`, `.download`, `.part`) until nothing has been added to it for a day; after that it's listed with an **Unfinished** label. Past the 200 largest, the rest share a **Smaller downloads** row.
- **Project builds:** CachePop never searches a disk for these. It looks inside the folders your own tools say are projects (Xcode, Claude Code, Codex and VS Code-based editors record them, on any disk) and a few folders in home that conventionally hold code, such as `~/Developer` and `~/Projects`. Projects in Desktop, Documents or Downloads are only looked at with Full Disk Access, so the scan doesn't ask for access to those folders. For a project on an external disk, macOS may ask once whether CachePop may read removable volumes.
- **AI tool history:** these are your conversations, not caches, so only ones untouched for a month are listed, by month for Codex and by project for Claude Code. A conversation you continue after the scan is kept. Claude Code's memory for each project is never listed or moved, and neither is Codex's thread database, which is one file Codex manages itself. Conversations of a project you've deleted stay under **Deleted apps & projects**.
- **What counts as build output:** a folder is offered for what it is, never for its name: `node_modules` needs a `package.json` beside it, and derived data has to be derived data all the way through. If a build folder also holds something else, such as a disk image you exported, only the parts Xcode made are offered and the rest stays. Everything waits while a build, dev server or anything else is running from the project, and each folder is checked again right before it moves to the Trash. An app build inside a project's build folder can be listed twice, as an extra app build under **Xcode** and inside its project's row; whichever is cleaned first moves it, and the other is reported as no longer there.
- **Open apps:** an open app with at least 10 MB of caches gets a locked row. The row unlocks when the app quits, but isn't ticked for you. Smaller caches are only mentioned in a note. **Always Skip** on one of these rows also protects the app's caches after it quits.
- **Browsers:** every browser's caches are listed under **Browser caches**, one line per browser, open or not: its folders in the Caches folder, its profiles' caches in Application Support, and Safari's cache. An open browser's line is locked, isn't counted, and is skipped if the browser opens again before the clean, while the other browsers can still be cleaned. It unlocks when the browser quits, but isn't ticked for you. Only when every browser is open is the whole row locked. Without Full Disk Access, Safari's cache keeps a row of its own that asks for it.
- **clang and SwiftPM:** these caches are locked while a build is using them. Scan again when the build finishes.
- **Unavailable simulators:** these start ticked only when their runtime is really gone. If the runtime could come back, or the list of runtimes can't be read, they start unticked. One whose runtime is installed again after the scan is kept, and so is a broken login item whose app came back. Runtimes are offered as unused only when the simulators could be listed.
- **Deleted apps:** a lone preference file or group container isn't treated as a leftover. A group container that an installed app is signed to use belongs to that app.
- **Old logs and Mail attachments:** anything that changed after the scan is kept.
- **Time Machine snapshots:** macOS doesn't report their size, so none is shown or added to the totals.

The cache rules follow [Apple's cache-directory guidance](https://developer.apple.com/documentation/foundation/url/cachesdirectory), [JetBrains' system-directory layout](https://www.jetbrains.com/help/idea/directories-used-by-the-ide-to-store-settings-caches-plugins-and-logs.html), and [Electron's separation of caches from persistent app storage](https://www.electronjs.org/docs/latest/api/app/).

### Large Files, Duplicates and Photos

- **Two sections:** Large Files lists files over its size (100 MB unless you change it in Settings) and Duplicates lists identical copies of videos, photos, installers (`.dmg`, `.pkg`, `.mpkg`, `.xip`, `.iso`), PDFs and Word documents (`.doc`, `.docx`) from 10 KB, and nothing else. Each scans only for its own kind, in the same folders: the home folders, or those chosen in Settings.
- **Likely copies:** after the exact check, Duplicates looks deeper for copies that aren't the same bytes: the same photo saved as JPEG and PNG, resized a little or with its tags changed; the same video with different metadata (same length, shape and picture halfway through); a PDF with the same pages and text, or a Word document (`.doc` or `.docx`) with the same text, re-saved with a new author, title or date. They're listed under **Likely copies**, labelled by how they matched, and never ticked for you. Shots taken one after the other aren't copies, however alike: their camera numbers (IMG_5243, IMG_5244) or capture times differ, or at most 1 in 100 pixels may differ when the photos are compared at 64 × 64. Photos that pass are compared again up close, so two receipts or screenshots that differ in one line aren't copies either, and blank or one-color pictures never match. A PDF matches only when every page's text, form fields and notes do. PDFs without text are only matched byte for byte, and online-only cloud files aren't opened, so nothing is downloaded.
- **Duplicates:** files count as duplicates only when their contents match exactly. Empty files and files with a resource fork are never matched. The newest copy is kept. If the dates match, the copy without a Finder-style name such as "Report copy" or "Report (1)" is kept.
- **Space freed:** a file with two names (hard links) counts as one large file. When copies may share storage on disk, sizes are shown as "up to".
- **At least one copy stays:** before moving a duplicate to the Trash, CachePop checks that a copy you're keeping hasn't changed. If you tick every copy, the confirmation says so first.
- **Left alone:** folders on your Never Clean list, the media folders of the Music and TV apps (unless you choose one yourself), source-code projects (folders with a marker such as `.git` or `package.json`), and dependency folders such as `node_modules`. The Never Clean list is checked again before files move, for photos in folders too.
- **Photos in folders:** a RAW file and the JPEG or HEIC saved with it count as one shot. Files stored only in iCloud aren't opened, so checking a folder doesn't download them.
- **Put Back:** files and folder photos you restore return to the lists, with their duplicate sets and similar groups.

### Organize

- **Six folders:** Images, Videos, Audio, Documents (PDFs, Word documents, spreadsheets, slides and text files), Installers (`.dmg`, `.pkg`, `.mpkg`, `.xip`, `.iso`) and Archives. Each is made inside the chosen folder only when a file needs it, and an existing folder of that name is used as it is.
- **Loose files only:** files directly in the chosen folder move. Subfolders, apps, hidden files, links and files of other kinds stay where they are. A Pages, Numbers or Keynote document or an installer saved as a package moves like one file.
- **Preview first:** the page lists where each file would go before anything moves. Files are only moved, never copied or deleted, and a name already taken gets a number, as the Finder does: "Report 2.pdf".
- **Undo:** puts every file back where it was and removes the folders the sort made once they're empty. It stays available after leaving the section, until the next sort. A file moved since, or whose old place is taken, stays where it is.
- **Folders it won't sort:** the home folder itself, anything outside it or on another drive, Library and hidden folders, folders inside an app or a library, the Music and TV media folders, and code projects. Moving files there could break an app, a library or a project.

### Smart Scan and Maintenance

- **Smart Scan:** a quick scan and nothing deep. It looks only at what apps and macOS make or download again by themselves, and shows it as four tiles: **App caches**, **Web caches** (Browser caches, with Safari and every other browser, web caches inside apps such as Slack, and Google's update downloads), **macOS caches** and **Old logs**. Everything the scan would clean is on one of the four, and a tile opens to list each part with its own tick. An open browser's caches are a locked line inside Browser caches; another open app's go under Web caches when it's built on web technology, and under App caches otherwise. Mail attachments, the Trash and Time Machine snapshots aren't part of it, and no tool such as `simctl` or `brew` is run. Xcode data, project builds, AI tool history, downloads, large files and unused apps stay in their own sections.
- **What it counts:** "safe to clean" is exactly what's ticked: it starts as everything the quick scan found that comes back by itself, apart from large re-downloads. **Clean** opens the same confirmation as Clean Up.
- **Details in place:** each thing the quick scan looks at has a tile. After a scan, a tile shows its size and whether it's ticked, and opens what it found on the same page, with a tick for each app or file. So do the summary of a clean, with **Put Back**, and the history. Nothing on this page jumps to another section. The ring shows how far the scan has got as a percentage. Leaving Smart Scan clears its results, as leaving Clean Up does, so Clean Up never opens on them and its sidebar row and the menu bar don't change when you run a Smart Scan.
- **Maintenance:** each line is one fix, with a single sentence saying when it's worth running. What it does and what you'll notice afterwards are in its tooltip. A lock marks the three that ask for an administrator's password (Flush DNS cache, Reindex Spotlight, Release cached memory); the others run as you. Rebuild font cache and Reindex Spotlight ask first, because one needs you to log out and the other leaves search incomplete for a while. Each fix runs one fixed macOS tool and nothing else, one at a time. None of them deletes your files, and none needs running on a schedule.

### Applications, Login Items and Disk Usage

- **Last opened:** the date comes from Spotlight, as in Finder. Apps with no record show "Not opened yet". An app counts as unused after 60 days without being opened, or 60 days after it was added if it was never opened. Large apps are 1 GB or more.
- **Data outside the Library:** some apps keep their data in a folder at the top of your home folder, and those are listed too, labelled **Home Folder**: Codex's `~/.codex` (conversations, thread history, settings), Claude Code's `~/.claude`, VS Code's `~/.vscode` and Antigravity's `~/.gemini/antigravity`.
- **Shared files:** files used by another installed app, another copy of the same app, or a command-line tool or editor extension start unticked. For example, all Firefox editions share one profile folder, and `~/.codex` is also the Codex command's and Codex extension's.
- **Uninstalling:** **Uninstall** becomes available once the app's Library files have been found. Only the files listed in the confirmation are removed, even if your selection changes while it's open.
- **Before an uninstall:** if your account can't move an app, or what's listed is only a link to the app, CachePop doesn't quit it or touch its files. If something inside the app is still running, or CachePop can't check, nothing is moved.
- **Never Clean:** Library files on your Never Clean list, or holding a folder on it, are listed but never ticked or moved.
- **Put Back:** after an uninstall, **Put Back** returns the app and its files from the Trash and lists the app again.
- **Launch daemons:** switching one asks for an administrator's password. CachePop stays usable while it waits, and hot fans are still handed back to macOS. It asks for one password at a time, and stops asking if you quit.
- **Login Items:** an item that's switched on but not loaded by macOS shows as off and points you to System Settings › General › Login Items. Turned-off apps on a disk that isn't connected are remembered.
- **Disk Usage:** Applications, Home folder, macOS & other and Free always add up to the size of the disk, even when files share storage.

### In the menu bar

- **CachePop menu:** free space, live readings, and a quick scan.
- **Live readings (optional):** CPU, GPU, memory, Drive storage used, battery charge, chip temperature, fan speed, Sensors and Network traffic, each as its own menu bar item. Battery uses a compact rounded case with bold charge digits and a charging bolt inside, inspired by the macOS battery icon. Turn each item on in **Settings › Menu Bar**. Sensors and Network start off, as do GPU and Battery.
- **Reading controls:** Settings lists Fan speed, Temperature, CPU, GPU, Memory, Drive, Battery, Sensors and Network in that order. The fan switch stays off, disabled and dimmed when no fans are available. Hold ⌘ and drag an item to arrange it in the macOS menu bar; a reminder appears below the Menu Bar settings.
- **Appearance:** menu bar readings are white; the network upload arrow is red and the download arrow is blue. CPU, GPU, Memory, Drive, Temperature, Sensors and Network reserve fixed 56-point capsules. Battery reserves a fixed 38.9-point capsule; Fan reserves 70 points, and CachePop's icon reserves 35 points. Temperature retains its 13-point text in the compact capsule; larger readings scale only when needed without shifting neighboring items. Battery uses grays matched to the macOS reference, slightly smaller charge digits and a black lightning bolt inside the icon; the bolt appears whenever the power adapter is connected, including while charging is paused; Network uses smaller medium-weight rate values with aligned units, stacking the red upload arrow above the blue download arrow in its compact capsule. Popup titles have no colored dots; charts and data legends retain their identifying colors.
- **Live refresh:** CPU, memory and temperatures update once a second wherever they're shown, including in menu-bar-only mode; readings nothing shows are taken every 5 seconds. Enabled CPU and memory menu items refresh their top processes every 5 seconds in the background, so the rows are ready before opening a popup, and every second while a process list is showing. The Battery item's energy list refreshes every minute in the background and every 5 seconds while it's showing. Process queries run separately so they don't delay the live readings; only the small set of top rows is retained while popups are closed.
- **Keep readings running:** when a menu bar item is enabled, ⌘Q switches CachePop to menu-bar-only mode, removing it from the Dock and app switcher. Reopen the main window from the menu bar or Finder. Choose **Quit CachePop** in a menu bar popup or the Dock's Quit command to stop everything. If CachePop is cleaning, uninstalling, sorting or moving files, it finishes that first.
- **Temperature popup:** CPU → GPU → Memory → Drive → Battery, with neutral icons and right-aligned readings. CPU shows a dash until a reading is available; other components appear when supported. Power, voltage and current readings are available in the Sensors popup and System Monitor's Sensors page.
- **CPU temperature:** uses CPU-specific SMC sensors for the detected chip, with CPU-specific HID sensors as a fallback. Generic power-management die sensors stay separate. Offline/invalid readings are excluded, and fan safety uses the hottest valid CPU sensor. Sensor identities are cross-checked against [Stats' CPU reader](https://github.com/exelban/stats/blob/master/Modules/CPU/readers.swift).
- **Fan panel:** a spinning fan indicator, individual RPM readings, Automatic, Custom and Auto Boost controls. Reduce Motion keeps the indicator still.
- **Individual usage panels:** CPU shows load, frequency, core activity and busy processes; Memory shows pressure, usage breakdown, swap and top processes; Drive shows capacity, health and filled read/write activity on opposite sides of a shared baseline; GPU shows utilisation, temperature and busy clients; Battery shows charge, health, electrical readings and energy impact. GPU and Battery open their corresponding System Monitor pages.
- **Sensors popup:** grouped live temperatures, fan RPM, power, voltage and current readings where supported. Its taller scrolling list expands to fit the screen, keeping the action buttons accessible. Other temperature sensors can be expanded separately. This item is independent of Temperature.
- **Network popup:** balanced upload/download rate cards, a filled two-minute traffic graph with upload above the baseline and download below, saved Today and This month upload/download totals, the tracking start date, primary interface and local IP. Usage counts observed deltas from 64-bit physical Wi-Fi/Ethernet counters without double-counting VPN tunnels. Traffic while the display sleeps or another user is signed in still counts. Interface resets, new interfaces and other unobserved gaps establish fresh baselines; lifetime counters are never attributed to today. Daily totals use local calendar dates, with month totals resetting at the calendar-month boundary. Short observations across midnight are split proportionally. Tracking starts with the first reading, runs while Network or another network-reading view is enabled, and does not reconstruct earlier usage. Totals survive relaunch; IP addresses and interface identities are not saved. Pending totals are saved at most every 5 minutes and flushed when sampling stops or the app exits. Readings continue with the main window closed. No public-IP lookup or connectivity probe runs. Layouts take [Stats' network popup](https://github.com/exelban/stats/blob/master/Modules/Net/popup.swift) and [sensor grouping](https://github.com/exelban/stats/blob/master/Modules/Sensors/popup.swift) as references.
- **Keyboard access:** while CachePop is active, Control–Command–C/G/M/D/B/S/N opens an enabled CPU/GPU/Memory/Drive/Battery/Sensors/Network panel. Control–Command–T opens Temperature and Control–Command–P opens CachePop. These are ordinary app shortcuts and need no global keyboard permissions.
- **Open at login:** CachePop starts hidden, with no window. Open it from the Dock, or from the menu bar if you show CachePop there. Turning this on doesn't change your menu bar settings.
- **Low-space alerts:** one notification when free space drops below the level you pick, at most once a day.

---

### System Monitor tools

- **Page order:** CPU → GPU → Memory → Drive → Battery → Sensors.
- **CPU:** usage breakdown and history, per-core efficiency/performance bars, 1/5/15-minute load averages, reported cluster frequencies and top processes with PIDs. CPU and memory process lists reserve a separate final Quit column so their values stay aligned. Frequencies use active-state residency and require supported Apple Silicon IOReport channels.
- **GPU:** usage, renderer and tiler histories, memory, temperature, available power and busy GPU clients. Display activity counts compositor swaps across displays; it is not an individual game's frame rate. GPU power counts the whole GPU once, without adding its parts again. Neural Engine power appears only when available; utilisation is not guessed from power.
- **Memory:** used/total, app/wired/compressed/free breakdown, pressure and swap histories, with top processes and PIDs.
- **Drive:** volume selection, per-device read/write rates and filled mirrored histories (red writes above the baseline, blue reads below), capacity, filesystem, BSD name, writable/encrypted flags and busy I/O processes. Where macOS reports it, free space matches Finder's, including purgeable space. The startup disk's flags, BSD name and encryption come from its data volume, not the sealed system volume. Supported NVMe drives expose read-only SMART temperature, remaining life, lifetime transfers, spare, power cycles/hours and error counters. USB bridges and other unsupported devices show unavailable health data. SMART reads are cached for one minute.
- **Battery:** a rolling 24-hour charge history, plus time remaining, health, cycles, temperature, raw capacities, voltage, current, calculated battery power, charging-paused state and connected adapter limits. Charge readings are saved at minute resolution and survive relaunch. CachePop also recovers available charge observations from macOS's power-event log in the background; these sparse observations are separate from System Settings' battery database. Unrecorded periods remain blank. Other live history charts retain their two-minute view and start again after a pause, so old readings never look recent. Busy apps show macOS's relative energy impact, not watts.
- **Sensors & Status:** individual temperature readings grouped by CPU/chip, GPU, memory, Drive, battery and other sensors, with session peaks and Reset Peaks. Availability depends on the Mac.
- **Status checks:** macOS thermal pressure, memory pressure and swap, available Drive space, fan readings, network activity and battery capacity health. These checks do not run hardware self-tests. Read-only SMART details live on the Drive page when supported.
- **Auto Boost:** saved temperature rules boost all fans when thresholds are reached. The strongest matching rule wins; a 3°C release margin prevents rapid switching. Speeds stay within reported fan limits. Under macOS's thermal pressure, or on a hot reading while the fans aren't already at full speed, control returns to macOS; Auto Boost stays on and resumes as the Mac cools.
- **Record / Export CSV:** optionally capture the last 30 minutes (1,800 readings) of numeric readings across CPU, memory, Drive I/O, network, temperatures, fans and battery. Process names and file paths are excluded; recording stays in memory until exported.

### Interface

- **Section colors:** each section has its own color: a gradient on its sidebar icon and the icon in the page bar, one flat shade on its main button, checkboxes and progress rings, and a faint wash of the same color across the top of its page. Blue is the main color: Smart Scan, the disk bar in the sidebar and the menu bar panels use it.
- **Icons on a page:** the icon of each category, card or fix is drawn like a sidebar icon, white on a colored tile, and each one in a list has its own color. This covers Smart Scan's tiles and their details, Clean Up's categories, the cards on each section's start page, Maintenance's fixes, Organize's file kinds, Photos' issues and Login Items' two lists. Cards repeated once per thing found (a set of duplicates, a group of similar shots) keep a neutral icon. Figures, ticks and buttons stay in the section's color. A Smart Scan tile with nothing found goes gray.
- **Bars:** a bar with parts uses shades of its page's color: a strong one, a light one, and a very light one for what's left. Large Files and Duplicates show what's ticked and what isn't this way; Login Items shows agents, apps and what's off. Clean Up's bar and scanning ring are the exception: each part takes its category's icon color.
- **Stop:** the button that stops a scan or a clean is a neutral capsule with a stop mark, so it stands out on an otherwise empty page in light and dark. Chrome stays neutral: the sidebar and the pages share one background (macOS's sidebar material in light mode, a dark grey in dark mode), selected sidebar rows use a background highlight, and cards have no edge: white in light mode, black in dark mode. Sheets, raised plates and selected tabs follow the cards: white in light mode, black in dark mode. Reduce Transparency removes the wash and draws the material and floating bars solid.
- **One primary action:** each page has one button in its section's color, with white text, drawn the same whether the window is in front or not (macOS's own prominent button turns grey when it isn't). Disabled, it's the neutral grey, dimmed. Every other button and menu (**Scan Again**, **Open Settings**, **Start Over**, filters) is neutral: grey with the text color, white in dark mode, drawn the same whether the window is active or not. System Monitor's header buttons are filled in its slate with white text. Tab switches show the chosen tab on a white plate in light mode and a black one in dark mode. Floating selection bars use Liquid Glass; content never does.
- **Top of a page:** every page starts the same distance below its bar with one card of the same shape: a small caption, one large figure or title, a line about it, and its button at the right as a capsule. It doesn't move when a start page gives way to its results. Cards on a start page say what they cover in one line, with the rest in a tooltip; an odd last card takes the whole row.
- **Switches and search:** a switch that's on is filled in its section's color (blue in Settings) whether the window is in front or not. Search fields are the app's grey, with a ring in the page's color while you type.
- **Sidebar:** Smart Scan, then **Free up space** (Clean Up, Large Files, Duplicates, Organize, Photos, Disk Usage), **Apps & startup** (Applications, Login Items) and **System** (Maintenance, System Monitor). Shortcut numbers didn't move when the sidebar was rearranged. **Settings**, at the bottom, is highlighted like any other row while it's open.
- **Clean Up list:** the summary card at the top shows the total found, a bar showing how much of it is ticked, and **Scan Again**. Below it, each category has one row with a checkbox, icon, name, item count, size and arrow. The checkbox selects everything in the category that isn't locked, including items that don't come back, which the confirmation lists separately; a dash means only some of it is selected. Click anywhere else on the row to open its dialog. The count includes every item, while the size covers only what can be cleaned now. If everything is locked, the row shows "In use" or "No access" instead of a size. Categories with nothing in them aren't listed, and any notes about them appear below the list.
- **Category dialogs:** each item shows its checkbox, icon, name, size, what happens after cleaning, and any reason it's locked. Simulators also have a menu to erase or delete them, and Android emulators one to wipe their data or delete them. Items in **iPhone & iPad**, **Deleted apps & projects** and **App caches, logs & Trash** that have separate entries show how many. Click the item or its arrow to list them below it, then choose them one by one. Xcode, simulator and developer cache items are selected whole. Test clones, SwiftUI previews and unavailable simulators each have their own row. The checkbox at the top selects the whole category. Dialogs with more than eight items and entries also have a search field, which finds entries even when their item is closed. Right-click an item for **Always Skip**; downloads and extra app builds also have **Show in Finder** there. Changes apply right away, and nothing is cleaned until you confirm. Pressing ⇧⌘⌫ in a dialog closes it and opens the confirmation.
- **Downloads dialog:** has Name, Date modified and Size columns. Each row has a Finder icon and a Show in Finder button, and long names are shortened in the middle. One "Moved to the Trash" label at the top covers every download.
- **Clean Up details:** locked rows update when apps open or quit, or when you return to CachePop. Safari's background services don't count as Safari being open, but its helper processes do. The bar at the bottom shows how much is selected. The confirmation lists each selected item's name and size, but not the files inside it or any commands, and gets shorter when there's less to list. Model files stay together, and cleanup done by Homebrew or Docker runs as a single step. Sizes of individual Time Machine snapshots are shown as unavailable rather than guessed.
- **Clean Up colors:** each category keeps the same icon and color on the start page, while scanning and in the review. The scanning ring fills one arc per category in that color. The bar at the top of the review shows each category's share in its color, solid where ticked and faint where not, with the rows below as its legend. Ticks, sizes and the Clean button are Clean Up's green. Disk Usage's capacity summary keeps its four colors.
- **Monitor colors:** efficiency cores use turquoise and performance cores use violet-blue. GPU charts use violet-blue; memory and fans use turquoise; temperature and power charts use orange. Status colors identify normal readings, warnings and low battery charge inside popups.
- **Disk Usage:** the capacity summary distinguishes Applications, Home folder, macOS & other, and Free. Size bars beneath individual folders stay blue. A folder's path is shown only when its name doesn't already say where it is, such as two folders both called Applications.
- **Progress and labels:** Smart Scan, Photos, Applications and Login Items share circular loading indicators. Smart Scan, Applications and Login Items show a percentage in the middle: Smart Scan as its quick scan measures each folder, Applications of the app candidates measured (including ones it cannot read), and Login Items through its steps. The photo source label remains fully visible beside or below **Check Photos**.
- **Window layout:** the sidebar stays visible when resizing or reopening. Double-click the strip across the top of the window to fill the screen, and again to shrink it back to the default size (1100 × 760) where it was. If the Mac is set to minimize or do nothing on a title-bar double-click, CachePop does that instead. Intro cards fill the available detail width. Applications use the section's color for the app and gray for Library files, with a neutral Library folder icon. Login Items has compact section headings and one-line rows, with Login Items Settings at the top-right of its summary card. Why macOS isn't loading an item is in the row's tooltip, and Show in Finder is in its right-click menu. The redundant Applications footer is removed. Large Files rows omit location/date subtext, with the full path available on hover and through Show in Finder. Duplicate headers show a copies-count chip beside the reclaimable size, without secondary subtitle lines.

## How it works

```mermaid
flowchart LR
    You["🙂 You"] --> Window["🪟 Main window<br/>ten sections"]
    You --> Bar["📊 Menu bar items"]
    Window --> Model["🧭 AppModel<br/>navigation and shared state"]
    Bar --> Model
    Model --> VMs["🧩 Feature view models"]
    VMs --> Engines["⚙️ Scanners and engines"]
    VMs --> Sampler["📈 System sampler"]
    Engines --> Mac["💻 macOS<br/>files, Trash, Photos, launchd"]
    Sampler --> Mac
    VMs -->|XPC| Helper["🌀 Fan helper<br/>runs as root"]
    Helper --> SMC["Fans"]
```

Every section is a SwiftUI page with its own view model. `AppModel` creates them all once, at launch, and clears each section's state when you leave it. The menu bar items read the same view models, so the window and the menu bar never disagree. The code is split into three layers inside each feature, plus shared code:

| Layer | Holds | Example |
|---|---|---|
| **Domain** | Plain values, rules and protocols. Foundation only, no UI. | `CleanupItem`, `RecommendationPolicy`, `CleanupServicing` |
| **Data** | The real work: scanning, measuring, moving to the Trash, hardware readers, storage. | `CleanupEngine`, `PathSafety`, `SystemSampler` |
| **Presentation** | SwiftUI views and their observable view models (MVVM). | `CleanUpView`, `CleanUpViewModel` |
| **Core / Shared** | What several features use: files, commands, disk, permissions; the theme and components. | `FileActionService`, `NeutralButtonStyle` |
| **App** | Composition, navigation and the window and app lifecycle. | `AppModel`, `FeatureComposition` |

`python3 scripts/check-architecture.py --typecheck` checks these boundaries, and [Architecture](docs/architecture.md) has the rules.

### Smart Scan and Clean Up

```mermaid
flowchart LR
    SS["✨ Smart Scan"] -->|quick scan| VM["🗂️ Clean Up's view model<br/>one result, one selection"]
    CU["🗑️ Clean Up"] -->|full scan| VM
    VM --> Engine["⚙️ CleanupEngine"]
    Engine -->|quick| General["General scanner<br/>only what comes back"]
    Engine -->|full| All["Every scanner<br/>at the same time"]
    VM --> Confirm["✅ One confirmation"]
    Confirm --> Check["🛡️ Checked again<br/>paths, apps in use, Never Clean"]
    Check --> Result["📋 Result, Put Back<br/>and History"]
```

Smart Scan keeps no results of its own. It runs Clean Up's scanner in its quick mode and works every tile and figure out from Clean Up's view model, so the two can't disagree, and both clean through the same confirmation and the same checks. A quick scan belongs to Smart Scan: Clean Up's sidebar row ignores it, and leaving Smart Scan clears it.

### Work that needs more than your account

```mermaid
flowchart LR
    App["🖥️ CachePop<br/>runs as you"] -->|XPC| Helper["🌀 CachePopFanHelper<br/>launch daemon, root"]
    Helper --> SMC["Fan speeds"]
    App -->|starts| Copy["🔁 Second copy of CachePop<br/>one fixed request"]
    Copy -->|password prompt| Admin["🔐 launchctl or a<br/>maintenance tool"]
```

- **Fans.** The only code that runs as root is `CachePopFanHelper`, a launch daemon registered with ServiceManagement. The app and the helper check each other's code signature over XPC. The helper only accepts a fan number and a speed within that fan's limits, and hands the fans back to macOS when CachePop quits, crashes or loses the connection.
- **Password prompts.** Switching a launch daemon and three maintenance fixes need an administrator. CachePop starts a second copy of itself for that one job. That copy asks macOS for the password, accepts only a launch daemon's label or a fix's name (never a command), and exits with CachePop. Only one password prompt is open at a time.

### Live readings

```mermaid
flowchart LR
    Who["👀 Who's looking<br/>window, popups, menu items,<br/>fan heat check, recording"] --> Sampler["📈 SystemSampler<br/>one loop"]
    Sources["IOReport · SMC and HID sensors<br/>ps · top · pmset<br/>DiskArbitration · SMART · battery"] --> Sampler
    Sampler --> Snap["Snapshot"]
    Snap --> Views["System Monitor pages<br/>and menu bar items"]
    Snap --> Heat["Fan heat check"]
```

One loop reads the Mac for everything that shows a reading. It reads only what's on screen: readings nobody can see are taken every 5 seconds, and while the displays sleep only the fan heat check and a recording keep it going. Menu bar images are redrawn only when their reading changes.

<details>
<summary><b>Tech stack</b></summary>

| Area | Technology |
|---|---|
| UI | SwiftUI, with AppKit for status items, popups and windows. Swift 5 language mode, `MainActor` by default |
| Scanning and cleaning | Foundation file APIs, `CryptoKit` for duplicate checks, `PathSafety` before every removal |
| Photos | PhotoKit, Vision and ImageIO |
| History | SwiftData |
| Settings | UserDefaults |
| Hardware | IOKit (SMC, HID sensors, IOReport, battery), DiskArbitration, SystemConfiguration |
| Privileged work | ServiceManagement launch daemon over XPC; `osascript` for password prompts |
| Login items | `launchctl` and System Events |
| Alerts | UserNotifications |
| Tests | Swift Testing for unit tests, XCTest for UI tests |

</details>

## How a clean works

```mermaid
flowchart LR
    A[Scan] --> B[Review<br/>tick what to clean]
    B --> C[Confirm<br/>grouped by what comes back]
    C --> D[Safety check<br/>every path, right before]
    D --> E[Clean<br/>skip anything in use]
    E --> F[Measure<br/>real space freed]
    F --> G[History]
```

1. **Scan.** All scanners run at the same time and each group appears as soon as it's ready.
2. **Review.** Each category has one row; open it to choose what's inside. Downloads always start unticked. So do developer caches, except clang, SwiftPM and pip. Other safe items may start ticked; anything permanent, like erasing a simulator or emptying the Trash, starts unticked.
3. **Confirm.** A sheet lists exactly what will happen, grouped by whether it comes back.
4. **Clean.** Every path is checked again by `PathSafety`, and booted simulators, running builds and open apps are skipped. Old logs and Mail attachments that changed since the scan are kept. If you open another section during a clean, its result and **Put Back** are waiting when you return.
5. **Measure.** CachePop reads the free space on the disk before and after, and saves the result in **History** (⌘Y). If nothing was deleted, freed space is zero; moves to the Trash are counted separately. Failed items aren't counted, and a clean that removed nothing isn't saved. **Done** appears at the top-right of the completion summary.

### Safety rules

- CachePop only looks through this Mac's internal drive. Projects and app builds on an external disk, a network share or a disk image are left alone, even when Xcode, Claude Code, Codex or an editor has recorded them, and a Large Files folder on another drive is skipped with a note saying so.
- Build output in project folders is the one thing Clean Up touches outside those locations, and it only ever goes to the Trash. Each folder has to be recognisable as build output when it's scanned and again when it's moved.
- The files Clean Up deletes itself are only ever in known locations: cache, log and tool locations in your home folder, the Trash, and your account's cache folder under `/var/folders`. In that last one, only clang's module cache and third-party apps' own folders qualify, never Apple's. Tools such as `simctl`, Homebrew and Docker do their own cleanup.
- Protected places (Documents, Mail messages, Photos, keychains…) are never touched by Clean Up, and symlinks or `..` can't sneak a path out of an allowed folder. Inside Apple's app containers, only specific items are allowed, such as Safari's cache, opened Mail attachments, Xcode's device install files and the macOS caches listed above.
- Old conversations and generated images from Codex and Claude Code are the only personal history Clean Up lists. They're never ticked, never deleted outright, and kept if they changed after the scan.
- Clean Up has no scanner for browser history, cookies, bookmarks or saved passwords, and `PathSafety` has no exception for them. Only data left by a browser you've deleted can be moved to the Trash.
- Emptying the Trash deletes everything in it, including any photo library or project you put there.
- Folders on your **Never Clean** list are skipped both when scanning and again during the clean. If a tool such as Homebrew, Docker or `simctl` would change one of them, that whole item is left out.
- Leftovers, downloads, backups and large files go to the **Trash**, so you can put them back.

---

## Getting started

### Requirements

- macOS 26.4 or later
- Xcode 26.4 or later to build

### Build and run

```bash
git clone https://github.com/Vasanthadabala/CachePop.git
cd CachePop
open CachePop.xcodeproj
```

Then pick the **CachePop** scheme and press **⌘R**.

### Permissions

| Permission | Why | Where to turn it on |
|---|---|---|
| **Full Disk Access** (optional) | Lets CachePop see inside the Trash, Safari's cache, Mail attachments, device backups and other caches macOS keeps private | System Settings › Privacy & Security › Full Disk Access |
| **App Management** (optional) | Lets Applications move other apps to the Trash. Without it, macOS may refuse and CachePop says so | System Settings › Privacy & Security › App Management |
| **Photos** (optional) | Lets the Photos section check your Photos library. Removed photos go to Recently Deleted in Photos for 30 days | Asked the first time you check photos, or System Settings › Privacy & Security › Photos |
| **Fan control helper** (optional, Macs with fans) | Lets you set fan speeds. Fans go back to macOS automatically above 95 °C or when CachePop quits | Settings › General › Fan control, then allow it in System Settings › Login Items |

> [!NOTE]
> CachePop isn't sandboxed, so it can run `simctl` and `brew` and reach developer folders. The fan helper only accepts connections from CachePop signed by the same team. If you build with your own team, update `teamID` in `CachePopShared/FanHelperProtocol.swift`.

---

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘0 | Go to Smart Scan |
| ⌘1 – ⌘9 | Go to Clean Up, Large Files, Photos, System Monitor, Disk Usage, Applications, Login Items, Maintenance, Duplicates (Organize is in the View menu, without a shortcut) |
| ⌘, | Settings |
| ⌘R | Scan again |
| ⇧⌘⌫ | Clean what's selected in Clean Up (asks you to confirm first) |
| ⌘Y | History |
| ⌘[ | Go back a folder in Disk Usage |
| Return or Space | Open the focused folder in Disk Usage |
| Space | Open or close Quick Look in the Large Files list |
| ⌃⌘ and a letter | Open an enabled menu bar panel: P (CachePop), T (Temperature), C (CPU), G (GPU), M (Memory), D (Drive), B (Battery), S (Sensors) or N (Network) |
| ⌘Q | Switch to menu-bar-only mode when a menu bar item is enabled; otherwise quit |
| ⌥⌘Q | Quit completely, including menu bar readings (while a menu bar item is enabled) |

---

## Project structure

CachePop uses feature-based MVVM with Clean Architecture boundaries. Feature domain models,
policies and service contracts depend on Foundation; data adapters implement those contracts;
presentation owns SwiftUI views and observable view models. Live adapters are assembled in
`App/Composition/FeatureComposition.swift` and `AppModel`.

```
CachePop/
├── App/                         Entry, navigation, lifecycle and dependency composition
├── Core/
│   ├── Domain/                  Shared values, cleanup models and external-service contracts
│   └── Data/                    Filesystem, command, disk, notification and permission adapters
├── Features/
│   ├── SmartScan/
│   ├── CleanUp/
│   ├── LargeFiles/
│   ├── Photos/
│   ├── SystemMonitor/
│   ├── DiskUsage/
│   ├── Apps/
│   ├── LoginItems/
│   ├── Maintenance/
│   ├── History/
│   ├── Settings/
│   │   └── Each feature uses Domain/, Data/ and Presentation/ as needed
│   └── MenuBar/Presentation/    Native status items and popup presentation
├── Shared/                      Theme, reusable presentation and native UI collaborators
└── Debug/                       Fixture data, demo tour and diagnostics
CachePopFanHelper/               Separate privileged XPC executable
CachePopShared/                  App/helper protocol, portable fan values and SMC adapter
CachePopTests/                   Unit and service-contract tests (Swift Testing)
CachePopUITests/                 Native UI tests
LaunchDaemons/                  Embedded helper launchd configuration
```

Run `python3 scripts/check-architecture.py --typecheck` to check dependency boundaries and
compile the complete domain without any app, UI or data-adapter sources. See
[Architecture](docs/architecture.md) for dependency rules and testing guidance.

---

## Development

### Run the tests

Run the unit tests. They use temporary folders and stand-in services, and never clean your files:

```bash
xcodebuild test -project CachePop.xcodeproj -scheme CachePop -destination 'platform=macOS' \
  -only-testing:CachePopTests \
  -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1
```

The UI tests open the app and control your mouse and keyboard, so leave the Mac alone until they finish. Most use demo data, but the template launch tests in `CachePopUITests.swift` and `CachePopUITestsLaunchTests.swift` open the app normally. This command runs only the main flows, with demo data:

```bash
xcodebuild test -project CachePop.xcodeproj -scheme CachePop -destination 'platform=macOS' \
  -only-testing:CachePopUITests/AppFlowUITests \
  -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1
```

Keep the tests serial. When a test checks that slow work doesn't block something, check what finished first rather than setting a time limit: a busy Mac can miss the limit even when the code is right.

### Try it without touching your Mac

Debug builds have a **demo mode** that builds a miniature developer Mac (derived data, simulators, package caches, logs, Trash) in a temporary folder and runs the whole app against it. Cleaning really deletes those fixture files, so you can test the full flow safely.

Add `-CachePopDemo` under **Product › Scheme › Edit Scheme › Run › Arguments**, then run.

### Update the README screenshots

The pictures in `docs/screenshots` come from demo mode, so they show fixture files and a made-up 500 GB disk rather than your own. The demo tour opens every screen in light and dark, saves a PNG of each and quits, in about three minutes, without taking focus. Run it on a Debug build from a scratch folder, so it doesn't write files into the repository:

```bash
cd "$(mktemp -d)"
/path/to/Debug/CachePop.app/Contents/MacOS/CachePop -CachePopDemo -ApplePersistenceIgnoreState YES \
  -CachePopTourQuiet -CachePopTour "$PWD/shots"
```

Then copy the screens you want, scaled to 1400 pixels wide, for example `sips -Z 1400 shots/00c-smart-scan-results.png --out docs/screenshots/smart-scan.png`. Keep the Mac unlocked while it runs: behind a lock screen, System Monitor only gets its first reading.

### Make a release DMG

Public builds contain a universal app for Apple silicon and Intel, signed with Developer ID and notarized by Apple. The installer uses a branded drag-to-install window with an Applications shortcut.

Installers are saved in `build/`, which is excluded from Git. A DMG only includes the code from when it was built, so build a new one after changing the app. `build/CachePop-1.0-unnotarized.dmg` is a local development build that hasn't been notarized, so don't share it. The notarized public installer is kept separately as `build/CachePop-1.0-public.dmg`.

Run the commands below from the repository root. Install the Finder layout tool once:

```bash
python3 -m venv build/dmg-tools
build/dmg-tools/bin/python -m pip install -r scripts/dmg-requirements.txt
```

`scripts/make-dmg.sh` can sign the app in two ways. Both need an active Apple Developer Program membership for the project's team. The script chooses one automatically:

| | Local certificate | Xcode cloud signing |
|---|---|---|
| **Used when** | A **Developer ID Application** certificate for the team is in this Mac's keychain | There isn't one |
| **Set up** | Create the certificate in **Xcode › Settings › Accounts › Manage Certificates**, then save your notary credentials (below) | In **Xcode › Settings › Accounts**, sign in with an Apple ID that can use the team's cloud-managed Developer ID certificate |
| **Notarized and stapled** | The DMG | The app inside the DMG |
| **DMG signed** | Yes | No; only a local certificate can sign it |

For a local certificate, save the notary credentials in your keychain once. The command asks for an app-specific password, which you can create at account.apple.com under **Sign-In and Security**:

```bash
xcrun notarytool store-credentials CachePop --apple-id 'you@example.com' --team-id 4R2U97FG78
```

Once signing is set up, build the release:

```bash
scripts/make-dmg.sh
```

The script archives the app, signs it, has Apple notarize it, checks the result and saves `build/CachePop-1.0.dmg`. With cloud signing, the script waits up to 40 minutes for Apple to notarize the app. If Apple says the team's membership isn't eligible, renew it at developer.apple.com/account and run the script again.

| Option | What it does |
|---|---|
| `--dev` | Makes `build/CachePop-1.0-dev.dmg` with a development certificate, for testing on this Mac |
| `--skip-notarize` | Signs with Developer ID but doesn't notarize, so other Macs refuse the app. It also saves to `build/CachePop-1.0.dmg` |
| `--repackage` | Rebuilds only the DMG from the app already exported. Use it with the same mode, such as `--dev --repackage`, after changing only the installer's artwork or layout |
| `--profile NAME` | Uses a different saved notary profile |
| `--output DIR` | Saves the DMG and archive in another folder. Set `CACHEPOP_DMG_PYTHON` to the full path of `build/dmg-tools/bin/python` |

Use the same `--output` folder when repackaging. The archive and its debug symbols stay in that folder's `work/` (`build/work/` by default) for reading crash reports. The next full build replaces that folder, so copy the archive somewhere else for every version you share. Forks need their own signing team, with the same team ID in the Xcode project, `TEAM_ID` in `scripts/make-dmg.sh` and `teamID` in `CachePopShared/FanHelperProtocol.swift`.

---

<div align="center">

Made for Macs that are always running out of space.

</div>
