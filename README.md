# Shortcut Ledger

A searchable local log for Apple Shortcuts on iPhone, iOS 26 or later. Add **Log Note**, **Log Warning** or **Log Error** to a shortcut. Supply a fixed name and a message. Open Shortcut Ledger to see the record. There is no automatic access to other shortcuts.

Use **Begin Run** and **Finish Run** when you need to group events or spot runs that never finished. The app uses SQLite, with no third-party packages or network service.

## Inspect a problem

Open **Explore a sample run** from the empty log. The example is in memory and never touches your database. Search for `Drive 503`, select Error and tap the event to inspect the complete retry sequence. Tap **Exit sample** to return to your log.

- The live display checks for commits every two seconds while active. Pause to read without new rows moving the list. Logging continues while paused. Pull down for an explicit refresh.
- Select a shortcut and severity, or search by multiple words, timestamp or run ID. **Missing finish** includes the full history of the overdue runs. A late Finish clears the flag.
- **Events** shows matches newest first. Open a row to read the entire run in chronological order, with duration and counts. **Runs** shows one summary per matching run and excludes standalone events.
- Long-press to copy one local event for two minutes or filter by shortcut. In the details view, Share sends the visible event or run text to your chosen destination. JSON export includes exactly the matched events in Events view or all rows in matching runs in Runs view.
- Swipe to delete a standalone entry or a whole run. Removing an active run invalidates its token. Confirm only when the caller has stopped.

## Reproduce on a Mac

With a recent Xcode selected, open a terminal in this directory. These tests use fresh temporary databases and delete them at exit. The harness terminates only its own disposable test writer.

```sh
bash Scripts/test.sh
xcodebuild -project ShortcutLedger.xcodeproj -scheme ShortcutLedger \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/ShortcutLedgerDerived CODE_SIGNING_ALLOWED=NO build
```

To try the UI, open ShortcutLedger.xcodeproj in Xcode 26 or newer and choose an iPhone simulator. Run the app. Confirm the five actions appear in Shortcuts on a supported environment before considering a device pilot. The simulator cannot establish lock-screen behavior. No signed app or importable shortcut is included.

## Synthetic shortcut recipe

Create a disposable shortcut called **Drive demo**. Do not connect to Drive or use any real files. Use literal text for the shortcut name. On later actions, tap the source field and select the magic variable from **Begin Run**. Reuse that specific output throughout, even after other actions produce output.

1. **Begin Run** with name Drive demo. The output is a unique text token.
2. **Log Note** with message Starting fake upload and the Begin Run output as source.
3. Use **Number** with value 503. In **If** Number is 503, insert **Log Warning** with message Simulated 503, retrying. Insert **Log Error** with message Simulated 503, retry failed. Use the same token for both. This represents a retry that also failed.
4. After **End If**, use **Finish Run** with the token. Finish means execution reached the end. It preserves the error. Refresh the viewer, search 503, select Error, then tap the event to inspect the full run.
5. For interruption, duplicate the fixture and insert **Stop This Shortcut** after step 2. Reload after 15 minutes. Only the Begin entry should say Missing finish. The last note tells you what the shortcut was attempting. There is no automatic error message.

For one standalone entry, skip Begin and Finish. Use **Log Error** with message Upload returned 503 and source Drive demo. A bare name creates an ungrouped record. Names are user-supplied labels and may drift after a rename. The prefix run: is reserved. Connect downstream data explicitly if inserting a log action would change implicit action inputs.

## Evidence and limits

- **Test coverage.** The tests compile the actual Storage/Ledger.swift, exercise the fake failure, kill a test process after committed writes and reopen at simulated ages, check a late Finish, race eight writer processes, force lock contention, check retention and read an exported snapshot. No service was contacted. The test display abbreviates one random token as A.
- **Apple documents** [actions and parameters](https://developer.apple.com/documentation/appintents/appintent), [returning values](https://developer.apple.com/documentation/appintents/returning-results-and-dialogues-from-an-app-intent) and [intent context](https://developer.apple.com/documentation/appintents/intentsystemcontext). There is no documented public context field for the enclosing shortcut name or ID and no general observer for failures in other actions. [If and Stop](https://support.apple.com/guide/shortcuts/apda9578f70f/ios) work when control returns. A throwing action may prevent the logger from running. A run that never reaches Begin is invisible. The optional [x-error and x-cancel callbacks](https://support.apple.com/guide/shortcuts/apdcd7f20a6f/ios) apply when an app explicitly launches a shortcut through that URL mechanism. No callback handler is installed here.
- **Locked operation is conditional.** [Background mode](https://developer.apple.com/documentation/appintents/appintent/supportedmodes) and [alwaysAllowed](https://developer.apple.com/documentation/appintents/intentauthenticationpolicy/alwaysallowed) permit noninteractive use of these intents. The store requests [protection until first unlock](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication). After restart, unlock once first. Subsequent locking leaves this protection class accessible. This trades some confidentiality for background availability. A trigger, a prompt, an app lock or another action may still block execution.
- **Device acceptance test** on a test device. Run a synthetic shortcut once unlocked and resolve permissions. Verify action titles and that no prompts occur with all parameters bound. Compare an unattended, locked run after first unlock with an unlocked control, including cold launch. Inspect protection of both database and transient journal. Check the pre-first-unlock case without assuming delivery. Test two overlapping runs of the same name and confirm distinct IDs. Check filtered export, clear and age pruning.
- **Concurrency and durability.** One actor serializes app calls. Each operation uses an independent SQLite connection, [BEGIN IMMEDIATE](https://www.sqlite.org/lang_transaction.html), a 2.5-second busy timeout, bound values and [synchronous EXTRA](https://www.sqlite.org/pragma.html#pragma_synchronous). The default rollback journal avoids a shared text file. Entries sort newest first by timestamp then local sequence. Readout loads the retained window in memory. This is for personal volumes. A busy timeout, full disk, invalid input or expired run throws to Shortcuts and can interrupt the caller. Validate this failure policy before using on critical paths. Retried actions can duplicate messages.
- **Overdue** means at least 15 minutes since Begin without a matching Finish at the last refresh. It can also mean a long wait, cancellation, missing instrumentation or a failed logging action. No background watchdog, push or diagnosis. A late Finish clears the flag. The clock is local wall time. Adjust Ledger.grace for longer tasks.
- **Privacy.** Local Application Support. The app requests backup exclusion, offers manual clear and prunes entries older than 14 days on the next successful read or write. No scheduled deletion or guarantee of forensic erasure. Runs older than retention can lose their Begin. Labels are limited to 160 UTF-8 bytes and messages to 1,024. Some URL and credential patterns are suppressed. Never pass real tokens, email bodies, file contents or raw server errors. The filter is incomplete. Export writes the selected events or complete matching runs as plaintext JSON to the destination you choose. Copies have their own retention. No read, clear or export intents are exposed.

## Mac path

Use a manually transferred JSON snapshot today. The helper prints matching entries oldest first. It reads the exported flag as of the snapshot, since filtered exports may omit Finish rows.

```sh
swiftc Storage/Ledger.swift Mac/ReadExport.swift -lsqlite3 -o /tmp/read-log
/tmp/read-log ShortcutLog.json 503
```

For native Mac actions, reuse the SwiftUI, App Intents and storage sources in a sandboxed macOS 26 target and test discovery separately. Each device would initially have its own log. For a later unified view, sync immutable events with stable event UUIDs and retention rules, never a live SQLite file. No automatic cross-device sync is implemented.
