import Foundation
import SQLite3

enum Record: String, Codable {
    case threshold, registered, registrationFailed, expired, exemption, parentPass
    case firstRight, firstWrong, wrongAgain, afterHint, afterRetry, hint, variant
    case legacyChoice = "choice" // Preserve historical counters; never emitted by new submissions.
}

struct Stats: Codable, Equatable {
    var counts: [Record: Int] = [:]
    mutating func add(_ records: [Record]) {
        for record in records { counts[record, default: 0] += 1 }
    }
    subscript(_ record: Record) -> Int { counts[record] ?? 0 }
    var firstAttempts: Int { self[.firstRight] + self[.firstWrong] }
}

/// SQLite serializes writes. The file lock also serializes the post-commit
/// ManagedSettings write across the host and the monitor extension.
final class Store {
    private let db: OpaquePointer
    private let lockPath: String
    private let monitor: Monitoring

    init(directory: URL, monitor: Monitoring, create: Bool) throws {
        self.monitor = monitor
        lockPath = directory.appendingPathComponent("control.lock").path
        let file = directory.appendingPathComponent("control.sqlite")
        // Only first-time enrollment requests creation; PIN recovery reopens
        // the original store. Never reseed a missing row in an existing file.
        let initialize = create && !FileManager.default.fileExists(atPath: file.path)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | (initialize ? SQLITE_OPEN_CREATE : 0)
        guard sqlite3_open_v2(file.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw ControlError("无法打开共享数据库。")
        }
        db = handle
        sqlite3_busy_timeout(db, 3000)
        if !initialize {
            try execute("SELECT at, kind FROM history LIMIT 0")
            if create { _ = try load() }
        }
        try enableWAL()
        try execute("PRAGMA synchronous=FULL")
        if initialize {
            try transaction {
                try execute("""
                    CREATE TABLE control (id INTEGER PRIMARY KEY CHECK(id=1), payload BLOB NOT NULL);
                    CREATE TABLE history (at REAL NOT NULL, kind TEXT NOT NULL);
                    """)
                try save(ControlState(), initial: true)
            }
        }
    }

    deinit { sqlite3_close(db) }

    private func enableWAL() throws {
        // SQLite can return SQLITE_ROW with the old mode if WAL is unavailable.
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "PRAGMA journal_mode=WAL", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let mode = sqlite3_column_text(statement, 0),
              String(cString: mode) == "wal" else { throw ControlError("无法启用本地数据库 WAL。") }
    }

    /// Only copies committed frames. A concurrent reader or checkpoint may
    /// leave work for the next foreground tick, without invalidating the state.
    @discardableResult
    func checkpoint() throws -> Bool {
        var frames: Int32 = 0, copied: Int32 = 0
        let status = sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_PASSIVE, &frames, &copied)
        if status == SQLITE_BUSY { return false }
        guard status == SQLITE_OK else { throw problem }
        return frames >= 0 && frames == copied
    }

    func perform(_ command: Command, now: Date = .now) throws -> ControlState {
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw ControlError("无法访问共享锁。") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw ControlError("数据库正忙。") }
        defer { flock(fd, LOCK_UN) }

        let previous = try load()
        switch command {
        case .threshold(let id), .boundary(let id):
            guard id == previous.activity else { return previous }
        default: break
        }
        var state = previous
        let records = try state.apply(command, now: now, monitor: monitor)
        // Never lift a shield before the next schedule and durable state exist.
        if !state.blockedApps.isEmpty { monitor.shield(state.blockedApps) }
        if previous != state || !records.isEmpty {
            do {
                try transaction {
                    try save(state, initial: false)
                    for record in records {
                        // Both interpolations are internal (timestamp and enum), never user input.
                        try execute("INSERT INTO history (at, kind) VALUES (\(now.timeIntervalSince1970), '\(record.rawValue)')")
                        try requireOneChange()
                    }
                }
            } catch {
                // DeviceActivity registration is not part of SQLite's transaction.
                // Drop the provisional schedule, never the last committed one.
                if state.activity != nil && previous.activity != state.activity {
                    monitor.retire(except: previous.activity)
                }
                if !previous.blockedApps.isEmpty && previous.blockedApps != state.blockedApps {
                    monitor.shield(previous.blockedApps)
                }
                throw error
            }
        }
        if state.authorized && state.blockedApps.isEmpty && previous != state {
            monitor.shield([])
        }
        if previous.activity != state.activity {
            monitor.retire(except: state.activity)
        }
        return state
    }

    private var problem: ControlError {
        ControlError("本地数据读写失败：\(String(cString: sqlite3_errmsg(db)))")
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw problem }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            if sqlite3_get_autocommit(db) == 0 { try? execute("ROLLBACK") }
            throw error
        }
    }

    private func requireOneChange() throws {
        guard sqlite3_changes(db) == 1 else { throw ControlError("本地记录未完整保存，未解除屏蔽。") }
    }

    private func load() throws -> ControlState {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT payload FROM control WHERE id=1", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0)
        else { throw ControlError("找不到管控记录，未解除屏蔽。") }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        let state = try JSONDecoder().decode(ControlState.self, from: data)
        guard state.bank.isValid, state.apps.count <= 50, (1...1439).contains(state.minutes),
              state.stats.counts.values.allSatisfy({ $0 >= 0 && $0 < Int.max / 2 }) else {
            throw ControlError("管控数据不完整，请联系家长。")
        }
        if let quiz = state.quiz {
            guard (1...10).contains(quiz.count), (0...quiz.count).contains(quiz.solved),
                  (0..<Int.max).contains(quiz.mistakes) else {
                throw ControlError("答题进度损坏，未解除屏蔽。")
            }
            if let question = quiz.question,
               !question.card.valid || !question.card.prompts.indices.contains(question.index) {
                throw ControlError("当前题目损坏，未解除屏蔽。")
            }
        }
        return state
    }

    private func save(_ state: ControlState, initial: Bool) throws {
        let data = try JSONEncoder().encode(state)
        let sql = initial ? "INSERT INTO control VALUES(1, ?)" : "UPDATE control SET payload=? WHERE id=1"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw problem }
        try data.withUnsafeBytes { bytes in
            let copyBytes = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_blob(statement, 1, bytes.baseAddress, Int32(bytes.count), copyBytes) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE else { throw problem }
        }
        try requireOneChange()
    }
}
