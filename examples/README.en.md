# Try the command relay in a temporary directory

[简体中文](README.md) · [Full protocol](../BRIDGE.en.md)

This example uses the project's `BridgeWatcher` to run one read-only command, `pwd`, and prints the request and receipt. All you need is a Mac with a Swift compiler. You can leave the app closed, the local relay disabled and Accessibility permissions unchanged.

Run this from the repository root.

```bash
bash examples/run.sh
```

## Check the result

The script prints the request filename and JSON, then the receipt filename and JSON. A successful run ends with `Verified pwd in a temporary directory.` and exits with code 0.

The [sample request](pwd.request.json) and [sample receipt](pwd.receipt.json) form a static pair. A request named `pwd.request.json` has request ID `pwd` and a receipt named `pwd.582ea6b1-841d-4bb8-a5cd-25e37def953c.receipt.json`. On macOS, `/tmp` usually points to `/private/tmp`, so the sample's `stdout` shows the physical path.

Each run generates two fresh UUIDs and a temporary working directory. The IDs, path and duration will vary. The program verifies the following steps.

1. Start an isolated relay in a temporary directory. The only command the example accepts is `pwd`.
2. Write `inbox/<ID>.tmp` and atomically rename it to `<ID>.request.json` in the same directory.
3. Wait up to 10 seconds for `outbox/<ID>.<submission_id>.receipt.json`. Check that both `request_id` and `submission_id` match.
4. Verify that `status` is `success`, `exit_code` is 0, `timed_out` is `false` and `stdout` matches the temporary working directory. Confirm that the relay archived the request in `done/`. Any failed check prints an error and exits with a nonzero status.

The example cleans up its temporary files on exit. It leaves `~/gemini-bridge/`, your preferences and real jobs untouched. See the [Swift source](BridgeExample.swift) for the full implementation.

## Using the relay from your own client

Use fresh IDs for each submission. Check `status` in the receipt even if the exit code is 0, because a timed-out command can still exit with code 0. If no receipt arrives, check whether the command took effect before retrying. Automatic retries can repeat work.
