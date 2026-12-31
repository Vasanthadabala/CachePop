# CachePop interface review

The first screen answers three questions in order. How much space is free? What will a scan check? What have previous cleans recovered?

![Smart Scan with a storage gauge, four scan categories and cleaning history](screenshots/smart-scan.png)

## Research and design choices

| Reference | Interaction studied | Decision for CachePop |
| --- | --- | --- |
| [CleanMyMac Smart Care](https://macpaw.com/support/cleanmymac/knowledgebase/smart-care) | A single scan leads to category tiles with review controls. | Keep CachePop’s quick scan focused on caches and logs. Give each available category a visible **Review** action. Open its sheet without losing the current selection. |
| [CCleaner for Mac Clean Clutter](https://support.ccleaner.com/s/article/what-is-clean-clutter?language=en_US) | Users see the space found before deciding what to remove. Large files have a dedicated group. | Show the selected total prominently in Smart Scan. Separate selected and unselected bytes in Clean Up. Keep Large Files in the sidebar with its size threshold and folder choice visible before scanning. |
| [DaisyDisk disk map](https://daisydiskapp.com/guide/2/en/UnderstandingSunburst/) | A visual comparison of sizes stays connected to named folders and paths. | Pair the drive breakdown with a ranked folder list, byte counts and relative size bars. Use the same violet accent for the list and the Disk Usage section. |

These comparisons come from the vendors’ published guides. The screenshots here are from CachePop’s native SwiftUI demo.

## Reviewing a scan

![Dark appearance showing selected, empty and locked categories](screenshots/scan-results-dark.png)

In this example, web caches and logs add up to **26.2 MB**. Slack is open, so its **12.6 MB** stays out of the total. A lock and a written reason explain why. The empty category stays in its usual position. **Clean Selected** opens the existing confirmation sheet.

## Across the app

The sidebar and main pane share one background, with a thin divider between them. Light mode uses `#F9F9F9` with white cards and a white selection highlight. Dark mode uses neutral gray (`#1C1C1C`) with black cards (`#000000`) and a lighter gray (`#333333`) behind the selected sidebar item.

| Area | What changed |
| --- | --- |
| Launch, navigation and menu bar | The CachePop symbol and name share the same color, pure black in light mode and pure white in dark mode. Section icons, order and keyboard shortcuts stay familiar. A raised row marks the current section. |
| Clean Up, Large Files, Duplicates, Photos, Organize and Disk Usage | A shared header shows the task and its main action. The selected folder or photo source stays near the button. Results use quieter backgrounds to keep names, sizes and selection controls readable. |
| Applications and Login Items | The selected app has a distinct detail area. Both tools use the shared result summary and section colors. |
| Maintenance | Each task explains when to use it. The info button describes the effect, and a lock identifies tasks that require an administrator password. |
| System Monitor | The six tabs span the available width. Current readings stand out above the histories. Charts show a waiting message while the first samples arrive. |
| Settings, history and sheets | Settings tabs pair text with symbols. Shared backgrounds, separators and labels distinguish cards in both appearances. Explanations for locked cleanup items stay readable. |

<p>
  <img src="screenshots/large-files.png" width="49%" alt="Large Files scan setup" />
  <img src="screenshots/maintenance.png" width="49%" alt="Maintenance task cards" />
</p>
<p>
  <img src="screenshots/system-monitor.png" width="49%" alt="System Monitor CPU overview" />
  <img src="screenshots/settings-dark.png" width="49%" alt="General settings in dark mode" />
</p>

## Verification

The demo tour exercises the app with temporary files, a sample disk and simulated maintenance and fan control. System Monitor shows live hardware readings. The tour captures the main screens, review sheets, progress, completion, menu panels and selected dark appearances. The [README](../README.md#update-the-readme-screenshots) explains how to run it at the default or compact width.
