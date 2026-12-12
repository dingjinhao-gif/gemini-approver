# Controls, relay jobs and the command line

[Home](../../README.md) · [简体中文](../zh-CN/reference.md) · [Quick start](quick-start.md) · [Troubleshooting](troubleshooting.md)

These controls apply to the 1.7.0 candidate. For the older app see [version 1.6.1](../releases/1.6.1.md).

## Approval controls

- **Pausing** means the previous check is finishing. Wait for the start button to return before restarting.
- **Session clicks** counts clicks accepted by macOS. Check Gemini to see whether an action actually finished.
- **Check the last click** means the outcome is uncertain. The monitor holds off while the same request remains. Pause and check the original prompt before acting manually.
- **Check background chats** lets the app briefly switch chats when you’re idle. It checks the destination before clicking and tries to return to the original chat. A manual switch or an ambiguous selection can interrupt the check.
- Settings show timing and scan counts after the first check. The option to keep the display awake applies while monitoring. Locking the screen or closing the laptop lid can still interrupt automation.

## Relay tasks

Only enable this feature if you trust every program with access to the inbox. The [protocol](../../BRIDGE.en.md) explains the file format and how to interpret results. [Try a temporary example](../../examples/README.en.md) first.

1. Choose **Enable relay…** and inspect pending requests with **View command**. Check the command, working folder and timeout. **New commands only** moves the backlog to `skipped/` without running it. If you select specific requests, all others will be skipped. Canceling review leaves intake off and preserves your previous startup preference.
2. Wait for intake to start before submitting new files. The relay can run up to four commands concurrently. Use a fresh ID for every submission. **Tasks** shows queued work, active jobs and pending deliveries.
3. **Stop receiving** also turns off **Start relay on launch**. Active commands can finish. Interrupt an individual job in **Tasks** if needed. Check its effects before resubmitting anything. Completed actions cannot be undone by stopping the job.
4. Results go to `outbox/`. Delivery failures are retried. See [privacy and data retention](privacy.md) before sharing or removing any records.

### Desktop actions

The app bundles `axtool`. The DMG build also generates `bin/axtool` for use from a terminal. Its `scan` output can contain private text. A text `click` defaults to an exact match and requires a unique target. Specify `--bundle` or `--pid` for `type`, `key`, `drag`, `clickxy` and `hover`. A `sequence` shares a desktop lock with approvals. A failed step leaves earlier actions in effect.

## Command-line monitor

The CLI **sends real clicks**. Pause the app’s preview or approval first. Both use the same per-user lock. Grant Accessibility to the terminal only if you intend to use it. From the repository root, run `./start.sh` for the current chat. The script builds the monitor if needed. Check `gemini_v3.log` with `tail -f gemini_v3.log`. Control-C only closes the log viewer.

Run `./stop.sh` in the same checkout to stop the monitor. To include background chats, stop it first and run `./start.sh --background`. Permission loss stops the monitor and requires a manual restart. Unexpected crashes trigger up to three retries after 1, 2 and 4 seconds. The monitor exits if it loses its supervisor.
