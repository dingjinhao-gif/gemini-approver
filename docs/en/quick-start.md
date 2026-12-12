# Preview your first approval

[Home](../../README.md) · [简体中文](../zh-CN/quick-start.md) · [Troubleshooting](troubleshooting.md) · [Privacy and removal](privacy.md)

This guide covers the **1.7.0 release candidate**. On first launch, Auto-approval is paused and Command relay is off. **Stable 1.6.1 starts the relay by default.** Check your version in Finder with Get Info before opening the app. If upgrading, let active commands finish, quit the old app from its menu bar icon and stop any command-line monitor with `./stop.sh` in its original folder.

## Open the app

1. Use a Mac running macOS 12 or later, with the Gemini desktop app installed. Open an existing chat in Gemini. A browser tab won’t work.
2. If you have a trusted 1.7.0 candidate disk image, open it and drag `GeminiApprover.app` to Applications. To make the image from this source tree, run `./build-dmg.sh` from the repository root with Xcode or Command Line Tools and Python 3 installed. The default local build uses an ad hoc signature.
3. Open GeminiApprover. Click its shield in the menu bar and choose **Open main window**.

![Menu bar controls for approvals, relay tasks and opening the main window](../screenshots/en/menubar-popover.png)

## Check what the app sees

1. In **Auto-approval**, choose **Request access**. In System Settings → Privacy & Security → Accessibility, allow GeminiApprover. On macOS 12, use System Preferences → Security & Privacy → Privacy → Accessibility. Return to the app and choose **Check again** if the prompt remains.
2. Choose **Preview only**, then **Start preview**. Preview reads the current Gemini window without clicking or switching chats.
3. When Gemini asks for approval, compare its button with the match in **Recent activity**. The button keeps its original label, such as “Allow” or “允许”. If you see no match, [check the status message](troubleshooting.md) before continuing.
4. Choose **Stop preview**. You can leave the app paused here.

Request access, then check the original Allow label in preview. These screenshots use a simulated chat.

| Request access | Preview a match |
| --- | --- |
| ![Accessibility permission](../screenshots/en/permission-guide.png) | ![Preview matched Allow with zero clicks](../screenshots/en/preview.png) |

## Enable clicks when ready

Choose **Use auto-approval** and verify the scope before choosing **Start approval**. The first run covers the current chat. The app remembers mode and scope. Only enable it for actions you are willing to allow automatically. It recognizes button labels and nearby controls and cannot judge the consequences of a request.

**Pause approval** stops further clicks. A click already sent to macOS cannot be recalled. **Approval settings → Check background chats** lets the app temporarily switch chats when you’re idle. Leave it off if you want to keep your view in place.

## Other controls

- **Command relay** is optional. Leave it off for approvals alone. Any program that can write to its inbox can submit commands to run under your account. Read [how it works](../../BRIDGE.en.md) before choosing **Enable relay…**.
- **Stop all** pauses the app’s approvals and stops new relay commands. In **Tasks**, let running commands finish or interrupt them. Closing the window leaves the app in the menu bar. Choose **Quit** to exit.
- **Command line** runs independently. With the app’s approvals and preview paused, give your terminal Accessibility access and run `./start.sh` from the source folder for the current chat. This starts real clicks. For background chats, stop first and use `./start.sh --background`. Always run `./stop.sh` in the same folder to stop it. **Stop all** and **Quit** only control the app.
