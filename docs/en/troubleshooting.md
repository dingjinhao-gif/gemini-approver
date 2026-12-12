# Troubleshoot by status

[Home](../../README.md) · [简体中文](../zh-CN/troubleshooting.md) · [Quick start](quick-start.md) · [Privacy and removal](privacy.md)

These messages are from the **1.7.0 release candidate**. **Stable 1.6.1 starts the relay by default** and has different controls. Check the installed version in Finder with Get Info.

If you see an unexpected click or command, choose **Stop all** in the menu bar. Check **Tasks** for commands still running. If you started the command-line monitor, run `./stop.sh` in its original folder as well. Check what has already changed before trying again.

## Auto-approval

Click the menu bar icon and choose **Open main window** to see the status and **Recent activity**. If you can’t see the menu bar icon, open the running app again.

| Message or symptom | What to do |
| --- | --- |
| **Accessibility required** | Choose **Request access**. Allow the installed copy of GeminiApprover under System Settings → Privacy & Security → Accessibility. After an upgrade or rebuild, check the listed copy again. Return to the app, choose **Check again** if needed, then start preview manually. |
| **Waiting for Gemini** | Choose **Open Gemini** or launch Gemini.app yourself. A browser tab won’t connect. |
| **Waiting for a chat** | Open an existing chat and leave its window open. The blank “New chat” screen can show a long list of past chats. The app waits until a chat is open, then checks again automatically. |
| **Limited access** | Read the detail below the status. Let the window finish updating. If the current chat can’t be confirmed, show Gemini’s sidebar and select the chat again. With no sidebar, current-chat checks may still work. Pause if you want to rule out any clicks. |
| **No approval button found** | Check for an enabled “Allow” or “允许” button in the current chat. The app looks for other evidence such as an approval shortcut or a matching denial button. Unknown labels and layouts may be skipped. Use preview to check after a Gemini update. |
| **Check the last click** | Pause and check the original request in Gemini. The app stops retrying an uncertain click. A recorded click only indicates that macOS accepted the action. Check whether Gemini completed it before clicking manually. |
| **Unable to start** | Read the message. If another monitor is active, pause its preview or approval, or run `./stop.sh` in the folder that started it. Only one monitor can run per user. |

**Background chats stay unchanged.** Preview never switches chats. During approval, check **Approval settings → Check background chats**. Recent input in Gemini delays switching. A background indicator means a chat needs checking. It may contain no approval request. If the switch is uncertain, open that chat yourself and run preview.

## Command relay

| Message or symptom | What to do |
| --- | --- |
| **Review pending requests** | Choose **Review queue…** and **View command** to inspect each command, working folder and timeout. To leave the relay off, cancel. **New commands only** turns the relay on and moves old requests to `skipped/` without running them. To run old requests, select only those you trust and confirm. |
| **Waiting for another instance** | Find the other copy of the app. Choose **Stop receiving** there and allow its tasks and result delivery to finish. |
| **Finishing tasks** | Choose **Tasks**. Commands that already started can finish after intake stops. Interrupt a task only if you’re prepared to check for partial results. |
| **Needs attention** or an expected result is missing | Read the error, check free disk space and verify that your account can write to `~/gemini-bridge/`. Check pending deliveries in **Tasks**. Confirm whether the command took effect before submitting anything again. |

Wait for **Listening** before sending new requests. Use a unique request ID every time. For receipt names and result codes, see the [relay guide](../../BRIDGE.en.md).

## Command-line monitor

Run `./start.sh` only when ready for real clicks. If it exits, check `gemini_v3.log` in the same folder and verify Accessibility access for the terminal that ran the script. After restoring permission, start it again manually. Pressing Control-C in `tail -f` stops watching the log. Use `./stop.sh` to stop the monitor.

When reporting a problem, include the app and Gemini versions, both interface languages, the status and the steps you tried. Remove chat names, file paths, credentials and command output from screenshots and logs before sharing.
