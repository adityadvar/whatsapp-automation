// WAExport: local, read-only WhatsApp export for the Mac app.
//
//   WAExport            snapshot WhatsApp's database, refresh the export folder
//   WAExport --chats    only refresh the chat picker (chats.txt)
//   WAExport --check    report a problem if no export has succeeded recently
//
// Nothing is sent anywhere and nothing is written to WhatsApp's own folder.

import Darwin
import Foundation

let iso = ISO8601DateFormatter()
let staleAfter: TimeInterval = 3 * 3600

func warn(_ message: String) {
    FileHandle.standardError.write(Data("wa-export: \(message)\n".utf8))
}

// MARK: Status

func readStatus() -> [String: Any] {
    guard let data = FileManager.default.contents(atPath: Paths.statusPath),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return obj
}

func writeStatus(_ fields: [String: Any]) {
    var out = fields
    out["time"] = iso.string(from: Date())
    do {
        let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
        try writeAtomically(Paths.statusPath, data)
    } catch {
        warn("could not write status.json")
    }
}

func notify(_ message: String) {
    // Best effort: macOS may not show notifications from a background job.
    // The text is passed as an argument, never spliced into the script.
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "on run argv", "-e",
                   "display notification (item 1 of argv) with title \"WhatsApp export\"",
                   "-e", "end run", "--", message]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    if (try? p.run()) != nil { p.waitUntilExit() }
}

func advice(for code: Int32) -> String {
    switch code {
    case 10: return "macOS blocked access to WhatsApp's data. In System Settings > Privacy & Security, allow WAExport under Files & Folders (WhatsApp) or Full Disk Access."
    case 11: return "WhatsApp's database was not found. Check that the WhatsApp Mac app is installed and has been opened."
    case 12: return "WhatsApp's database kept changing while it was copied. The next run will try again."
    case 13: return "A WhatsApp update changed its database layout. The exporter needs updating before it can continue."
    case 14: return "The output folder contains something this exporter did not create. Choose an empty folder in config.json."
    case 15: return "config.json or chats.txt is not valid."
    default: return "Unexpected error. See ~/Library/Logs/wa-export/err.log."
    }
}

/// Leaves a note where the reader of the export will see it. Contains no
/// message content, names or chat ids.
func markFailed(outputDir: String?, reason: String, since: String?) {
    guard let dir = outputDir, fileKind(dir + "/.wa-export") == .regular else { return }
    let text = """
        # WhatsApp export is not updating

        \(reason)

        last successful export: \(since ?? "never")
        checked: \(iso.string(from: Date()))

        The files in this folder may be out of date.

        """
    do {
        try writeAtomically(dir + "/EXPORT_FAILED.md", Data(text.utf8))
    } catch {
        warn("could not write EXPORT_FAILED.md")
    }
}

/// Takes the single-run lock. Returns nil if another run holds it.
func takeLock() throws -> Int32? {
    let fd = open(Paths.lockPath, O_CREAT | O_RDWR, 0o600)
    if fd < 0 {
        throw Failure(code: 1, stage: "lock", message: "cannot open the lock file: \(String(cString: strerror(errno)))")
    }
    if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
    let e = errno
    close(fd)
    if e == EWOULDBLOCK { return nil }
    throw Failure(code: 1, stage: "lock", message: "cannot lock: \(String(cString: strerror(e)))")
}

// MARK: Chat picker

/// chats.txt lists every chat; an x in the first column selects it for export.
/// A missing file means nothing is selected yet. A file that exists but cannot
/// be read is an error: treating it as "nothing selected" would delete the export.
func selectedChats() throws -> (selected: Set<String>, listed: Set<String>) {
    if fileKind(Paths.chatsPath) == .missing { return ([], []) }
    guard let data = FileManager.default.contents(atPath: Paths.chatsPath),
          let text = String(data: data, encoding: .utf8) else {
        throw Failure(code: 15, stage: "config", message: "chats.txt cannot be read as text")
    }
    var out = Set<String>()
    var listed = Set<String>()
    var chatLines = 0
    for raw in text.split(whereSeparator: \.isNewline) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        let parts = line.components(separatedBy: " | ")
        guard parts.count >= 2 else {
            throw Failure(code: 15, stage: "config", message: "chats.txt has a line that is not in the expected format")
        }
        chatLines += 1
        listed.insert(parts[parts.count - 1].trimmingCharacters(in: .whitespaces))
        if parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "x" {
            out.insert(parts[parts.count - 1].trimmingCharacters(in: .whitespaces))
        }
    }
    if chatLines == 0 {
        throw Failure(code: 15, stage: "config", message: "chats.txt has no chat lines; delete it to start again")
    }
    return (out, listed)
}

func refreshChatPicker(_ exporter: Exporter, selected: Set<String>) throws {
    let activity = try exporter.activity()
    let chats = try exporter.loadChats().sorted {
        let a = activity[$0.pk]?.count ?? 0, b = activity[$1.pk]?.count ?? 0
        return a != b ? a > b : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
    }
    var text = """
        # WhatsApp chats. Put x at the start of a line to export that chat; - means skip.
        # Busiest chats in the last \(exporter.config.days) days come first. New chats are added as \(exporter.config.include_new_chats == true ? "exported" : "skipped").
        # Columns: export | name | type | messages in window (approximate) | last message | chat id

        """
    for chat in chats {
        let a = activity[chat.pk]
        let mark = selected.contains(chat.jid) ? "x" : "-"
        let name = exporter.safeName(chat.name).replacingOccurrences(of: "|", with: "/")
        let last = a.map { exporter.dayFormat.string(from: $0.last) } ?? "none"
        text += "\(mark) | \(name) | \(chat.isGroup ? "group" : "direct") | \(a?.count ?? 0) | \(last) | \(chat.jid)\n"
    }
    try writeAtomically(Paths.chatsPath, Data(text.utf8))
}

// MARK: Commands

func runExport(chatsOnly: Bool) -> Int32 {
    let previous = readStatus()
    let lastSuccess = previous["last_success"] as? String
    // Remembered from the last good run so a failure can still be flagged in
    // the export folder when the config itself is what broke.
    var outputDir = previous["output_dir"] as? String
    do {
        try FileManager.default.createDirectory(atPath: Paths.workDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard let lock = try takeLock() else {
            warn("another run is in progress")
            return 0
        }
        defer { close(lock) }

        let config = try Config.loadOrCreate()
        outputDir = config.outputPath
        // Read once, before anything is rewritten, and used for the whole run.
        let picked = try selectedChats()

        let started = Date()
        let snapshot = try Snapshot.take()
        // The snapshot holds every chat, so it is deleted as soon as the run ends.
        defer { Snapshot.removeLeftovers() }

        let exporter = try Exporter(snapshotDir: snapshot, config: config)
        var selected = picked.selected
        if config.include_new_chats == true {
            for chat in try exporter.loadChats() where !picked.listed.contains(chat.jid) {
                selected.insert(chat.jid)
            }
        }
        try refreshChatPicker(exporter, selected: selected)
        if chatsOnly {
            print("chat picker updated: \(Paths.chatsPath)")
            return 0
        }

        let result = try exporter.run(selected: selected)
        writeStatus([
            "ok": true,
            "last_success": iso.string(from: Date()),
            "output_dir": config.outputPath,
            "seconds": (Date().timeIntervalSince(started) * 10).rounded() / 10,
            "chats_selected": result.chatsSelected,
            "chats_with_messages": result.chatsWithMessages,
            "messages": result.messages,
            "files_written": result.filesWritten,
            "files_unchanged": result.filesUnchanged,
            "files_removed": result.filesRemoved,
            "newest_message": result.newestMessage.map(iso.string) ?? NSNull(),
        ])
        print("ok: \(result.chatsWithMessages) chats, \(result.messages) messages, \(result.filesWritten) files written, \(result.filesUnchanged) unchanged, \(result.filesRemoved) removed")
        return 0
    } catch {
        let f = (error as? Failure) ?? Failure(code: 1, stage: "other", message: "\(error)")
        warn("\(f.stage): \(f.message)")
        // Refreshing the picker by hand is not an export, so it does not
        // change the export's recorded state.
        if chatsOnly { return f.code }
        writeStatus([
            "ok": false, "stage": f.stage, "error": f.message, "exit_code": Int(f.code),
            "advice": advice(for: f.code), "last_success": lastSuccess ?? NSNull(),
            "output_dir": outputDir ?? NSNull(),
        ])
        markFailed(outputDir: outputDir, reason: advice(for: f.code), since: lastSuccess)
        // Notify once when it breaks, not on every retry.
        if previous["ok"] as? Bool != false { notify(advice(for: f.code)) }
        return f.code
    }
}

/// Run on its own schedule so that a job that never starts is still noticed.
func runCheck() -> Int32 {
    // Wait out a running export so this never reads a half-updated state.
    let lock = try? takeLock()
    if lock == nil { return 0 }
    defer { if let fd = lock ?? nil { close(fd) } }

    var status = readStatus()
    let last = (status["last_success"] as? String).flatMap(iso.date)
    if let last, Date().timeIntervalSince(last) < staleAfter {
        print("ok: last export \(iso.string(from: last))")
        return 0
    }
    let reason = "No export has succeeded in the last \(Int(staleAfter / 3600)) hours. "
        + ((status["ok"] as? Bool == false ? status["advice"] as? String : nil)
            ?? "The export job may not be running; check Login Items & Extensions in System Settings.")
    let outputDir = (status["output_dir"] as? String) ?? (try? Config.loadOrCreate())?.outputPath
    markFailed(outputDir: outputDir, reason: reason, since: status["last_success"] as? String)
    warn(reason)
    // One notification per outage: the marker is tied to the last success.
    let outage = (status["last_success"] as? String) ?? "never"
    if status["stale_notified_for"] as? String != outage {
        notify(reason)
        status["stale_notified_for"] = outage
        writeStatus(status)
    }
    return 2
}

umask(0o077)
let args = CommandLine.arguments.dropFirst()
if args.contains("--check") {
    exit(runCheck())
} else {
    exit(runExport(chatsOnly: args.contains("--chats")))
}
