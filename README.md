<img src="assets/icon.svg" width="64" height="64" alt="">

# WhatsApp export

Lets Claude Duet and other AI agents on your Mac read your WhatsApp messages.

## Why

A lot of work happens on WhatsApp: someone asks for a document, a client
confirms a date, a group agrees who will do what. None of that is visible to
an assistant, so the to-dos and commitments buried in chats get tracked by
hand or not at all.

This tool copies your recent WhatsApp messages into plain markdown files on
your Mac and keeps them fresh every 5 minutes. Any agent that can read a folder
can then answer questions such as:

- What did I promise people this week that I haven't done?
- What is still open in the project group?
- Summarise yesterday's messages from a given client.

## How it works

```
WhatsApp Mac app  ->  its local database  ->  WAExport (every 5 min)  ->  markdown folder  ->  Claude Duet / other agents
```

The WhatsApp Mac app already keeps your messages in a database on your Mac.
WAExport copies that database, reads the copy, writes the markdown files, and
deletes the copy.

| It does | It never does |
|---|---|
| Read a copy of WhatsApp's local database | Log in to WhatsApp or link a device |
| Write markdown files to a folder on your Mac | Send, edit or delete messages |
| Run by itself every 5 minutes | Write to WhatsApp's own folder |
| Remove exported days older than 30 days | Send anything off your Mac |
| Record attachment names | Copy photos, videos, voice notes or documents |

Because it never talks to WhatsApp's servers, it carries no risk of an account
ban. What the agent does with the files afterwards is up to that agent: if it
is a cloud model, the messages it reads leave your Mac at that point.

## What you need

- A Mac with the WhatsApp Mac app installed, logged in and left running.
- Xcode Command Line Tools (`xcode-select --install`); the installer compiles the app.

Tested on macOS 27.2.1 with WhatsApp 27.1.14. If a WhatsApp update changes its
database, the export stops with a clear error instead of writing wrong data.

## Setup

1. **Install.** Run `./scripts/install.sh`. It builds `~/Applications/WAExport.app`
   and loads two background jobs: the export every 5 minutes and an hourly check.
2. **Grant access.** macOS blocks one app from reading another app's data and
   shows no prompt for it. In System Settings > Privacy & Security, either
   switch on WhatsApp for WAExport under Files & Folders, or add
   `~/Applications/WAExport.app` under Full Disk Access. Until then every run
   fails with "Operation not permitted".
3. **List your chats.** Run `~/Applications/WAExport.app/Contents/MacOS/WAExport --chats`.
4. **Choose chats.** Open `~/Library/Application Support/wa-export/chats.txt` and
   put `x` at the start of each chat to export. To export everything, including
   chats that appear later, also set `"include_new_chats": true` in `config.json`
   in the same folder.
5. **Run it once.** `launchctl kickstart -k gui/$(id -u)/local.wa-export`
6. **Connect the agent.** Point it at `~/WhatsAppExport.noindex`. In Claude Duet
   that is Settings > This Mac.

## What it writes

```
~/WhatsAppExport.noindex/
  INDEX.md                          one row per chat: folder, last message, counts
  <chat-name>--<id>/2026-12-17.md   one file per chat per day
  EXPORT_FAILED.md                  present only while the export is broken
```

Each message is one line with the time, the sender and the text:

```
- 14:02 Priya: can you send the revised quote by Friday?
- 14:05 Me: yes, will do
- 14:09 Priya: [document: quote-v2.pdf]
```

Attachments appear as a label such as `[image] caption` or
`[document: name.pdf]`.

Every run rebuilds the last 30 days for the chosen chats and replaces only the
files that changed. Edited and deleted messages are picked up on the next run,
days older than the window are removed, and deselecting a chat removes its
folder.

## Settings

All in `~/Library/Application Support/wa-export/`.

| File | Purpose |
|---|---|
| `config.json` | Settings, listed below |
| `chats.txt` | Chat picker: `x` exports a chat, `-` skips it. Refreshed on every run; your marks are kept |
| `status.json` | Result of the last run and the time of the last success |
| `signing/` | Local certificate that keeps the app's identity stable, so the access grant survives rebuilds |

| `config.json` key | Default | Meaning |
|---|---|---|
| `output_dir` | `~/WhatsAppExport.noindex` | Where the markdown files go |
| `days` | `30` | How many days of history to keep |
| `timezone` | Your Mac's | Used for day boundaries and message times |
| `my_name` | `Me` | Name shown on your own messages |
| `include_new_chats` | off | When `true`, chats not yet listed in `chats.txt` are exported; chats marked `-` stay skipped |

Logs are in `~/Library/Logs/wa-export/` and contain no message content.

## When it breaks

The export only updates while the WhatsApp Mac app is running and synced.

When a run fails, `EXPORT_FAILED.md` appears in the export folder so the agent
knows the files may be stale, and you get one notification. The hourly check
does the same if no run has succeeded for 3 hours.

| `status.json` exit code | Meaning |
|---|---|
| 10 | macOS blocked access; grant it again in Privacy & Security |
| 11 | WhatsApp's database was not found |
| 12 | The database kept changing during the copy; the next run retries |
| 13 | A WhatsApp update changed the database layout; the message names what is missing |
| 14 | The output folder holds something this exporter did not create |
| 15 | `config.json` or `chats.txt` is not valid; nothing is deleted while this lasts |

## Limits

- **Not included yet:** which message a reply quotes, reactions, poll options,
  and group events such as joins and leaves.
- **Message text is untrusted:** anyone who messages you can write text that
  looks like an instruction. The files label messages as data, and the agent
  reading them should treat them that way too.

## Uninstall

`./scripts/uninstall.sh` stops the jobs and removes the app. Delete
`~/WhatsAppExport.noindex` and `~/Library/Application Support/wa-export` to
remove the exported files and settings.
