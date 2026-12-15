import Foundation
import SQLite3

/// Newer desktops no longer expose the legacy thread-stream socket. Their
/// paginated history stores lifecycle metadata separately from conversation bodies.
/// Only the activity monitor's serial queue calls this read-only fallback.
enum CodexHistoryActivity {
    struct Snapshot {
        var activities: [ThreadActivity]
        var readIDs: Set<String>
        var archivedIDs: Set<String>
        var previousTurns: [ThreadActivity] = []
        var previousReadTurnIDs: [String: String] = [:]
        var resumedIDs: Set<String> = []
        var previousReadIDs: Set<String> { Set(previousReadTurnIDs.keys) }
    }

    enum ReadError: Error { case unavailable, unsupportedSchema }

    // API-key logins have no workspace IDs. Only local Desktop threads
    // without either creator ID can be candidates for the current session.
    static let apiKeyThread = """
        creator_user_id IS NULL AND creator_account_id IS NULL
        AND source = 'vscode' AND originator = 'Codex Desktop'
        """

    // A new turn does not prove that a title in an ownerless thread is new.
    // Return seconds for either state schema, or suppress an unverifiable title.
    static func creationTimeColumn(in state: OpaquePointer?) -> String {
        if sqlite3_table_column_metadata(state, nil, "threads", "created_at_ms", nil, nil, nil, nil, nil) == SQLITE_OK {
            return "created_at_ms / 1000.0"
        }
        if sqlite3_table_column_metadata(state, nil, "threads", "created_at", nil, nil, nil, nil, nil) == SQLITE_OK {
            return "created_at"
        }
        return "NULL"
    }

    private static let recentForeignDesktop = """
        t.archived = 0 AND t.source = 'vscode' AND t.history_mode = 'paginated'
        AND t.originator = 'Codex Desktop'
        AND t.creator_user_id IS NOT NULL AND t.creator_account_id IS NOT NULL
        AND (t.creator_user_id != ?1 OR t.creator_account_id != ?2)
        AND t.updated_at >= ?3
        """

    // The healthy IPC poll already holds a read-only state connection. Consult
    // history/rollouts only for recent foreign candidates or verified work in flight.
    static func recentResumeIDs(in state: OpaquePointer, principal: CodexActivityPrincipal,
                                now: Date) throws -> Set<String> {
        guard case let .chatGPT(userID, accountID) = principal else { return [] }
        let rows = try prepare(state, """
            SELECT t.id FROM threads t WHERE \(recentForeignDesktop) AND t.rollout_path IS NOT NULL
            ORDER BY t.updated_at DESC LIMIT 16
            """)
        defer { sqlite3_finalize(rows) }
        bindValue(userID, to: rows, index: 1)
        bindValue(accountID, to: rows, index: 2)
        sqlite3_bind_double(rows, 3, now.timeIntervalSince1970 - 120)
        var ids: Set<String> = []
        while try step(rows) {
            if let id = string(rows, 0), UUID(uuidString: id) != nil { ids.insert(id) }
        }
        return ids
    }

    static func read(home: URL, desktopLaunchedAt: Date, principal: CodexActivityPrincipal,
                     retainingIDs: Set<String> = [], observedTurns: [String: ThreadTurnState] = [:],
                     legacyNotBefore: Date? = nil, resumedCandidates: Set<String>? = nil,
                     rollout: CodexRolloutActivity = CodexRolloutActivity(),
                     now: Date = Date()) throws -> Snapshot {
        let state = try open(home.appendingPathComponent("state_5.sqlite"))
        defer { sqlite3_close(state) }
        let history = try open(home.appendingPathComponent("thread_history_1.sqlite"))
        defer { sqlite3_close(history) }
        // A transaction in each database prevents a single poll from mixing
        // revisions within that file. Cross-file reads are matched by turn ID.
        guard sqlite3_exec(state, "BEGIN", nil, nil, nil) == SQLITE_OK,
              sqlite3_exec(history, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw ReadError.unavailable }
        defer {
            sqlite3_exec(state, "ROLLBACK", nil, nil, nil)
            sqlite3_exec(history, "ROLLBACK", nil, nil, nil)
        }
        // Return the metadata with the indexed candidate page. Only retained
        // chats outside that page need a separate primary-key lookup.
        func hasColumn(_ column: String) -> Bool {
            sqlite3_table_column_metadata(state, nil, "threads", column, nil, nil, nil, nil, nil) == SQLITE_OK
        }
        let pathColumn = hasColumn("rollout_path") ? "t.rollout_path" : "NULL"
        let hasOriginator = hasColumn("originator")
        if principal == .apiKey && (legacyNotBefore == nil || !hasOriginator) {
            return Snapshot(activities: [], readIDs: [], archivedIDs: [])
        }
        let originColumn = hasOriginator ? "t.originator" : "NULL"
        let created = principal == .apiKey ? creationTimeColumn(in: state) : "NULL"
        let selectThread = """
            SELECT COALESCE(NULLIF(t.name, ''), t.title), t.archived, t.source,
                   t.history_mode, t.updated_at, r.first_unread_turn, r.last_published_turn,
                   t.creator_user_id, t.creator_account_id, t.id, \(pathColumn), \(originColumn), \(created)
            FROM threads t LEFT JOIN thread_read_receipts r ON r.thread_id = t.id
            """
        let eligible = "t.archived = 0 AND t.source = 'vscode' AND t.history_mode = 'paginated'"
        let turn = try prepare(history, """
            SELECT turn_id, status, started_at, completed_at FROM thread_turns
            WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1
            """)
        defer { sqlite3_finalize(turn) }
        var priorTurns: OpaquePointer?
        var turnByID: OpaquePointer?
        let projection = pathColumn == "NULL" ? nil : try? prepare(history, """
            SELECT next_rollout_byte_offset FROM thread_history_projection_state WHERE thread_id = ?
            """)
        defer {
            sqlite3_finalize(priorTurns)
            sqlite3_finalize(turnByID)
            sqlite3_finalize(projection)
        }
        func lookupTurn(_ turnID: String, in id: String) throws -> OpaquePointer? {
            if turnByID == nil {
                turnByID = try prepare(history, """
                    SELECT turn_id, status, started_at, completed_at FROM thread_turns WHERE thread_id = ? AND turn_id = ?
                    """)
            }
            guard let turnByID else { return nil }
            bind(id, to: turnByID)
            bindValue(turnID, to: turnByID, index: 2)
            return try step(turnByID) ? turnByID : nil
        }
        var rolloutBudget = 8 * 1024 * 1024
        let retryIDs = resumedCandidates.map { rollout.deferredHistoryIDs.intersection($0) } ?? rollout.deferredHistoryIDs
        var remainingRetries = retryIDs
        var pendingIDs: Set<String> = []
        // Guarantee each deferred file a share even when earlier candidates
        // continuously append more than a poll can read.
        let retryShare = rolloutBudget / (retryIDs.count + 1)
        let staleProbeRange = rollout.staleHistoryProbeOffset..<(rollout.staleHistoryProbeOffset + 8)
        var staleCandidateCount = 0
        let sessionsPrefix = home.appendingPathComponent("sessions").path + "/"
        var result = Snapshot(activities: [], readIDs: [], archivedIDs: [])
        var seen: Set<String> = []
        func collect(_ thread: OpaquePointer) throws {
            guard let id = string(thread, 9), UUID(uuidString: id) != nil, seen.insert(id).inserted else { return }
            remainingRetries.remove(id)
            let ownerUser = string(thread, 7), ownerAccount = string(thread, 8)
            let legacy = ownerUser == nil && ownerAccount == nil
            let knownHistory: Bool
            switch principal {
            case .apiKey:
                // Retained IDs bypass the discovery query, so check them here too.
                guard legacy, string(thread, 11) == "Codex Desktop" else { return }
                knownHistory = true
            case let .chatGPT(userID, accountID):
                knownHistory = legacy || (ownerUser == userID && ownerAccount == accountID)
            }
            if resumedCandidates != nil && knownHistory { return }
            if sqlite3_column_int(thread, 1) != 0 {
                if retainingIDs.contains(id), knownHistory || observedTurns[id] != nil { result.archivedIDs.insert(id) }
                return
            }
            guard string(thread, 2) == "vscode", string(thread, 3) == "paginated" else { return }
            if !knownHistory {
                guard ownerUser != nil, ownerAccount != nil, string(thread, 11) == "Codex Desktop",
                      sqlite3_column_type(thread, 10) != SQLITE_NULL else { return }
            }
            bind(id, to: turn)
            let projected = try step(turn) ? sqlTurn(turn) : nil
            var latest = projected
            let updated = sqlite3_column_double(thread, 4)
            let observed = observedTurns[id]
            let recent = now.timeIntervalSince1970 - updated <= 120
            let needsRetainedRecovery = observed.map { turn in
                // Keep a recovered terminal turn until SQL can provide its
                // outcome or supersedes it. Old-account turns still need the
                // independent desktop evidence on every retained read.
                guard knownHistory, turn.status != "inProgress", let latest else { return true }
                if latest.id == turn.id { return latest.status == "inProgress" }
                return latest.started * 1000 <= turn.startedAtMs
            } ?? false
            var recovery: CodexRolloutActivity.Snapshot?
            if let path = string(thread, 10) {
                let shouldRead = recent || needsRetainedRecovery || retryIDs.contains(id)
                var freshFileSize: Int64?
                // The state timestamp can lag a fresh file. Limit cold metadata
                // probes on stale current-account candidates to a few per poll.
                if !shouldRead, knownHistory {
                    if staleProbeRange.contains(staleCandidateCount) {
                        freshFileSize = recentlyModifiedSize(path, sessionsPrefix: sessionsPrefix, now: now)
                    }
                    staleCandidateCount += 1
                }
                if shouldRead || freshFileSize != nil {
                    let allowance = rolloutBudget - remainingRetries.count * retryShare
                    var budget = allowance
                    if knownHistory {
                        var offset: Int64?
                        if let projection {
                            bind(id, to: projection)
                            if try step(projection) { offset = sqlite3_column_int64(projection, 0) }
                        }
                        // An absent projection can still have a validated warm cursor.
                        let needsFile = freshFileSize.map { (offset ?? 0) > $0 || rollout.hasCursor(for: path) } ?? true
                        if needsFile, offset != nil || observed != nil || retryIDs.contains(id) {
                            recovery = rollout.read(path: path, home: home, projectedOffset: offset ?? 0, budget: &budget)
                        }
                    } else {
                        recovery = rollout.read(path: path, home: home, projectedOffset: 0,
                            desktopThreadID: id, budget: &budget)
                    }
                    rolloutBudget -= allowance - budget
                }
            }

            let futureLimit = now.timeIntervalSince1970 + 5
            var stateUpdatedAt = updated
            let cutoff = max(desktopLaunchedAt, legacyNotBefore ?? desktopLaunchedAt).timeIntervalSince1970
            // Desktop launch timestamps tolerate clock skew, but account
            // boundaries must never admit a turn from the preceding login.
            let legacyCutoff = principal == .apiKey ? cutoff : max(desktopLaunchedAt.timeIntervalSince1970 - 5,
                                   legacyNotBefore?.timeIntervalSince1970 ?? 0)
            let deferred = recovery?.deferred == true
            if deferred {
                pendingIDs.insert(id)
                // The unread suffix can contain more turns. Only keep an
                // identity we already validated, never publish an older SQL end.
                guard let observed, observed.startedAtMs > 0,
                      knownHistory || (observed.startedAtMs / 1000 >= cutoff
                          && recovery?.turns.contains(where: { $0.id == observed.id && $0.hasRootUserStart }) == true)
                else { return }
                if projected?.id != observed.id || projected?.status == "inProgress" {
                    latest = CodexRolloutActivity.Turn(id: observed.id, status: observed.status,
                        started: observed.startedAtMs / 1000, completed: nil)
                }
            } else {
                if !knownHistory {
                    guard let verified = recovery?.turns.last, verified.hasRootUserStart,
                          verified.started >= cutoff, verified.started <= futureLimit,
                          (verified.completed ?? 0) <= futureLimit else { return }
                }
                if let recovery, let recovered = recovery.turns.last,
                   recovered.started <= futureLimit, (recovered.completed ?? 0) <= futureLimit {
                    var useRecovery = true
                    if let projected {
                        if recovered.id == projected.id {
                            useRecovery = projected.status == "inProgress"
                        } else if recovered.started == projected.started {
                            // If SQL already contains this other turn, its ordinal
                            // precedes SQL's latest. Otherwise it is a new file turn.
                            useRecovery = try lookupTurn(recovered.id, in: id) == nil
                        } else {
                            useRecovery = recovered.started > projected.started
                        }
                    }
                    if useRecovery { latest = recovered }
                    if latest?.id == recovered.id {
                        stateUpdatedAt = max(updated, min(recovery.updatedAt, futureLimit))
                    } else if !knownHistory { return }
                }
                if let observed, let latest, observed.id != latest.id {
                    // A missing file / projection is not evidence for moving
                    // backwards to a historical turn, even if SQL marks it done.
                    if latest.started * 1000 < observed.startedAtMs { return }
                    if latest.started * 1000 == observed.startedAtMs,
                       latest.id == projected?.id, recovery?.turns.last?.id != latest.id,
                       try lookupTurn(observed.id, in: id) == nil { return }
                }
                if let observed, latest?.id == observed.id, latest?.status == "inProgress",
                   observed.status != "inProgress" { return }
            }
            guard let latest, latest.started > 0, latest.started <= futureLimit else { return }
            let (turnID, status, started, completed) = (latest.id, latest.status, latest.started, latest.completed)
            let active = status == "inProgress"
            if legacy && started < legacyCutoff { return }
            if active && started < desktopLaunchedAt.timeIntervalSince1970 - 5 { return }
            let createdAt = sqlite3_column_double(thread, 12)
            let canShowTitle = principal != .apiKey || (createdAt >= cutoff && createdAt <= futureLimit)
            let title = (canShowTitle ? string(thread, 0) : nil) ?? L10n.text("Codex 채팅")

            if let observed, observed.id != turnID, observed.startedAtMs > 0 {
                if observed.isTerminal, string(thread, 6) == observed.id, string(thread, 5) == nil {
                    result.previousReadTurnIDs[id] = observed.id
                }
                var sql: [CodexRolloutActivity.Turn] = []
                if knownHistory, let projected, projected.started * 1000 >= observed.startedAtMs {
                    if priorTurns == nil {
                        priorTurns = try prepare(history, """
                            SELECT turn_id, status, started_at, completed_at FROM thread_turns
                            WHERE thread_id = ?1 AND rollout_ordinal >= COALESCE((
                                SELECT rollout_ordinal FROM thread_turns WHERE thread_id = ?1 AND turn_id = ?2), 0)
                            ORDER BY rollout_ordinal DESC LIMIT 9
                            """)
                    }
                    if let priorTurns {
                        bind(id, to: priorTurns)
                        bindValue(observed.id, to: priorTurns, index: 2)
                        while try step(priorTurns) {
                            if let prior = sqlTurn(priorTurns) { sql.append(prior) }
                        }
                        sql.reverse()
                        // Preserve the exact observed completion even when the
                        // latest bounded page was filled by intervening turns.
                        if sql.count == 9, sql.first?.id != observed.id,
                           let row = try lookupTurn(observed.id, in: id), let anchor = sqlTurn(row) {
                            sql.insert(anchor, at: 0)
                        }
                    }
                }
                let prior = intermediateTurns(observed: observed, latest: latest, projected: sql,
                    recovered: recovery?.turns ?? [])
                for turn in prior {
                    guard turn.started > 0, turn.started <= futureLimit, (turn.completed ?? 0) <= futureLimit,
                          !legacy || turn.started >= legacyCutoff,
                          knownHistory || (turn.hasRootUserStart && turn.started >= cutoff) else { continue }
                    let wasRead = string(thread, 6) == turn.id && string(thread, 5) == nil
                    if wasRead { result.previousReadTurnIDs[id] = turn.id }
                    result.previousTurns.append(ThreadActivity(id: id,
                        title: title, runtime: "idle",
                        latestTurn: ThreadTurnState(key: turn.id, id: turn.id, status: turn.status,
                            startedAtMs: turn.started * 1000),
                        unread: turn.status == "completed" && !wasRead, updatedAt: turn.completed ?? now.timeIntervalSince1970))
                }
            }
            let read = !active && string(thread, 6) == turnID && string(thread, 5) == nil
            if read { result.readIDs.insert(id) }
            var row = ThreadActivity(id: id, title: title,
                runtime: active ? "active" : "idle",
                latestTurn: ThreadTurnState(key: turnID, id: turnID, status: status, startedAtMs: started * 1000),
                unread: !active && status == "completed" && string(thread, 6) == turnID && string(thread, 5) != nil,
                updatedAt: max(started, completed ?? stateUpdatedAt))
            // A quiet turn can keep its row animation without confirming events.
            // A deferred read may still be hiding a completion in the unread suffix.
            row.stateConfirmed = !active || (!deferred && now.timeIntervalSince1970 - stateUpdatedAt <= 120)
            row.isQuietHistoryTurn = active && completed == nil && !deferred && !row.stateConfirmed
            result.activities.append(row)
            if !knownHistory { result.resumedIDs.insert(id) }
        }
        if resumedCandidates == nil {
            let ownership = principal == .apiKey ? apiKeyThread : """
                (t.creator_user_id = ? AND t.creator_account_id = ?)
                    OR (t.creator_user_id IS NULL AND t.creator_account_id IS NULL)
                """
            let candidates = try prepare(state, selectThread + """
                 WHERE \(eligible) AND (\(ownership))
                 ORDER BY t.recency_at_ms DESC LIMIT 108
                """)
            defer { sqlite3_finalize(candidates) }
            if case let .chatGPT(userID, accountID) = principal {
                bindValue(userID, to: candidates, index: 1)
                bindValue(accountID, to: candidates, index: 2)
            }
            // Eight spare candidates let empty or ineligible rows fall through
            // without paging through the entire database.
            while result.activities.count < 100, try step(candidates) { try collect(candidates) }

            if hasOriginator, case let .chatGPT(userID, accountID) = principal {
                let resumed = try prepare(state, selectThread + """
                     WHERE \(recentForeignDesktop) ORDER BY t.updated_at DESC LIMIT 16
                    """)
                defer { sqlite3_finalize(resumed) }
                bindValue(userID, to: resumed, index: 1)
                bindValue(accountID, to: resumed, index: 2)
                sqlite3_bind_double(resumed, 3, now.timeIntervalSince1970 - 120)
                let limit = result.activities.count + 8
                while result.activities.count < limit, try step(resumed) { try collect(resumed) }
            }
        }

        let remaining = (resumedCandidates ?? retainingIDs.union(retryIDs)).subtracting(seen)
        if !remaining.isEmpty {
            let retained = try prepare(state, selectThread + " WHERE t.id = ?")
            defer { sqlite3_finalize(retained) }
            for id in remaining {
                bind(id, to: retained)
                if try step(retained) { try collect(retained) }
                else if retainingIDs.contains(id) { result.archivedIDs.insert(id) }
            }
        }
        rollout.staleHistoryProbeOffset = staleCandidateCount > staleProbeRange.upperBound ? staleProbeRange.upperBound : 0
        rollout.deferredHistoryIDs = pendingIDs
        return result
    }

    struct TerminalTurn {
        let id: String
        let status: String
        let endedAt: Double?
        let wasRead: Bool
    }

    /// A healthy socket can lose one thread's final patch. Probe only the
    /// observed keys, without running discovery or opening rollout files.
    static func terminalTurns(home: URL, principal: CodexActivityPrincipal,
                              observed: [String: String]) throws -> [String: TerminalTurn] {
        guard !observed.isEmpty else { return [:] }
        let state = try open(home.appendingPathComponent("state_5.sqlite"))
        defer { sqlite3_close(state) }
        let history = try open(home.appendingPathComponent("thread_history_1.sqlite"))
        defer { sqlite3_close(history) }
        let ownership = principal == .apiKey ? apiKeyThread : "t.creator_user_id = ? AND t.creator_account_id = ?"
        let owner = try prepare(state, """
            SELECT r.first_unread_turn, r.last_published_turn
            FROM threads t LEFT JOIN thread_read_receipts r ON r.thread_id = t.id
            WHERE t.id = ? AND \(ownership)
              AND t.archived = 0 AND t.source = 'vscode' AND t.history_mode = 'paginated'
            """)
        defer { sqlite3_finalize(owner) }
        let turn = try prepare(history, """
            SELECT status, completed_at FROM thread_turns WHERE thread_id = ? AND turn_id = ?
              AND status IN ('completed', 'failed', 'interrupted')
            """)
        defer { sqlite3_finalize(turn) }
        var results = [String: TerminalTurn]()
        for (id, turnID) in observed {
            bind(id, to: owner)
            if case let .chatGPT(userID, accountID) = principal {
                bindValue(userID, to: owner, index: 2)
                bindValue(accountID, to: owner, index: 3)
            }
            guard try step(owner) else { continue }
            bind(id, to: turn)
            bindValue(turnID, to: turn, index: 2)
            if try step(turn), let status = string(turn, 0) {
                results[id] = TerminalTurn(id: turnID, status: status,
                    endedAt: sqlite3_column_type(turn, 1) == SQLITE_NULL ? nil : sqlite3_column_double(turn, 1),
                    wasRead: string(owner, 0) == nil && string(owner, 1) == turnID)
            }
        }
        return results
    }

    private static func recentlyModifiedSize(_ path: String, sessionsPrefix: String, now: Date) -> Int64? {
        // This hint never admits a turn. The rollout reader checks the
        // canonical path and the opened descriptor before trusting any events.
        guard path.hasPrefix(sessionsPrefix), path.hasSuffix(".jsonl"), !path.contains("/../") else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        let age = now.timeIntervalSince1970 - modified
        return age >= -5 && age <= 120 ? info.st_size : nil
    }

    private static func sqlTurn(_ statement: OpaquePointer) -> CodexRolloutActivity.Turn? {
        guard let id = string(statement, 0), let status = string(statement, 1),
              ["inProgress", "completed", "failed", "interrupted"].contains(status),
              sqlite3_column_type(statement, 2) != SQLITE_NULL else { return nil }
        return CodexRolloutActivity.Turn(id: id, status: status, started: sqlite3_column_double(statement, 2),
            completed: sqlite3_column_type(statement, 3) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 3))
    }

    private static func intermediateTurns(observed: ThreadTurnState, latest: CodexRolloutActivity.Turn,
                                          projected: [CodexRolloutActivity.Turn],
                                          recovered: [CodexRolloutActivity.Turn]) -> [CodexRolloutActivity.Turn] {
        // SQL starts at the observed ordinal. The file can contain earlier
        // entries, or lose its anchor at the edge of the bounded recovery tail.
        let fileEnd = recovered.firstIndex { $0.id == latest.id } ?? recovered.endIndex
        let fileStart = recovered[..<fileEnd].firstIndex { $0.id == observed.id }
        let file = recovered[(fileStart ?? 0)..<fileEnd].filter {
            fileStart != nil || $0.started * 1000 > observed.startedAtMs
        }
        let hasSQLAnchor = projected.contains { $0.id == observed.id }
        let sql = projected.prefix { $0.id != latest.id }.filter {
            hasSQLAnchor || $0.started * 1000 > observed.startedAtMs
        }
        var suffix = file[...]
        var ordered: [CodexRolloutActivity.Turn] = []
        for row in sql {
            // A shared ID anchors the two ordered slices even when several
            // distinct turns started in the same second.
            if let index = suffix.firstIndex(where: { $0.id == row.id }) {
                ordered += suffix[..<index]
                ordered.append(row.status == "inProgress" ? suffix[index] : row)
                suffix = suffix.suffix(from: index + 1)
            } else { ordered.append(row) }
        }
        ordered += suffix
        return ordered.filter {
            $0.status != "inProgress" && $0.started <= latest.started
                && ($0.id != observed.id || observed.status == "inProgress")
        }.sorted { $0.started < $1.started }
    }

    private static func open(_ url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            throw ReadError.unavailable
        }
        sqlite3_busy_timeout(db, 100)
        return db
    }

    private static func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            if let statement { sqlite3_finalize(statement) }
            throw ReadError.unsupportedSchema
        }
        return statement
    }

    private static func step(_ statement: OpaquePointer) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw ReadError.unavailable
        }
    }

    private static func string(_ statement: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_text(statement, index).map { String(cString: $0) }
    }

    private static func bind(_ id: String, to statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        bindValue(id, to: statement, index: 1)
    }

    private static func bindValue(_ value: String, to statement: OpaquePointer, index: Int32) {
        _ = value.withCString { sqlite3_bind_text(statement, index, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
    }
}
