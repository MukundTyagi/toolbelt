import Foundation
import SQLite3

/// The launcher's small local database (usage/frecency, aliases, favorites,
/// per-command hotkeys, calculator history). A thin wrapper over the system
/// SQLite; every call runs on one serial queue, so it's safe from any thread.
final class LauncherStore: @unchecked Sendable {
    static let shared = LauncherStore(url: LauncherStore.defaultURL)

    static var defaultURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Toolbelt", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("launcher.sqlite")
    }

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "toolbelt.launcher.store")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// `url == nil` opens an in-memory database (tests).
    init(url: URL?) {
        let path = url?.path ?? ":memory:"
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            sqlite3_close(db)
            db = nil
            sqlite3_open(":memory:", &db)   // never leave the launcher without a store
        }
        exec("PRAGMA journal_mode=WAL")
        exec("""
        CREATE TABLE IF NOT EXISTS usage(id TEXT PRIMARY KEY, count INTEGER NOT NULL, last REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS aliases(id TEXT PRIMARY KEY, alias TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS favorites(id TEXT PRIMARY KEY, ord REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS hotkeys(id TEXT PRIMARY KEY, keycode INTEGER NOT NULL, mods INTEGER NOT NULL, display TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS calc_history(rowid INTEGER PRIMARY KEY, input TEXT NOT NULL, output TEXT NOT NULL, ts REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS clipboard(id INTEGER PRIMARY KEY, kind TEXT NOT NULL, text TEXT NOT NULL, title TEXT,
            app TEXT, app_name TEXT, ts REAL NOT NULL, first_ts REAL NOT NULL, pinned INTEGER NOT NULL DEFAULT 0,
            copies INTEGER NOT NULL DEFAULT 1, hash TEXT NOT NULL UNIQUE, folder TEXT, size INTEGER NOT NULL DEFAULT 0,
            ocr TEXT, meta TEXT);
        CREATE INDEX IF NOT EXISTS clipboard_ts ON clipboard(ts);
        CREATE TABLE IF NOT EXISTS snippets(id INTEGER PRIMARY KEY, name TEXT NOT NULL, keyword TEXT, text TEXT NOT NULL,
            created REAL NOT NULL, uses INTEGER NOT NULL DEFAULT 0, last REAL);
        CREATE TABLE IF NOT EXISTS quicklinks(id INTEGER PRIMARY KEY, name TEXT NOT NULL, link TEXT NOT NULL, app TEXT,
            tags TEXT, created REAL NOT NULL);
        """)
    }

    deinit { sqlite3_close(db) }

    // MARK: - Low level

    enum Value { case text(String), int(Int64), real(Double), null }

    @discardableResult
    func exec(_ sql: String, _ args: [Value] = []) -> Bool {
        queue.sync { run(sql, args, rows: nil) }
    }

    func query(_ sql: String, _ args: [Value] = []) -> [[Value]] {
        queue.sync {
            var rows: [[Value]] = []
            run(sql, args, rows: &rows)
            return rows
        }
    }

    @discardableResult
    private func run(_ sql: String, _ args: [Value], rows: UnsafeMutablePointer<[[Value]]>?) -> Bool {
        guard let db else { return false }
        if args.isEmpty, rows == nil {
            return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg {
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, Self.transient)
            case .int(let n): sqlite3_bind_int64(stmt, idx, n)
            case .real(let d): sqlite3_bind_double(stmt, idx, d)
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                guard let rows else { continue }
                var row: [Value] = []
                for c in 0..<sqlite3_column_count(stmt) {
                    switch sqlite3_column_type(stmt, c) {
                    case SQLITE_INTEGER: row.append(.int(sqlite3_column_int64(stmt, c)))
                    case SQLITE_FLOAT: row.append(.real(sqlite3_column_double(stmt, c)))
                    case SQLITE_TEXT: row.append(.text(String(cString: sqlite3_column_text(stmt, c))))
                    default: row.append(.null)
                    }
                }
                rows.pointee.append(row)
            } else {
                return rc == SQLITE_DONE
            }
        }
    }

    // MARK: - Usage / frecency

    struct Usage { var count: Int; var last: Date }

    func recordUse(_ id: String, at date: Date = Date()) {
        exec("INSERT INTO usage(id,count,last) VALUES(?,1,?) ON CONFLICT(id) DO UPDATE SET count=count+1, last=excluded.last",
             [.text(id), .real(date.timeIntervalSince1970)])
    }

    func allUsage() -> [String: Usage] {
        var out: [String: Usage] = [:]
        for row in query("SELECT id,count,last FROM usage") {
            guard case .text(let id) = row[0], case .int(let n) = row[1], case .real(let t) = row[2] else { continue }
            out[id] = Usage(count: Int(n), last: Date(timeIntervalSince1970: t))
        }
        return out
    }

    func resetUsage(_ id: String? = nil) {
        if let id { exec("DELETE FROM usage WHERE id=?", [.text(id)]) } else { exec("DELETE FROM usage") }
    }

    // MARK: - Aliases

    func aliases() -> [String: String] {
        var out: [String: String] = [:]
        for row in query("SELECT id,alias FROM aliases") {
            if case .text(let id) = row[0], case .text(let a) = row[1] { out[id] = a }
        }
        return out
    }

    func setAlias(_ alias: String?, for id: String) {
        let trimmed = alias?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if trimmed.isEmpty { exec("DELETE FROM aliases WHERE id=?", [.text(id)]) }
        else { exec("INSERT OR REPLACE INTO aliases(id,alias) VALUES(?,?)", [.text(id), .text(trimmed)]) }
    }

    // MARK: - Favorites

    func favorites() -> [String] {
        query("SELECT id FROM favorites ORDER BY ord").compactMap { if case .text(let s) = $0[0] { return s } else { return nil } }
    }

    func setFavorite(_ on: Bool, id: String) {
        if on { exec("INSERT OR IGNORE INTO favorites(id,ord) VALUES(?,?)", [.text(id), .real(Date().timeIntervalSince1970)]) }
        else { exec("DELETE FROM favorites WHERE id=?", [.text(id)]) }
    }

    func moveFavorite(_ id: String, by offset: Int) {
        var ids = favorites()
        guard let i = ids.firstIndex(of: id) else { return }
        let j = max(0, min(ids.count - 1, i + offset))
        ids.swapAt(i, j)
        for (n, fid) in ids.enumerated() { exec("UPDATE favorites SET ord=? WHERE id=?", [.real(Double(n)), .text(fid)]) }
    }

    // MARK: - Hotkeys

    struct StoredHotkey { var id: String; var keyCode: UInt32; var modifiers: UInt; var display: String }

    func hotkeys() -> [StoredHotkey] {
        query("SELECT id,keycode,mods,display FROM hotkeys").compactMap { row in
            guard case .text(let id) = row[0], case .int(let k) = row[1], case .int(let m) = row[2], case .text(let d) = row[3] else { return nil }
            return StoredHotkey(id: id, keyCode: UInt32(k), modifiers: UInt(m), display: d)
        }
    }

    func setHotkey(_ hk: StoredHotkey?, for id: String) {
        exec("DELETE FROM hotkeys WHERE id=?", [.text(id)])
        if let hk {
            exec("INSERT INTO hotkeys(id,keycode,mods,display) VALUES(?,?,?,?)",
                 [.text(id), .int(Int64(hk.keyCode)), .int(Int64(hk.modifiers)), .text(hk.display)])
        }
    }

    // MARK: - Calculator history (kept 3 months)

    func addCalc(input: String, output: String) {
        exec("DELETE FROM calc_history WHERE input=?", [.text(input)])
        exec("INSERT INTO calc_history(input,output,ts) VALUES(?,?,?)", [.text(input), .text(output), .real(Date().timeIntervalSince1970)])
        exec("DELETE FROM calc_history WHERE ts < ?", [.real(Date().addingTimeInterval(-90 * 86400).timeIntervalSince1970)])
    }

    func calcHistory(limit: Int = 100) -> [(input: String, output: String, date: Date)] {
        query("SELECT input,output,ts FROM calc_history ORDER BY ts DESC LIMIT ?", [.int(Int64(limit))]).compactMap { row in
            guard case .text(let i) = row[0], case .text(let o) = row[1], case .real(let t) = row[2] else { return nil }
            return (i, o, Date(timeIntervalSince1970: t))
        }
    }

    func clearCalcHistory() { exec("DELETE FROM calc_history") }
}
