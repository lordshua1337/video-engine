import CSQLite
import Foundation

public enum StudioJSON {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}

private enum SQLValue { case integer(Int64), text(String), blob(Data), null }

public final class Store {
    public let root: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public var mediaDirectory: URL { root.appendingPathComponent("media", isDirectory: true) }

    public init(_ root: URL, create: Project? = nil) throws {
        self.root = root.standardizedFileURL
        let database = self.root.appendingPathComponent("project.sqlite")
        let files = FileManager.default
        if create != nil {
            try files.createDirectory(at: self.root, withIntermediateDirectories: true)
            try files.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        } else if !files.fileExists(atPath: database.path) {
            throw StudioError.io("Project database was not found.")
        }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (create == nil ? 0 : SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(database.path, &db, flags, nil) == SQLITE_OK else {
            let reason = message()
            if let db { sqlite3_close(db) }
            db = nil
            throw StudioError.io(reason)
        }
        do {
            sqlite3_busy_timeout(db, 5000)
            try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;")
            let version = try query("PRAGMA user_version") { sqlite3_column_int($0, 0) }.first
            if let create {
                try transaction {
                    guard version == 0 else { throw StudioError.conflict("A project already exists at that location.") }
                    try create.validate()
                    try exec("""
                        CREATE TABLE revisions (id INTEGER PRIMARY KEY AUTOINCREMENT, parent INTEGER REFERENCES revisions,
                            label TEXT NOT NULL, project BLOB NOT NULL);
                        CREATE TABLE head (singleton INTEGER PRIMARY KEY CHECK(singleton=1), revision INTEGER REFERENCES revisions);
                        CREATE TABLE redo (slot INTEGER PRIMARY KEY AUTOINCREMENT, revision INTEGER REFERENCES revisions);
                        PRAGMA user_version=1;
                        """)
                    let first = try save(create, label: "Create project", parent: nil)
                    try run("INSERT INTO head VALUES (1, ?)", [.integer(first)])
                }
            } else if version != 1 {
                throw StudioError.invalid("This project database requires a supported schema.")
            }
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }

    deinit { if let db { sqlite3_close(db) } }

    public func read(revision: Int64? = nil) throws -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        let sql = revision == nil ?
            "SELECT r.id, r.label, r.project FROM head JOIN revisions r ON r.id=head.revision" :
            "SELECT id, label, project FROM revisions WHERE id=?"
        guard let snapshot = try query(sql, revision.map { [.integer($0)] } ?? [], map: { row in
            let bytes = Data(bytes: sqlite3_column_blob(row, 2)!, count: Int(sqlite3_column_bytes(row, 2)))
            return Snapshot(revision: sqlite3_column_int64(row, 0),
                            label: String(cString: sqlite3_column_text(row, 1)),
                            project: try StudioJSON.decode(Project.self, from: bytes))
        }).first else { throw StudioError.invalid("That revision does not exist.") }
        return snapshot
    }

    public func apply(_ edits: [Edit], base: Int64, label: String) throws -> Snapshot {
        guard (1...5000).contains(edits.count), !label.isEmpty, label.count <= 160 else {
            throw StudioError.invalid("An edit needs a label and between 1 and 5,000 operations.")
        }
        return try transaction {
            let current = try read()
            try requireBase(base, current: current.revision)
            var updated = current.project
            for edit in edits {
                try edit.apply(to: &updated)
                try updated.validate()
            }
            guard updated != current.project else { return current }
            let next = try save(updated, label: label, parent: base)
            try run("UPDATE head SET revision=? WHERE singleton=1", [.integer(next)])
            try exec("DELETE FROM redo")
            return Snapshot(revision: next, label: label, project: updated)
        }
    }

    public func undo(base: Int64) throws -> Snapshot {
        try transaction {
            let actual = try read()
            try requireBase(base, current: actual.revision)
            let parents = try query("SELECT parent FROM revisions WHERE id=?", [.integer(base)]) {
                sqlite3_column_type($0, 0) == SQLITE_NULL ? nil : sqlite3_column_int64($0, 0)
            }
            guard let parent = parents.first ?? nil else { throw StudioError.invalid("Nothing to undo.") }
            try run("INSERT INTO redo(revision) VALUES (?)", [.integer(base)])
            try run("UPDATE head SET revision=? WHERE singleton=1", [.integer(parent)])
            return try read()
        }
    }

    public func redo(base: Int64) throws -> Snapshot {
        try transaction {
            try requireBase(base, current: read().revision)
            guard let next = try query("SELECT slot,revision FROM redo ORDER BY slot DESC LIMIT 1", map: {
                (sqlite3_column_int64($0, 0), sqlite3_column_int64($0, 1))
            }).first else { throw StudioError.invalid("Nothing to redo.") }
            try run("DELETE FROM redo WHERE slot=?", [.integer(next.0)])
            try run("UPDATE head SET revision=? WHERE singleton=1", [.integer(next.1)])
            return try read()
        }
    }

    public func media(for asset: Asset) throws -> URL {
        guard asset.file == URL(fileURLWithPath: asset.file).lastPathComponent,
              asset.file.hasPrefix(asset.id + ".") else { throw StudioError.invalid("Invalid asset path.") }
        let file = mediaDirectory.appendingPathComponent(asset.file)
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              values?.fileSize.map(Int64.init) == asset.bytes else {
            throw StudioError.io("Missing or changed media: \(asset.name).")
        }
        return file
    }

    private func requireBase(_ base: Int64, current: Int64) throws {
        guard base == current else { throw StudioError.conflict("Expected revision \(base), found \(current). Refresh before applying.") }
    }

    private func save(_ project: Project, label: String, parent: Int64?) throws -> Int64 {
        try run("INSERT INTO revisions(parent,label,project) VALUES(?,?,?)",
                [parent.map(SQLValue.integer) ?? .null, .text(label), .blob(try StudioJSON.encode(project))])
        return sqlite3_last_insert_rowid(db)
    }

    private func transaction<T>(_ action: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try action()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw StudioError.io(message()) }
    }

    private func run(_ sql: String, _ inputs: [SQLValue]) throws {
        try statement(sql, inputs) { pointer in
            guard sqlite3_step(pointer) == SQLITE_DONE else { throw StudioError.io(message()) }
        }
    }

    private func query<T>(_ sql: String, _ inputs: [SQLValue] = [], map: (OpaquePointer) throws -> T) throws -> [T] {
        try statement(sql, inputs) { pointer in
            var result: [T] = []
            var code = sqlite3_step(pointer)
            while code == SQLITE_ROW {
                result.append(try map(pointer))
                code = sqlite3_step(pointer)
            }
            guard code == SQLITE_DONE else { throw StudioError.io(message()) }
            return result
        }
    }

    private func statement<T>(_ sql: String, _ inputs: [SQLValue], _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StudioError.io(message())
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in inputs.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case let .integer(number): result = sqlite3_bind_int64(stmt, index, number)
            case let .text(text): result = sqlite3_bind_text(stmt, index, text, -1, transient)
            case let .blob(data):
                result = data.withUnsafeBytes {
                    sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32($0.count), transient)
                }
            case .null: result = sqlite3_bind_null(stmt, index)
            }
            guard result == SQLITE_OK else { throw StudioError.io(message()) }
        }
        return try body(stmt)
    }

    private func message() -> String {
        guard let db, let error = sqlite3_errmsg(db) else { return "Could not access the project database." }
        return String(cString: error)
    }
}
