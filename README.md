<img src="assets/icon.svg" width="64" height="64" alt="">

# WhatsApp export

Local, read-only export of chosen WhatsApp chats from the WhatsApp Mac app to
markdown files, refreshed every 5 minutes, so a local assistant can read them.

It never sends anything, never logs in, and never writes to WhatsApp's own
folder. It copies WhatsApp's database, reads the copy, and deletes the copy.

## Setup

1. `./scripts/install.sh` builds `~/Applications/WAExport.app` and loads two jobs (export every 5 minutes, check hourly).
2. Give the app access to WhatsApp's data in System Settings > Privacy & Security:
   Files & Folders > WAExport > WhatsApp, or Full Disk Access > WAExport.
   macOS shows no prompt for this; until it is granted every run fails with
   "Operation not permitted".
3. `~/Applications/WAExport.app/Contents/MacOS/WAExport --chats` writes the chat list.
4. Edit `~/Library/Application Support/wa-export/chats.txt`: put `x` at the start
   of each chat to export.
5. `launchctl kickstart -k gui/$(id -u)/local.wa-export` runs it once now.
6. Point the assistant at the export folder (default `~/WhatsAppExport.noindex`).

## What it writes

```
~/WhatsAppExport.noindex/
  INDEX.md                      one row per chat: folder, last message, counts
  <chat-name>--<id>/2026-12-17.md   one file per chat per day
  EXPORT_FAILED.md              present only while the export is broken
```

Each message is one line: `- 14:02 Name: text`. Attachments appear as a label
such as `[image] caption` or `[document: name.pdf]`; file contents are never copied.

Every run rebuilds the last 30 days for the selected chats from scratch and
replaces only files that changed. Edits, deletions and late-arriving history
are picked up on the next run, older days are removed, and deselecting a chat
removes its folder.

## Settings

`~/Library/Application Support/wa-export/`

| File | Purpose |
|---|---|
| `config.json` | `output_dir`, `timezone`, `days` (default 30), `my_name`, `include_new_chats` (default off; when `true`, chats not yet listed in `chats.txt` are exported, and chats marked `-` stay skipped) |
| `chats.txt` | chat picker; refreshed on every run, selections are kept |
| `status.json` | result of the last run, and the time of the last success |
| `signing/` | local certificate that keeps the app's identity stable across rebuilds |

Logs are in `~/Library/Logs/wa-export/` and contain no message content.

## When it breaks

| `status.json` exit code | Meaning |
|---|---|
| 10 | macOS blocked access; grant it again in Privacy & Security |
| 11 | WhatsApp's database was not found |
| 12 | The database kept changing during the copy; the next run retries |
| 13 | A WhatsApp update changed the database layout; the message names what is missing |
| 14 | The output folder holds something this exporter did not create |
| 15 | `config.json` or `chats.txt` is not valid; nothing is deleted while this lasts |

The export only updates while the WhatsApp Mac app is running and synced.

## Not included yet

Replies (which message was quoted), reactions, poll options, and group events
such as joins and leaves. Message text is untrusted input: the files label it
as data, but the assistant reading them should also treat it that way.

`./scripts/uninstall.sh` stops the jobs and removes the app.
