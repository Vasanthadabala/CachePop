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

The Menu Bar feature is presentation for the same monitoring and application state, so it has no duplicate domain or data layer.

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
- `App/Composition/FeatureComposition.swift` provides live convenience initializers. `AppModel` coordinates features, settings, demo dependencies, monitoring clients, history updates, and space refreshes.
- Data sources must not import SwiftUI/Observation, own observable UI state, reference view models, or style components.
- Native UI interactions belong to presentation collaborators. For example, Large Files asks `DesktopInteracting` for a chosen folder rather than constructing an `NSOpenPanel` inside its view model. Window-visibility handling remains a native presentation concern. Process identity, normal termination, self-protection, and native-object caching are handled by an injected process controller.
- Shared code belongs in `Core` only when multiple features use it. Feature-specific scanners and persistence stay with their feature.
- A layer does not need an empty folder, a pass-through use-case wrapper, or a new framework merely to match the diagram.

## Cleaning rules

These rules keep cleaning safe, so every change has to keep them:

- **Check again before removing.** The engine checks paths, running apps, builds and simulators, and the Never Clean list during the clean, not only during the scan. Old logs and Mail attachments also carry a `FileStamp` from the scan; if it no longer matches, they're kept.
- **Keep `PathSafety` exceptions exact.** Allow one exact folder or a narrowly defined type of folder, never a whole Apple container. Outside the home folder, files may only be deleted inside clang's module cache and third-party apps' own folders in the account's cache folder. Scanners offer those two only when scanning the logged-in account's own home, so test fixtures never include them. Reviewed app builds on other disks have a separate exception and can only go to the Trash.
- **Say what tools change.** A tool-run action can't leave out one folder, so its item lists the folders it changes in `affectedFolders`. If a Never Clean folder is one of them, inside one or contains one, the whole item is left out.
- **Unlock, but don't tick.** Rows blocked by an open app (`InUseCheck.followsOpenApps`) update in the review as apps open and quit. A row that unlocks is never ticked automatically. Rows blocked by a build tool need a new scan.
- **Tick only by policy.** `RecommendationPolicy.tickedDeveloperCaches` lists the only developer caches that start ticked. Downloads and browser data never start ticked.
- **Keep saved item IDs working.** The Never Clean list saves item IDs. If an ID is replaced, keep honouring the old one, as `DownloadsScanner.skippedInstallersID` does.
- **Use one Never Clean list.** Large Files and Photos get its folders when they scan and again before files move. Large Files reads them from its settings; `AppModel` passes them to Photos.

## Feature contracts

| Feature | External operations exposed to presentation |
| --- | --- |
| Clean Up | `CleanupServicing`, `TrashRestoring` |
| Large Files | `LargeFilesScanning`, `FileClassifying`, `LargeFilePreferencesProviding`, `FileActionPerforming`, `TrashRestoring` |
| Photos | `PhotoScanning`, `PhotoLibraryManaging`, `FileActionPerforming`, `TrashRestoring` |
| Disk Usage | `DiskUsageMeasuring` |
| Applications | `ApplicationManaging`, `AppCataloging` |
| Login Items | `StartupControlling`, `LoginItemsListing` |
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

It checks domain imports and outer-layer type references, data-to-presentation references, concrete adapters in view models, feature source placement, and duplicate source basenames. It then invokes the Swift compiler on all domain sources in isolation, treating warnings as errors. The compiler check catches dependencies expressed through functions and extensions that a source-name check can miss. This is source-level enforcement; the app still builds as one module.

Run the complete unit suite:

```sh
xcodebuild test -project CachePop.xcodeproj -scheme CachePop \
  -destination 'platform=macOS' -only-testing:CachePopTests \
  -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1
```

`ArchitectureContractTests` exercises scans, removal/recovery, Photos access denial, disk measurement, application removal, settings/login registration, process control, and history through injected test services. Existing scanner, safety, resource, navigation, and monitoring tests cover the live implementations against controlled fixtures. The `FunctionalAudit…Tests` suites cover the fixes in the [November 2026 functional audit](audits/2026-11-29-functional-audit.md), and `CleanUpCoverageTests` covers open apps' caches, macOS and Xcode caches, and Downloads. Native UI tests verify the composed application; they control the mouse and keyboard while they run.

When testing that slow work doesn't block something, use a stand-in that counts finished work and check that nothing finished first. A time limit can fail on a busy Mac even when the code is right.

To find changed code that no test reaches, add `-enableCodeCoverage YES -resultBundlePath <path>` to the test command. Then run `xcrun xccov view --archive --file <source file's full path> <path>` for each changed file.
