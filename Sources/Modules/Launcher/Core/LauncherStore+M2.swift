import Foundation

extension LauncherStore.Value {
    var text: String? { if case .text(let s) = self { return s }; return nil }
    var int: Int? { if case .int(let n) = self { return Int(n) }; return nil }
    var real: Double? {
        switch self { case .real(let d): return d; case .int(let n): return Double(n); default: return nil }
    }
    static func opt(_ s: String?) -> LauncherStore.Value { s.map { .text($0) } ?? .null }
}

// MARK: - Clipboard

struct ClipEntry: Identifiable, Equatable {
    enum Kind: String, CaseIterable { case text, link, image, file, color }
    var id: Int
    var kind: Kind
    /// Plain text, the link, file paths (one per line) or the color string.
    var text: String
    var title: String?
    var app: String?
    var appName: String?
    var date: Date
    var firstDate: Date
    var pinned: Bool
    var copies: Int
    var hash: String
    /// Folder holding every pasteboard type as a file.
    var folder: String?
    var size: Int
    var ocr: String?
    var meta: [String: String]

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        switch kind {
        case .image:
            if let w = meta["width"], let h = meta["height"] { return "Image (\(w)×\(h))" }
            return "Image"
        case .file:
            let paths = text.split(separator: "\n")
            let first = (String(paths.first ?? "") as NSString).lastPathComponent
            return paths.count > 1 ? "\(first) and \(paths.count - 1) more" : first
        default:
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ⏎ ")
            return String(line.prefix(200))
        }
    }
}

extension LauncherStore {
    private static let clipColumns = "id,kind,text,title,app,app_name,ts,first_ts,pinned,copies,hash,folder,size,ocr,meta"

    private func clipEntry(_ r: [Value]) -> ClipEntry? {
        guard r.count >= 15, let id = r[0].int, let kind = r[1].text.flatMap(ClipEntry.Kind.init(rawValue:)), let text = r[2].text,
              let ts = r[6].real, let first = r[7].real, let hash = r[10].text else { return nil }
        var meta: [String: String] = [:]
        if let m = r[14].text, let d = m.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: String] { meta = obj }
        return ClipEntry(id: id, kind: kind, text: text, title: r[3].text, app: r[4].text, appName: r[5].text,
                         date: Date(timeIntervalSince1970: ts), firstDate: Date(timeIntervalSince1970: first),
                         pinned: (r[8].int ?? 0) != 0, copies: r[9].int ?? 1, hash: hash, folder: r[11].text,
                         size: r[12].int ?? 0, ocr: r[13].text, meta: meta)
    }

    func clipEntries(limit: Int = 2000) -> [ClipEntry] {
        query("SELECT \(Self.clipColumns) FROM clipboard ORDER BY pinned DESC, ts DESC LIMIT ?", [.int(Int64(limit))]).compactMap(clipEntry)
    }

    func clipEntry(id: Int) -> ClipEntry? {
        query("SELECT \(Self.clipColumns) FROM clipboard WHERE id=?", [.int(Int64(id))]).first.flatMap(clipEntry)
    }

    func clipEntry(hash: String) -> ClipEntry? {
        query("SELECT \(Self.clipColumns) FROM clipboard WHERE hash=?", [.text(hash)]).first.flatMap(clipEntry)
    }

    /// The most recent entries by copy time (offset 0 = current clipboard).
    func recentClips(limit: Int) -> [ClipEntry] {
        query("SELECT \(Self.clipColumns) FROM clipboard ORDER BY ts DESC LIMIT ?", [.int(Int64(limit))]).compactMap(clipEntry)
    }

    /// Inserts a new entry, or moves an identical one to the top. Returns the id and
    /// whether it was new.
    @discardableResult
    func upsertClip(kind: ClipEntry.Kind, text: String, app: String?, appName: String?, hash: String, folder: String?,
                    size: Int, meta: [String: String], date: Date = Date()) -> (id: Int, isNew: Bool) {
        if let existing = clipEntry(hash: hash) {
            exec("UPDATE clipboard SET ts=?, copies=copies+1, app=COALESCE(?,app), app_name=COALESCE(?,app_name) WHERE id=?",
                 [.real(date.timeIntervalSince1970), .opt(app), .opt(appName), .int(Int64(existing.id))])
            return (existing.id, false)
        }
        let metaJSON = (try? JSONSerialization.data(withJSONObject: meta)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        exec("INSERT INTO clipboard(kind,text,app,app_name,ts,first_ts,hash,folder,size,meta) VALUES(?,?,?,?,?,?,?,?,?,?)",
             [.text(kind.rawValue), .text(text), .opt(app), .opt(appName), .real(date.timeIntervalSince1970),
              .real(date.timeIntervalSince1970), .text(hash), .opt(folder), .int(Int64(size)), .text(metaJSON)])
        let id = query("SELECT id FROM clipboard WHERE hash=?", [.text(hash)]).first?.first?.int ?? 0
        return (id, true)
    }

    func touchClip(id: Int) { exec("UPDATE clipboard SET ts=? WHERE id=?", [.real(Date().timeIntervalSince1970), .int(Int64(id))]) }
    func setClipPinned(_ on: Bool, id: Int) { exec("UPDATE clipboard SET pinned=? WHERE id=?", [.int(on ? 1 : 0), .int(Int64(id))]) }
    func setClipTitle(_ t: String?, id: Int) { exec("UPDATE clipboard SET title=? WHERE id=?", [.opt(t?.isEmpty == true ? nil : t), .int(Int64(id))]) }
    func setClipOCR(_ t: String?, id: Int) { exec("UPDATE clipboard SET ocr=? WHERE id=?", [.opt(t), .int(Int64(id))]) }

    /// Deletes rows and returns their folders so the caller can remove the files.
    @discardableResult
    func deleteClips(where sql: String, _ args: [Value] = []) -> [String] {
        let folders = query("SELECT folder FROM clipboard WHERE \(sql)", args).compactMap { $0.first?.text }
        exec("DELETE FROM clipboard WHERE \(sql)", args)
        return folders
    }

    func clipCount() -> Int { query("SELECT COUNT(*) FROM clipboard").first?.first?.int ?? 0 }
}

// MARK: - Snippets

struct Snippet: Identifiable, Equatable {
    var id: Int
    var name: String
    var keyword: String?
    var text: String
    var created: Date
    var uses: Int
}

extension LauncherStore {
    func snippets() -> [Snippet] {
        query("SELECT id,name,keyword,text,created,uses FROM snippets ORDER BY uses DESC, name").compactMap { r in
            guard let id = r[0].int, let name = r[1].text, let text = r[3].text else { return nil }
            return Snippet(id: id, name: name, keyword: r[2].text.flatMap { $0.isEmpty ? nil : $0 }, text: text,
                           created: Date(timeIntervalSince1970: r[4].real ?? 0), uses: r[5].int ?? 0)
        }
    }

    /// Saves a snippet (id 0 = new). Returns the id.
    @discardableResult
    func saveSnippet(_ s: Snippet) -> Int {
        let kw: Value = .opt(s.keyword?.trimmingCharacters(in: .whitespaces).isEmpty == false ? s.keyword : nil)
        if s.id > 0, !query("SELECT id FROM snippets WHERE id=?", [.int(Int64(s.id))]).isEmpty {
            exec("UPDATE snippets SET name=?, keyword=?, text=? WHERE id=?", [.text(s.name), kw, .text(s.text), .int(Int64(s.id))])
            return s.id
        }
        exec("INSERT INTO snippets(name,keyword,text,created) VALUES(?,?,?,?)", [.text(s.name), kw, .text(s.text), .real(Date().timeIntervalSince1970)])
        return query("SELECT max(id) FROM snippets").first?.first?.int ?? 0
    }

    func deleteSnippet(id: Int) { exec("DELETE FROM snippets WHERE id=?", [.int(Int64(id))]) }
    func recordSnippetUse(id: Int) {
        exec("UPDATE snippets SET uses=uses+1, last=? WHERE id=?", [.real(Date().timeIntervalSince1970), .int(Int64(id))])
    }
}

// MARK: - Quicklinks

struct Quicklink: Identifiable, Equatable {
    var id: Int
    var name: String
    var link: String
    /// Path of the app to open it with (nil = default).
    var app: String?
    var tags: [String]

    var isFileLink: Bool { link.hasPrefix("/") || link.hasPrefix("~") }
    var arguments: [Placeholders.ArgumentSpec] { Placeholders.arguments(in: link) }
}

extension LauncherStore {
    func quicklinks() -> [Quicklink] {
        query("SELECT id,name,link,app,tags FROM quicklinks ORDER BY name").compactMap { r in
            guard let id = r[0].int, let name = r[1].text, let link = r[2].text else { return nil }
            let tags = (r[4].text ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return Quicklink(id: id, name: name, link: link, app: r[3].text.flatMap { $0.isEmpty ? nil : $0 }, tags: tags)
        }
    }

    @discardableResult
    func saveQuicklink(_ q: Quicklink) -> Int {
        let tags = q.tags.joined(separator: ",")
        if q.id > 0, !query("SELECT id FROM quicklinks WHERE id=?", [.int(Int64(q.id))]).isEmpty {
            exec("UPDATE quicklinks SET name=?, link=?, app=?, tags=? WHERE id=?",
                 [.text(q.name), .text(q.link), .opt(q.app), .text(tags), .int(Int64(q.id))])
            return q.id
        }
        exec("INSERT INTO quicklinks(name,link,app,tags,created) VALUES(?,?,?,?,?)",
             [.text(q.name), .text(q.link), .opt(q.app), .text(tags), .real(Date().timeIntervalSince1970)])
        return query("SELECT max(id) FROM quicklinks").first?.first?.int ?? 0
    }

    func deleteQuicklink(id: Int) { exec("DELETE FROM quicklinks WHERE id=?", [.int(Int64(id))]) }
}
