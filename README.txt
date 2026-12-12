GeminiApprover 1.7.0 User Guide
===============================

Installation

Drag GeminiApprover.app to Applications and open it from there.
Before upgrading, check running tasks and quit the old app from the menu bar.
Older versions may be named “Gemini批准助手”. If you used the command-line
monitor, run ./stop.sh in the original repository.
If macOS reports a damaged app or an unknown source, verify where the app
came from. Rebuild from trusted source code if necessary.

First use

1. Open a conversation in Gemini.app. On first launch, GeminiApprover leaves
   auto-approval paused and the command relay off.
2. Click the shield in the menu bar and choose “Request access”. In System
   Settings, open Privacy & Security > Accessibility and allow GeminiApprover.
   Return to the app and click “Check again”.
3. Choose “Preview only” and click “Start preview”. Preview shows matches
   without clicking buttons or switching conversations.
4. Check the matches, click “Stop preview”, choose “Use auto-approval”,
   then click “Start approval”. By default, only the current conversation
   is monitored. To include others, enable background switching in
   “Approval settings”.

The app uses Accessibility labels and window context to find Allow buttons.
It cannot judge whether a request matches your intentions. Enable approval
only in conversations where you want to allow actions automatically.
If you see “Check the last click”, check the original request in Gemini.
“Pause approval” prevents future clicks. It cannot undo clicks already sent.

Command relay

Leave the relay off if you only need auto-approval. The relay runs commands
under your macOS account. Any program that can submit a valid request to
~/gemini-bridge/inbox/ can trigger execution. Commands can change files,
access the network or control other apps. The relay does not ask for
confirmation before each command.

Choose “Enable relay…” and review any queued requests. The default option,
“New commands only”, moves old requests to skipped/ without executing them.
Use “View command” to check the directory, timeout and command text.
Select only the queued requests you want to run.
Choose “Start relay on launch” to receive commands when the app opens.
Use “View guide” for submission instructions and “Tasks” to check
running and queued tasks. Commands and output are stored in ~/gemini-bridge/
and may contain sensitive information.

How to stop

“Pause approval” affects only automatic clicks. “Stop receiving” stops the
relay from taking new commands. “Stop all” does both. You can wait for
commands already in progress to finish or interrupt them individually.
Interrupting a command cannot undo completed actions. Closing the main
window leaves the app running. Use the menu bar panel to quit.
