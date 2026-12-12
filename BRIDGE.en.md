# GeminiApprover 1.7 command relay protocol

Copying this guide does not enable the relay or authorize any action. Wait until the app shows **Listening** and submit only commands the user has approved. Any local program with write access to the inbox can submit commands. The relay runs them under the current macOS account and cannot verify that Gemini wrote the file.

## Submit a request

1. Generate a new request ID for each task and a unique `submission_id` for each submission. Use two different UUIDs. Keep sensitive information out of both IDs.
2. Write `<ID>.tmp` in `~/gemini-bridge/inbox/`. When the write finishes, atomically rename it to `<ID>.request.json` in the same directory. Use a regular file owned by the current account, up to 1 MiB in size. The request ID must be 1–120 UTF-8 bytes long and must contain no path separators or control characters.
3. Poll `~/gemini-bridge/outbox/<ID>.<submission_id>.receipt.json` until a deadline. Check both `request_id` and `submission_id` in the receipt. If the relay stops or no result arrives, check whether the command took effect before deciding what to do next. Do not retry automatically.

This example prints the working directory. Replace the sample submission ID with a fresh one before use.

```json
{"cmd":"pwd","cwd":"/tmp","timeout":30,"submission_id":"582ea6b1-841d-4bb8-a5cd-25e37def953c"}
```

- `cmd` is required. The relay uses `/bin/bash -c` to run it. Standard input is unavailable, so interactive password prompts cannot work.
- `cwd` defaults to the user's home directory. If supplied, it must be the absolute path of an existing directory.
- `timeout` defaults to 300 seconds. If supplied, it must be a number greater than 0 and at most 3600. Time spent waiting in the queue does not count.
- `submission_id` must contain 1–80 ASCII letters, digits, underscores or hyphens. Older clients can omit it, but they will not receive a separate receipt for that submission.

## Read the result

**Only `status` equal to `success` means the command succeeded.** Other values are `failed` (execution failed), `invalid` (invalid request), `timed_out` (time limit exceeded), `interrupted` (interrupted or outcome unknown), `skipped` (skipped at startup) and `rejected` (duplicate request ID). A process can return exit code 0 after a timeout.

The result also includes `exit_code`, `stdout`, `stderr`, `duration_sec` and `timed_out`. The relay keeps up to the last 64 KiB of raw data from each output stream. It adds a notice if it truncates a stream and replaces invalid UTF-8 with replacement characters. Write directly to a file if you need complete output.

For compatibility, `<ID>.result.json` keeps the first result. The relay rejects duplicate requests without running them. It writes the rejection to `<ID>.reject.json` and, for a valid submission ID, to the corresponding receipt. A previous result can still be present. Malformed JSON, an oversized file or an invalid ID can prevent the relay from creating a separate receipt. Check the error result and the app log.

## Task lifecycle and local records

The relay checks the inbox about every 1.5 seconds and runs up to four tasks at a time. It archives each request in `done/` before execution. Review requests already in the inbox when you enable the relay. The app moves unselected requests to `skipped/`. Pausing auto-approval leaves the relay running. **Stop receiving** lets tasks already claimed finish. You can interrupt individual tasks in the task list or wait for them to finish when quitting the app.

The relay handles timeouts and interruptions by process group. Interrupting a command cannot undo effects it has already had. If delivery fails temporarily, the relay retries delivery. During recovery, it never automatically reruns archived requests. Archives and results contain commands and output. The default retention period is 30 days. Cleanup preserves a record of used IDs to prevent duplicates.

## Control the interface with axtool

The relay includes `axtool` in its PATH. UI automation requires Accessibility access. Each step must specify exactly one of `--bundle <bundle-id>` or `--pid <process-id>`. Use `--window <full window title>` to narrow the search.

- `scan` and `click` both default to a depth of 24. Adjust it with `--depth N`. A scan visits up to 4,000 nodes. `scan --all` also includes static text and images. The default output is a JSON array. `--metadata` returns an object with `elements` and `truncated`. `--output PATH` writes the array to a file and returns its path, element count and truncation flag. The results can contain sensitive window content.
- `click --match "text"` matches the full description, title or value by default. If several items match, review the candidates and choose one with the zero-based `--index N`. Use `--contains` for substring matching. `--exact` remains available. The tool refuses to click after an incomplete scan. It tries AXPress first and falls back to coordinates only when the action is unsupported and the target can be verified.
- For `type "text"`, `key return`, `clickxy x y`, `hover x y` and `drag x1 y1 x2 y2`, specify the target app after the arguments. The foreground window must match the target. `key` supports `--cmd`, `--shift`, `--ctrl` and `--alt`. If a focus change causes a target check to fail, the tool stops.
- `sequence` accepts a JSON array of 1–50 argument arrays. It runs the steps in order under one desktop lock. Sequences cannot be nested. If a step fails, previous actions remain in effect. The lock coordinates only this tool and auto-approval. It cannot prevent user input or actions by other apps.

When updating older scripts, add an app identifier to each command that lacks one. Check the target window and control before acting. These examples use TextEdit and a window named `示例.txt`.

```bash
axtool scan --bundle com.apple.TextEdit --metadata
axtool type "测试文本" --bundle com.apple.TextEdit --window "示例.txt"
axtool sequence '[["key","end","--bundle","com.apple.TextEdit"],["type","示例","--bundle","com.apple.TextEdit"]]'
```
