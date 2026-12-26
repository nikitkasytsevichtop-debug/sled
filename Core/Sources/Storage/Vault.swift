import CSQLite
import Domain
import Foundation

public struct Row: Codable, Identifiable, Sendable {
    public let id: UUID, date: Date, title: String, status: String, duration: Double, favorite: Bool
    init(_ m: Memo) {
        id = m.id
        date = m.date
        title = m.title
        status = m.status
        duration = m.duration
        favorite = m.favorite
    }
}
private final class DB {
    let db: OpaquePointer
    init(_ path: String) throws {
        var h: OpaquePointer?
        guard sqlite3_open(path, &h) == SQLITE_OK, let h else {
            sqlite3_close(h)
            throw Issue("Не открыть индекс")
        }
        db = h
    }
    deinit { sqlite3_close(db) }
    func run(_ sql: String, _ args: [String] = [], read: ((OpaquePointer) throws -> Void)? = nil) throws {
        var p: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &p, nil) == SQLITE_OK, let p else {
            throw Issue("Ошибка индекса")
        }
        defer { sqlite3_finalize(p) }
        for (i, s) in args.enumerated() {
            guard
                sqlite3_bind_text(p, Int32(i + 1), s, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    == SQLITE_OK
            else { throw Issue("Ошибка записи индекса") }
        }
        while true {
            switch sqlite3_step(p) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try read?(p)
            default: throw Issue("Ошибка хранилища. Проверьте место.")
            }
        }
    }
}

// Durable per-record journal; the index is disposable and never owns audio.
public actor Vault {
    public nonisolated let root: URL
    private let sql: DB
    private let fts: Bool
    private let fm = FileManager.default
    public init(_ root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        sql = try DB(root.appendingPathComponent("index.sqlite").path)
        try sql.run("PRAGMA journal_mode=WAL")
        try sql.run("PRAGMA secure_delete=ON")
        try sql.run(
            "CREATE TABLE IF NOT EXISTS memo(id TEXT PRIMARY KEY,stamp REAL,star INTEGER,body TEXT,search TEXT)"
        )
        try sql.run("CREATE INDEX IF NOT EXISTS bydate ON memo(stamp DESC)")
        // A persistent work list bridges the two independently atomic stores.
        // On the first migration all existing rows need one journal check.
        try sql.run("CREATE TABLE IF NOT EXISTS recovery(id TEXT PRIMARY KEY)")
        var version: Int32 = 0
        try sql.run("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
        if version < 3 { try sql.run("INSERT OR IGNORE INTO recovery SELECT id FROM memo") }
        let supported =
            (try? sql.run(
                "CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(search,content='memo',content_rowid='rowid',tokenize='unicode61')"
            )) != nil
        if supported {
            try sql.run(
                "CREATE TRIGGER IF NOT EXISTS memo_ai AFTER INSERT ON memo BEGIN INSERT INTO words(rowid,search) VALUES(new.rowid,new.search); END"
            )
            try sql.run(
                "CREATE TRIGGER IF NOT EXISTS memo_ad AFTER DELETE ON memo BEGIN INSERT INTO words(words,rowid,search) VALUES('delete',old.rowid,old.search); END"
            )
            try sql.run(
                "CREATE TRIGGER IF NOT EXISTS memo_au AFTER UPDATE OF search ON memo WHEN new.search!=old.search BEGIN INSERT INTO words(words,rowid,search) VALUES('delete',old.rowid,old.search); INSERT INTO words(rowid,search) VALUES(new.rowid,new.search); END"
            )
            if version < 2 { try sql.run("INSERT INTO words(words) VALUES('rebuild')") }

        }
        if version < 3 { try sql.run("PRAGMA user_version=3") }
        fts = supported
    }
    public nonisolated func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    private func file(_ id: UUID) -> URL { folder(id).appendingPathComponent("memo.json") }
    public func load(_ id: UUID) throws -> Memo {
        try JSONDecoder().decode(Memo.self, from: Data(contentsOf: file(id)))
    }
    public func create(_ m: Memo) throws {
        try fm.createDirectory(at: folder(m.id), withIntermediateDirectories: false)
        try save(m)
    }
    public func save(_ m: Memo, expect: UUID? = nil) throws {
        if let expect, try load(m.id).job != expect { throw CancellationError() }
        let data = try JSONEncoder().encode(m)
        try sql.run("INSERT OR IGNORE INTO recovery VALUES(?)", [m.id.uuidString])
        try data.write(to: file(m.id), options: .atomic)
        if !m.pending { try? fm.removeItem(at: partial(m.id)) }
        try index(m)
    }
    public func index(_ m: Memo) throws {
        guard !m.parts.isEmpty else { return }
        let body = String(decoding: try JSONEncoder().encode(Row(m)), as: UTF8.self)
        try sql.run(
            "INSERT INTO memo VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET stamp=excluded.stamp,star=excluded.star,body=excluded.body,search=excluded.search WHERE body!=excluded.body OR search!=excluded.search",
            [
                m.id.uuidString, String(m.date.timeIntervalSince1970), m.favorite ? "1" : "0", body,
                m.searchable,
            ])
        if m.pending {
            try sql.run("INSERT OR IGNORE INTO recovery VALUES(?)", [m.id.uuidString])
        } else {
            try sql.run("DELETE FROM recovery WHERE id=?", [m.id.uuidString])
        }
    }
    public func page(_ query: String = "", star: Bool = false, offset: Int = 0) throws -> [Row] {
        var rows = [Row]()
        let normalized = query.normalized
        let tokens = normalized.split { !$0.isNumber && !$0.isLetter }
        let full = fts && !tokens.isEmpty && tokens.count <= 20
        let match = full ? "rowid IN (SELECT rowid FROM words WHERE words MATCH ?)" : "instr(search,?)>0"
        let arg = full ? tokens.map { "\"" + String($0) + "\"*" }.joined(separator: " AND ") : normalized
        try sql.run(
            "SELECT body FROM memo WHERE star>=? AND " + match + " ORDER BY stamp DESC,id LIMIT 60 OFFSET ?",
            [star ? "1" : "0", arg, String(offset)]
        ) { p in
            let s = String(cString: sqlite3_column_text(p, 0))
            rows.append(try JSONDecoder().decode(Row.self, from: Data(s.utf8)))
        }
        return rows
    }
    public func ids() throws -> [UUID] {
        try fm.contentsOfDirectory(atPath: root.path).compactMap(UUID.init(uuidString:))
    }
    public func remove(_ id: UUID) throws {
        let trash = root.appendingPathComponent("deleted-" + id.uuidString)
        try fm.moveItem(at: folder(id), to: trash)
        try sql.run("DELETE FROM memo WHERE id=?", [id.uuidString])
        try sql.run("DELETE FROM recovery WHERE id=?", [id.uuidString])
        try fm.removeItem(at: trash)
    }
    /// Read UUIDs only. Unindexed folders include recordings interrupted before
    /// the first segment was closed and restores interrupted before indexing.
    @discardableResult public func prune() throws -> [UUID] {
        for name in try fm.contentsOfDirectory(atPath: root.path)
        where name.hasPrefix("deleted-") || name.hasPrefix("restore-") {
            try fm.removeItem(at: root.appendingPathComponent(name))
        }
        let disk = Set(try ids())
        var unseen = disk
        var obsolete = Set<UUID>()
        try sql.run("SELECT id FROM memo") { p in
            if let id = UUID(uuidString: String(cString: sqlite3_column_text(p, 0))), unseen.remove(id) == nil
            {
                obsolete.insert(id)
            }
        }
        try sql.run("SELECT id FROM recovery") { p in
            if let id = UUID(uuidString: String(cString: sqlite3_column_text(p, 0))) {
                if disk.contains(id) { unseen.insert(id) } else { obsolete.insert(id) }
            }
        }
        for id in obsolete {
            try sql.run("DELETE FROM memo WHERE id=?", [id.uuidString])
            try sql.run("DELETE FROM recovery WHERE id=?", [id.uuidString])
        }
        return Array(unseen)
    }

    /// Keep a stale startup snapshot from overwriting edits made in the UI.
    public func reindexCurrent(_ id: UUID) throws -> Memo {
        let m = try load(id)
        try index(m)
        return m
    }
    public func reconcile() throws {
        for name in try fm.contentsOfDirectory(atPath: root.path) where name.hasPrefix("deleted-") {
            try fm.removeItem(at: root.appendingPathComponent(name))
        }
        try sql.run("BEGIN IMMEDIATE")
        do {
            try sql.run("DELETE FROM memo")
            for id in try ids() { if let m = try? load(id) { try index(m) } }
            try sql.run("COMMIT")
        } catch {
            try? sql.run("ROLLBACK")
            throw error
        }
    }
}

extension Vault {
    private func partial(_ id: UUID) -> URL {
        folder(id).appendingPathComponent("summary.partial")
    }

    public func summaryProgress(_ m: Memo, engine: String) throws -> SummaryProgress {
        let current = try load(m.id)
        guard current.pending, current.job == m.job, current.revision == m.revision else {
            throw CancellationError()
        }
        if let data = try? Data(contentsOf: partial(m.id)),
            let saved = try? JSONDecoder().decode(SummaryProgress.self, from: data),
            saved.matches(m, engine: engine)
        {
            return saved
        }
        return SummaryProgress(m, engine: engine)
    }

    public func checkpoint(_ progress: SummaryProgress, memo: Memo, engine: String) throws {
        try Task.checkCancellation()
        let current = try load(memo.id)
        guard current.pending, progress.matches(current, engine: engine) else { throw CancellationError() }
        try JSONEncoder().encode(progress).write(to: partial(memo.id), options: .atomic)
    }
}

public enum MemoChange: Sendable {
    case favorite
    case rename(String)
    case toggleTask(String)
}

extension Vault {
    /// Apply small UI edits to the latest journal without cancelling inference.
    public func edit(_ id: UUID, change: MemoChange) throws -> Memo {
        var m = try load(id)
        switch change {
        case .favorite: m.favorite.toggle()
        case .rename(let title):
            guard !title.trimmed.isEmpty else { throw Issue("Введите название") }
            m.title = title.trimmed
        case .toggleTask(let key):
            guard m.result?.report.tasks.contains(where: { $0.key == key }) == true else {
                throw Issue("Задача изменилась. Откройте свежие итоги.")
            }
            if !m.done.insert(key).inserted { m.done.remove(key) }
        }
        try save(m)
        return m
    }

    /// Data owned by the UI always wins over a worker's older snapshot.
    public func commitWork(_ proposed: Memo) throws -> Memo {
        try Task.checkCancellation()
        let current = try load(proposed.id)
        guard current.pending, current.job == proposed.job else { throw CancellationError() }
        var m = proposed
        m.title = current.title
        if !m.pending, current.title == "Новая запись", let result = m.result,
            result.revision == m.revision, result.date != current.result?.date
        {
            m.title = result.report.title
        }
        m.favorite = current.favorite
        m.done = current.done
        try save(m)
        return m
    }
}

extension Vault {
    public func validateReview(_ review: Review) throws {
        try review.validate(load(review.id))
    }
    public func commitHybrid(_ report: Report, review: Review) throws -> Memo {
        var value = try load(review.id)
        try review.validate(value)
        let checked = try report.checked(review.lines)
        value.result = ResultStamp(checked, review.model, review.revision, mode: .hybrid)
        value.mode = .hybrid
        value.status = "Итоги готовы · ChatGPT"
        value.job = UUID()
        try Task.checkCancellation()
        try save(value, expect: review.job)
        return value
    }
}
