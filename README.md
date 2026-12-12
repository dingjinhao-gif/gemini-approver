<p align="center"><img src="app-src/AppIcon.png" alt="" width="88"></p>

# GeminiApprover

**English** · [简体中文](README.zh-CN.md) · [Quick start](docs/en/quick-start.md) · [Troubleshooting](docs/en/troubleshooting.md)

A macOS menu bar app that finds **Allow** prompts in the Gemini desktop app. Preview matches first, then decide whether to let it click in the current chat. GeminiApprover is an independent project unaffiliated with Google.

## Choose your version

| Version | What happens when you open the app |
| --- | --- |
| [Download 1.6.1](https://github.com/dingjinhao-gif/gemini-approver/releases/tag/v1.6.1) · [Version guide](docs/releases/1.6.1.md) | **The local command relay starts automatically.** Check `~/gemini-bridge/inbox/` before launch. Pausing approval only stops clicks. |
| [1.7.0 candidate](docs/releases/1.7.0.md) · This source tree | On first launch, approval is paused and the relay is off. Preview reads the current chat without clicking or switching chats. |

The relay can run commands as **your macOS account**. Any program able to submit a valid file in the inbox can trigger execution while it is receiving. Leave it off if you only need approval.

## Try 1.7.0

You need macOS 12 or later and Gemini.app for Mac. To build locally, install Xcode or Command Line Tools with Swift 6 and Python 3. In this checkout run `./build-dmg.sh`. Open the resulting DMG and drag the app into Applications. Local builds use an ad hoc signature by default and are not notarized. [Check compatibility](docs/compatibility.md) before upgrading.

1. Open a chat in Gemini. Click the shield in the menu bar, open the main window and grant Accessibility access.
2. Select **Preview only → Start preview**. Compare the original button label in Recent activity with the prompt in Gemini.
3. If you want to allow actions automatically, stop preview and select **Use auto-approval → Start approval**. The app cannot evaluate the consequences of a request.

**Stop all** pauses clicks and stops intake in the app. Check **Tasks** for running commands. Closing the window leaves the app running. Quit from the menu bar. If you started a separate command-line monitor, run `./stop.sh` in its checkout.

| Light | Dark |
| --- | --- |
| ![Monitoring the current chat with the relay off](docs/screenshots/en/main-light.png) | ![The same controls in dark mode](docs/screenshots/en/main-dark.png) |

Screenshots show the native app with simulated activity. [See the menu bar and permission steps](docs/en/quick-start.md).

## Guides

- [Privacy, stored files and uninstalling](docs/en/privacy.md) · [Controls and CLI](docs/en/reference.md)
- [Command relay protocol](BRIDGE.en.md) · [Try a local example in a temporary directory](examples/README.en.md)
- [Contributing](CONTRIBUTING.md) · [Report a security issue privately](SECURITY.md) · [Architecture](docs/architecture.md) · [Translations](docs/internationalization.md)
- [Changelog](CHANGELOG.md) · [Release checklist](docs/releasing.md) · [MIT license](LICENSE)
