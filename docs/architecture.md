# CachePop architecture

CachePop combines feature-based organization, MVVM presentation, and Clean Architecture dependency boundaries. The app and privileged fan helper remain separate native targets. Feature layers are source folders within the app target; they are not separate framework targets.

## Responsibilities

| Area | Owns | Depends on |
| --- | --- | --- |
| Feature `Domain` | Value models, rules, policies, and interfaces for external operations | Foundation, shared domain values, other domain contracts |
| Feature `Data` | Scanning, image decoding, hardware readers, persistence, and implementations of domain interfaces | Domain and native macOS frameworks |
| Feature `Presentation` | SwiftUI screens, observable view models, transient state, animations, and UI lifecycle | Domain interfaces, shared presentation, native UI collaborators |
| `Core/Domain` | Contracts and values reused across features | Foundation |
| `Core/Data` | Filesystem and command adapters, disk capacity, Trash recovery, permissions, and notifications | Domain and native system APIs |
| `Shared` | Theme, components, icons, and native presentation helpers | Domain and UI frameworks |
| `App` | Composition, navigation, window/application lifecycle, and coordination between features | All application layers |

Each Clean Up group comes from one or more scanners in `CleanUp/Data`; developer caches, for example, also include Docker's. `RecommendationPolicy` decides what may start ticked, the Never Clean list is applied, and `CleanupEntryBuilder` adds the entries that can be chosen one by one. Downloads come from `DownloadsScanner`: up to 200 rows with one download each, which `DownloadRow` shows as a list, then one row for the rest. `CleanupItem.download` tells the two kinds of row apart.

The review page shows one row per category. `CleanUpViewModel.openedGroup` is the category whose dialog (`CleanupGroupSheet`) is open. It's cleared when the user asks to clean, rescans, starts over or leaves Clean Up, and when the category's last item is skipped. `CleanupGroupLine.lines` decides which items and entries the dialog lists, including during a search, so it can be tested without the view. `CleanupItem.listsEntries` decides which items can open.

The Menu Bar feature is presentation for the same monitoring and application state, so it has no duplicate domain or data layer. Smart Scan is presentation too: `SmartScanViewModel` starts Clean Up's quick scan (`CleanupScanScope.quick`: the general scanner alone, keeping only items that come back by themselves) and works every figure and tile out from `CleanUpViewModel`, so it holds no results that could disagree with Clean Up's. The page has four tiles (`SmartScanViewModel.Category`: apps, web, macOS, logs), and `category(of:)` puts every item of the quick result on exactly one, so nothing the scan would clean is out of sight. The data layer says what is a web cache (`CleanupItem.isWebCache`: Safari's cache, browsers' caches, web caches inside apps, and an open browser's or web-based app's caches); anything unmarked is an app's. A tile's details open in a sheet on the page, built from Clean Up's own rows; nothing on the page changes section. A quick scan belongs to Smart Scan: leaving Smart Scan clears it, as leaving Clean Up clears Clean Up, and Clean Up's sidebar row and the menu bar read `CleanUpViewModel.ownPhase`, which ignores it. Keep a quick scan quick: don't add a scanner to it that runs a tool, measures something large, or offers anything that doesn't come back.

Each section's color is a `ModuleStyle` (`AppSection.style`). `RootView` puts it in the environment (`\.moduleStyle`) and sets the tint for the detail area, so shared components color themselves. Use `style.gradient` for icon tiles, `style.tint` for figures and strokes on the page, and `style.control` (one flat shade) for a button or checkbox with a white label. `AppTheme.Modules.smartScan` is the app's main color and the default `\.moduleStyle`.

Icons in a list on a page are drawn like the sidebar's: `IconTile(symbolName:style:)`, a white glyph on a section color, each with its own. A category that appears on more than one page has a fixed color (`CleanupGroupKind.style`, `QuickScanColors.style(for:)`); otherwise take `AppTheme.Modules.iconStyle(at:on:)`, which starts from the page's color and goes round the section colors. Figures, ticks and buttons stay in the page's color. A bar with parts uses shades of the page's color (`style.control`, `style.light`, and a faint `style.tint` for the rest); only Clean Up's bar and scanning ring take their categories' colors. An item that is one app's data carries `CleanupItem.appPath`, and its row shows that app's icon. A Stop button uses `stopAction()`.

```mermaid
flowchart TD
    A[App composition] --> P[Presentation: View and ViewModel]
    A --> D[Data: live adapters]
    P --> C[Domain: models, policies and service contracts]
    D --> C
    D --> M[macOS APIs and persistence]
```

The arrows show source dependencies. At runtime a view invokes its view model, which calls an injected domain interface; the live data adapter performs the external operation and returns domain values.

## Dependency rules

- Domain sources import Foundation only. They must compile together without AppKit, SwiftUI, SwiftData, IOKit, the app entry point, or adapter sources. The app/helper `FanSample` value is included in that check.
- View models receive their external operations in designated initializers. They do not construct live engines, open native panels, read folders, register login items, or write UserDefaults themselves.
- View models set their `phase` without `withAnimation`; each page animates it with `.animation(_:value:)`. Set inside `withAnimation` after other changes, SwiftUI could redraw a view before the new phase was stored, and the sidebar kept its spinner after a scan had finished.
- `App/Composition/FeatureComposition.swift` provides live convenience initializers. `AppModel` coordinates features, settings, demo dependencies, monitoring clients, history updates, and space refreshes.
- Data sources must not import SwiftUI/Observation, own observable UI state, reference view models, or style components.
- Native UI interactions belong to presentation collaborators. For example, Large Files asks `DesktopInteracting` for a chosen folder rather than constructing an `NSOpenPanel` inside its view model. Window-visibility handling remains a native presentation concern. Process identity, normal termination, self-protection, and native-object caching are handled by an injected process controller.
- Shared code belongs in `Core` only when multiple features use it. Feature-specific scanners and persistence stay with their feature.
- A layer does not need an empty folder, a pass-through use-case wrapper, or a new framework merely to match the diagram.

## Cleaning rules

These rules keep cleaning safe, so every change has to keep them:

- **Check again before removing.** The engine checks paths, running apps, builds and simulators (also whether an unavailable one's runtime is back), broken login items, and the Never Clean list during the clean, not only during the scan. Each cache folder's app is checked against a list of open apps at most a second old. Old logs, Mail attachments and AI tool history also carry a `FileStamp` from the scan; if it no longer matches, they're kept, whether they were to be deleted or moved to the Trash. Give an entry the stamps of its own files too, or choosing only some entries skips the check.
- **Keep `PathSafety` exceptions exact.** Allow one exact folder or a narrowly defined type of folder, never a whole Apple container. Outside the home folder, files may only be deleted inside clang's module cache and third-party apps' own folders in the account's cache folder. Scanners offer those two only when scanning the logged-in account's own home, so test fixtures never include them. Reviewed app builds on other disks have a separate exception and can only go to the Trash.
- **Say what tools change.** A tool-run action can't leave out one folder, so its item lists the folders it changes in `affectedFolders`. If a Never Clean folder is one of them, inside one or contains one, the whole item is left out.
- **Unlock, but don't tick.** Rows blocked by an open app (`InUseCheck.followsOpenApps`) update in the review as apps open and quit. A row that unlocks is never ticked automatically. Rows blocked by a build tool need a new scan.
- **Lock a browser, not Browser caches.** Every browser is one entry of `general.browserCaches`, open or not. An entry carries its own `inUseCheck` (its app's cache folders, or `safariCheck`) and `blockedReason` (`EntryLocks`): a locked entry is never selected or counted (`availableBytes`), the engine skips one that's in use at clean time, and it unlocks without being ticked. The item itself is locked only when every entry is.
- **Tick only by policy.** `RecommendationPolicy.tickedDeveloperCaches` lists the only developer caches that start ticked. Downloads and project builds never start ticked.
- **Scan only the internal drive.** A scanner that follows recorded paths, app copies or chosen folders checks `CleanupEnvironment.isOnInternalDrive` (`InternalDrive.contains` when live) and leaves external, network and disk-image volumes alone. Large Files reports such a folder in `LargeFilesResult.externalRoots`.
- **Recognise project builds by what they are.** `ProjectBuildScanner.kind(of:)` decides, and `PathSafety` asks it again before each folder is moved (`isProjectBuild`, Trash only). A name is never enough: it needs the project file beside it, or Xcode's own proof inside it. Its clean waits while a build tool runs, or while any process's command line names the project folder (a dev server, `cargo`, Gradle). A folder holding anything unrecognised is never offered whole. The scanner only walks folders that tools have recorded as projects and the conventional code folders in home, never a disk, and never Desktop, Documents or Downloads without Full Disk Access. Hidden folders, `Library` and tools' own installs are refused in `isAllowedLocation`, so add to that list rather than around it.
- **Treat AI tool history as the user's own.** `AssistantHistoryScanner` lists Codex and Claude Code conversations, and Codex's generated images, only when untouched for a month, never ticked and for the Trash only (`RecommendationPolicy`, and Trash-only roots in `PathSafety`). It lists a Claude Code conversation by its ID alone: the transcript and the folder of the same name. `PathSafety` refuses a project's `memory` folder separately, so nothing else may reach it either.
- **Leave unfinished downloads that may still be arriving.** `DownloadsScanner.isAbandoned` lists one only after a day with no change, and an unreadable date counts as still arriving.
- **Leave browsing data alone.** There's no scanner or `PathSafety` exception for browser history, cookies, bookmarks or passwords. `browserHistoryAndCookiesAreNeverFoundOrRemoved` checks this. Browser caches are still cleaned.
- **Keep saved item IDs working.** The Never Clean list saves item IDs. If an ID is replaced, keep honouring the old one, as `DownloadsScanner.skippedInstallersID` does. If something can be listed under two IDs, skipping either must skip both, as `SimulatorScanner.otherID(of:)` does. Check items with `NeverCleanList.skips`. Give a skipped item its own row instead of putting it in a row shared by several, because only whole rows are checked.
- **Look listed folders up once.** To check many paths, make one `NeverCleanFolders` for each group scanned or item cleaned. It looks up the listed folders once, but looks up each path when it's checked. Don't save those results.
- **Read only what a check needs.** Before cleaning an item, the engine reads the process list or a simulator set only if its `InUseCheck` uses them (`readsProcesses`, `simulatorSets`). Whatever it uses must still be read just before the item is removed.
- **Organize only moves loose files, and can undo.** `FolderOrganizer` (`FolderOrganizing`) sorts the files directly inside a folder by kind, never replaces anything, and keeps an `OrganizeOutcome` that Undo replays backwards. `refusal(for:home:)` turns away folders where moving files could break an app, a library or a project.
- **Likely copies are found after identical ones, and only ticked by hand.** `LikelyCopies` (Data) compares the candidates `LargeFilesScanner` collected by a 64 × 64 grey glance (at most 1% of pixels may differ) plus metadata (photo capture time and camera shot number, video length, PDF page count and every page's text and form fields, Word text). Photos whose glances match are compared again up close (`sameUpClose`), because two receipts differ in a line a glance can't show; `blockTolerance` was measured, so measure again before changing it. Read what files say about themselves first, and open only pictures that could have a partner. Every two files of a set must be able to match, not only neighbours. A looser 16 × 16 check once listed shots taken one after the other as the same photo; `LikelyCopiesTests` keeps a burst pair that must not match. Its sets carry a `DuplicateMatch` other than `.identical`, so `extraCopies` and Select Extra Copies leave them out.
- **Large Files and Duplicates share one view model.** `LargeFilesViewModel.kind` (`FileSearch`) says which section it is, and its scan asks `LargeFilesScanning` for only that kind, so Large Files never compares files and Duplicates never lists large ones. `AppModel` holds one of each.
- **Use one Never Clean list.** Large Files, Photos and Applications get its folders when they scan and again before files move. Large Files reads them from its settings; `AppModel` passes them to Photos and Applications.

## Monitoring rules

Monitoring runs all day, so small costs add up:

- **Draw menu bar readings with `MenuBarCanvas`.** Don't use `ImageRenderer` for anything that changes every second. Drawing four readings with it kept about 60 MB more memory in use. Change an item's image and tooltip only when its reading changes.
- **Put nothing that draws text in a status bar button.** Its image carries the text. A text field there made the menu bar draw itself again without end, using 85% of a core.
- **Never use `.contentTransition(.numericText())`.** It keeps graphics memory for each change and never frees it. Use `.steadyFigure()`; `check-architecture.py` refuses the other.
- **Don't animate what changes every second.** A bar with a live reading takes `isLive: true`. Gliding to each value kept the CPU page redrawing all the time, at 17% of a core.
- **Choose how often commands run from what's showing.** `MonitorReadRequest` sets how often `ps` and `top` start. They run less often in the background, where `ps` must run more often than every 10 seconds because popups only use rows that recent. Only read data for a list that can be shown.
- **Keep the sampler's work when its loop restarts.** Opening a popup or changing page starts a new reading loop. Call `cancelPendingReadings` only when readings stop, or popups open with empty lists. Keep the IOReport subscription too, since making a new one takes over 250 ms of CPU time.
- **Read the power log only after a gap.** Printing it takes `pmset` about 5 seconds of CPU time.
- **Read what nobody sees only now and then.** While nothing shows them, IOReport, temperatures and the GPU process list are read every 5 seconds, recent enough for a popup's first reading; the fan heat check, the temperature item and recordings still read temperatures every second. Save stored histories at most every 5 minutes, and when their readings stop or CachePop quits.
- **Don't block Swift's shared threads.** They are one per core and run the sampler and the fan heat check too. Long folder walks and image decodes go elsewhere: run them with `FolderWalkExecutor.shared`, as Clean Up's scan and the Applications list do, or on a dispatch queue or through a limit, as `DiskUsageScanner`'s walk queue and `PhotoThumbnails`' decode slots do.
- **Read a figure only as often as it's shown.** Coming back to CachePop and the Drive item check free space with `statfs` first (`AppModel.refreshDisk(onlyIfChanged:)`) and ask for the purgeable-aware figure only when it moved; volumes are read only while System Monitor shows them.
- **Pause what nobody can see.** While the displays sleep or another user's session is in front, only the fan heat check and a recording keep sampling. Traffic during such a pause still counts towards the network totals (`NetworkUsageHistory.longestPause`); any other gap over 10 seconds doesn't.
- **Each view releases only what it requested.** Keep that in the view's own state. Shared state, such as the open page, may have changed before the view disappears.

Work out totals for long lists when their data changes, not each time a view reads them, as `LargeFilesViewModel.selection` does. Data several Clean Up scanners need (installed apps, a project's recorded folder, Codex's thread list) is read once per scan through `ScanContext.shared`; app signatures are kept between scans (`AppGroupSignatures`) and read again only when their bundle changes.

## Administrator passwords

Never run `do shell script … with administrator privileges` in CachePop itself. It holds the main thread until it finishes, which also stops the fan heat check. `LiveStartupControl` runs `DaemonSwitchProcess` instead, in a second copy of CachePop's own program, so macOS should still show CachePop's name. Started through `osascript`, the prompt would most likely show that name.

`CachePopMain` runs it before anything else in the app. Keep these rules:

- **Always exit.** The second copy never opens the app, even when it refuses a request.
- **Check again in the second copy.** It only runs if its parent is the same program. It accepts only a `DaemonSwitch`: a plain label, a property list directly inside `/Library/LaunchDaemons`, and on or off. Never pass it a command.
- **Stay out of the Dock.** It sets its activation policy to `.prohibited` before running AppleScript.
- **Quit together.** It exits as soon as its parent does.
- **One prompt at a time.** `LoginItemsViewModel.isLocked` makes other daemons wait, and `isPasswordPromptOpenElsewhere`, wired in `AppModel`, makes Login Items and Maintenance wait for each other.

Maintenance jobs that need a password use the same second copy (`AdminMaintenanceProcess`, through `DaemonSwitchProcess.execute`). It accepts only a job's name and looks the command up in `AdminMaintenance.commands`: add a job there, with full paths and fixed arguments, and never let a request carry text that reaches the shell. `MaintenanceViewModel` runs one job at a time.

Tests must never give the second copy a valid request, because that would show a real password prompt.

## Feature contracts

| Feature | External operations exposed to presentation |
| --- | --- |
| Clean Up | `CleanupServicing`, `TrashRestoring` |
| Large Files | `LargeFilesScanning`, `FileClassifying`, `LargeFilePreferencesProviding`, `FileActionPerforming`, `TrashRestoring` |
| Photos | `PhotoScanning`, `PhotoLibraryManaging`, `FileActionPerforming`, `TrashRestoring` |
| Disk Usage | `DiskUsageMeasuring` |
| Applications | `ApplicationManaging`, `AppCataloging` |
| Login Items | `StartupControlling`, `LoginItemsListing` |
| Maintenance | `MaintenanceRunning` |
| Smart Scan | None of its own: the Clean Up view model |
| System Monitor | `SystemSampling`, `FanControlling`, `ProcessApplicationControlling`, and a `ProcessorIdentity` value |
| Settings | `SettingsStoring`, `AppLoginControlling` |
| History | `CleanHistoryStoring`, returning plain `CleanHistoryEntry` values |

Application records contain values rather than `NSImage` or running-process handles. Presentation loads bounded display-size icons. Native running-application lookup remains in the Applications adapter.

History's original `CleanRecord` SwiftData entity, field names, store name, and file location are retained. Its adapter maps persisted records to domain entries, keeping SwiftData out of presentation. Existing UserDefaults keys are also retained.

## Verification

Run the boundary check from the repository root:

```sh
python3 scripts/check-architecture.py --typecheck
```

It checks domain imports and outer-layer type references, data-to-presentation references, concrete adapters in view models, view models setting their phase inside `withAnimation`, feature source placement, and duplicate source basenames. It then invokes the Swift compiler on all domain sources in isolation, treating warnings as errors. The compiler check catches dependencies expressed through functions and extensions that a source-name check can miss. This is source-level enforcement; the app still builds as one module.

Run the complete unit suite:

```sh
xcodebuild test -project CachePop.xcodeproj -scheme CachePop \
  -destination 'platform=macOS' -only-testing:CachePopTests \
  -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1
```

`ArchitectureContractTests` exercises scans, removal/recovery, Photos access denial, disk measurement, application removal, settings/login registration, process control, and history through injected test services. Existing scanner, safety, resource, navigation, and monitoring tests cover the live implementations against controlled fixtures. The `FunctionalAudit…Tests` suites cover the fixes in the [November 2026 functional audit](audits/2026-11-29-functional-audit.md), and `CleanUpCoverageTests` covers open apps' caches, macOS and Xcode caches, and Downloads, while `CleanUpDialogTests` covers the review's rows and dialogs. `DaemonSwitchTests` covers switching launch daemons. `DeepCleanTests.swift` covers project builds, AI tool history, unfinished downloads, Maintenance and Smart Scan. The `ResourceAudit…Tests` suites cover the fixes in the [December 2026 resource audit](audits/2026-12-01-resource-audit.md), and the `DecemberAudit…Tests` suites those in the [audit of 22 December](audits/2026-12-22-full-audit.md). Native UI tests verify the composed application; they control the mouse and keyboard while they run.

When testing that slow work doesn't block something, use a stand-in that counts finished work and check that nothing finished first. A time limit can fail on a busy Mac even when the code is right.

To find changed code that no test reaches, add `-enableCodeCoverage YES -resultBundlePath <path>` to the test command. Then run `xcrun xccov view --archive --file <source file's full path> <path>` for each changed file.
