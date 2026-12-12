# Permissions, local data and removal

[Home](../../README.md) · [简体中文](../zh-CN/privacy.md) · [Quick start](quick-start.md) · [Troubleshooting](troubleshooting.md)

This guide describes the **1.7.0 release candidate**. On first launch, Auto-approval is paused and Command relay is off. **Stable 1.6.1 starts the relay by default.** Before upgrading, check the old app for running commands and quit it when they finish.

## What you authorize

- **Accessibility** lets GeminiApprover read controls and send clicks. Preview reads the Gemini window and displays matches without clicking. Auto-approval can press an approval button in the current chat. If you enable background checks, it can also switch chats. The app checks how long it’s been since recent input to avoid switching while you work. It doesn’t record what you typed.
- **Command relay** runs commands under your macOS account. Any program with write access to `~/gemini-bridge/inbox/` can submit a request. The relay cannot tell who wrote a file from its name. Once it’s listening, new commands can run without individual confirmation. They may read or change files, contact network services or use available permissions to control other apps. Only enable the relay if you trust the programs that can write there.
- **Start relay on launch** is a separate choice. With it enabled, the app checks for queued requests on launch and waits for review if it finds any. **Stop receiving** disables this preference. Pausing approvals or revoking Accessibility alone leaves the relay able to run commands.
- **Command-line monitor** uses the terminal’s Accessibility access and has its own start and stop scripts. Granting access to a terminal can affect other commands launched from it. Skip this permission if you only use the app.

## What stays on this Mac

Use Finder → Go → Go to Folder to open the folders below. The `~` prefix means your home folder.

| Location | Contents |
| --- | --- |
| **Recent activity** | Up to 200 entries from this session. Preview matches may include chat titles. Those preview details are omitted from the app log. |
| `~/gemini-approver/` | The app’s `app.log` and archives, including status changes, click labels, relay request IDs and errors. |
| `~/gemini-bridge/` | Requests in `inbox/`, archived requests in `done/` and `skipped/`, results and receipts in `outbox/`. Commands, working folders and output can contain sensitive information. |
| Inside `~/gemini-bridge/` | `inflight/` tracks work in progress, `results-pending/` holds undelivered results and `used/` remembers request IDs to prevent replays. |
| `~/Library/Application Support/GeminiApprover/Locks/` | Files used to keep monitors and desktop actions from overlapping. macOS releases locks when the process exits. |
| Source folder | `gemini_v3.log` and `.gemini_v3-state/` belong to the command-line monitor. The app’s cleanup settings do not cover them. |

macOS stores app preferences, including the monitoring scope and relay launch choice, under `com.dingjinhao.gemini-approver`. Avoid secrets in request IDs. Review any files, logs, screenshots and `axtool` output before sharing them. Commands and actions approved in Gemini can have effects outside these folders and outside your Mac.

## Clear history

**Clear list (keep files)** only empties Recent activity. In **Settings**, the default retention for app logs and completed relay records is 30 days. You can choose 7, 30 or 90 days or keep them indefinitely. Log cleanup runs as logs are written. The relay checks for old records when enabled and roughly daily while running.

**Clear local history…** deletes app logs and eligible archived requests and results. It keeps used IDs, queued and running requests and undelivered results. Save any results you still need first. Clearing history cannot undo completed actions.

## Stop, quit or uninstall

1. Choose **Stop all**. Open **Tasks** and wait for running commands and result delivery to finish. If you interrupt a command, check for partial results.
2. Choose **Quit** from the menu bar. Closing the window leaves the app running. If commands are still running when you quit, choose **Quit when finished** or **Interrupt and quit**.
3. If you used the command line, run `./stop.sh` from the same source folder where you ran `./start.sh` or `./start.sh --background`. Quitting the app leaves that monitor running.
4. To uninstall, revoke GeminiApprover’s Accessibility access in System Settings and move the app to the Trash. Review the terminal’s permission separately if you granted it.
5. Removing the app leaves local data behind. Once all copies and monitors have stopped, back up what you need and review the folders above before removing any files. Other tools may still use the relay folder. Removing `used/` loses replay protection for old IDs.
