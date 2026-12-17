// Copies WhatsApp's SQLite stores to a private folder, read-only.
//
// This is the only code that touches WhatsApp's container. It never opens the
// live databases with SQLite (which would write their -shm file); it only
// copies bytes, then the rest of the program works on the copy.

import Darwin
import Foundation

struct Failure: Error {
    /// 10 access denied by macOS privacy controls, 11 source missing,
    /// 12 source kept changing, 13 schema changed, 14 unsafe output folder,
    /// 15 bad config, 1 anything else.
    let code: Int32
    let stage: String
    let message: String
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let container = home + "/Library/Group Containers/group.net.whatsapp.WhatsApp.shared"
    static let workDir = home + "/Library/Application Support/wa-export"
    static let snapshotDir = workDir + "/snapshot"
    static let statusPath = workDir + "/status.json"
    static let configPath = workDir + "/config.json"
    static let chatsPath = workDir + "/chats.txt"
    static let lockPath = workDir + "/lock"
}

enum Snapshot {
    // The main database is required. The others improve name resolution.
    static let required = ["ChatStorage.sqlite"]
    static let optional = ["ContactsV2.sqlite", "LID.sqlite"]
    static let maxAttempts = 4

    private struct Signature: Equatable {
        let size: Int64
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
        let inode: UInt64
    }

    private static func errnoFailure(_ stage: String, _ path: String) -> Failure {
        let e = errno
        let name = (path as NSString).lastPathComponent
        // EPERM is how a privacy (TCC) denial surfaces; EACCES is plain file permissions.
        let code: Int32 = e == EPERM ? 10 : (e == ENOENT ? 11 : 1)
        return Failure(code: code, stage: stage, message: "\(name): \(String(cString: strerror(e)))")
    }

    /// nil means the file does not exist.
    private static func signature(_ path: String) throws -> Signature? {
        var st = stat()
        if stat(path, &st) != 0 {
            if errno == ENOENT { return nil }
            throw errnoFailure("snapshot", path)
        }
        return Signature(size: Int64(st.st_size), mtimeSec: st.st_mtimespec.tv_sec,
                         mtimeNsec: st.st_mtimespec.tv_nsec, ctimeSec: st.st_ctimespec.tv_sec,
                         ctimeNsec: st.st_ctimespec.tv_nsec, inode: UInt64(st.st_ino))
    }

    private static func copyOne(_ src: String, _ dst: String) throws {
        // COPYFILE_CLONE makes an APFS clone when it can (milliseconds, no
        // data copied) and falls back to a normal copy. The source is only read.
        if copyfile(src, dst, nil, copyfile_flags_t(COPYFILE_CLONE | COPYFILE_DATA)) != 0 {
            throw errnoFailure("snapshot", src)
        }
        chmod(dst, 0o600)
    }

    /// Copies one database and its write-ahead log. Returns false if either
    /// source file changed while copying, so the pair may not match.
    private static func copyStore(_ name: String, into dir: String) throws -> Bool {
        let db = Paths.container + "/" + name
        let wal = db + "-wal"
        guard let dbBefore = try signature(db) else {
            throw Failure(code: 11, stage: "snapshot", message: "\(name): not found")
        }
        let walBefore = try signature(wal)

        // File times can miss a write that lands within one clock tick. The
        // database header holds a change counter and the log header holds
        // salts that change whenever the log is restarted, so both headers
        // are read before copying and must still match afterwards.
        guard let dbHeader = header(db, 100) else { return false }
        var walHeader: Data?
        if let w = walBefore, w.size >= 32 {
            guard let h = header(wal, 32) else { return false }
            walHeader = h
        }

        do {
            try copyOne(db, dir + "/" + name)
            if walBefore != nil { try copyOne(wal, dir + "/" + name + "-wal") }
        } catch let f as Failure where f.code == 11 {
            return false // WhatsApp removed or replaced a file mid-copy; try again
        }
        // The -shm file is deliberately not copied: SQLite rebuilds it from
        // the log, and a stale one can hide the log's contents.

        guard try signature(db) == dbBefore, try signature(wal) == walBefore else { return false }
        guard try signature(dir + "/" + name)?.size == dbBefore.size,
              header(db, 100) == dbHeader, header(dir + "/" + name, 100) == dbHeader else { return false }
        if let w = walBefore {
            guard try signature(dir + "/" + name + "-wal")?.size == w.size else { return false }
            if let h = walHeader {
                guard header(wal, 32) == h, header(dir + "/" + name + "-wal", 32) == h else { return false }
            }
        }
        return true
    }

    /// The first bytes of a file, or nil if it cannot be read in full.
    private static func header(_ path: String, _ length: Int) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: length), data.count == length else { return nil }
        return data
    }

    private static func snapshotStore(_ name: String, into dir: String) throws {
        func discard() {
            unlink(dir + "/" + name)
            unlink(dir + "/" + name + "-wal")
        }
        for attempt in 1...maxAttempts {
            do {
                if try copyStore(name, into: dir) { return }
            } catch {
                discard()
                throw error
            }
            discard()
            usleep(useconds_t(200_000 * attempt))
        }
        throw Failure(code: 12, stage: "snapshot",
                      message: "\(name): changed during all \(maxAttempts) copy attempts")
    }

    /// Removes snapshots left behind by a run that was killed.
    static func removeLeftovers() {
        let fm = FileManager.default
        for item in (try? fm.contentsOfDirectory(atPath: Paths.workDir)) ?? []
        where item == "snapshot" || item.hasPrefix("snapshot.tmp-") {
            try? fm.removeItem(atPath: Paths.workDir + "/" + item)
        }
    }

    /// Returns the folder holding the copies. The caller deletes it when done.
    static func take() throws -> String {
        let fm = FileManager.default
        removeLeftovers()

        // Preflight: fail with a clear reason before copying anything.
        let fd = open(Paths.container + "/" + required[0], O_RDONLY)
        if fd < 0 { throw errnoFailure("snapshot", required[0]) }
        close(fd)

        let staging = Paths.workDir + "/snapshot.tmp-\(getpid())"
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        do {
            for name in required { try snapshotStore(name, into: staging) }
            for name in optional {
                do {
                    try snapshotStore(name, into: staging)
                } catch let f as Failure where f.code == 11 {
                    continue // not present on this WhatsApp version
                }
            }
            try fm.moveItem(atPath: staging, toPath: Paths.snapshotDir)
        } catch {
            try? fm.removeItem(atPath: staging)
            throw error
        }
        return Paths.snapshotDir
    }
}
