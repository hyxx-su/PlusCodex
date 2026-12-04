import Foundation
import AppKit
import Darwin
import SQLite3
import CryptoKit

enum ThreadRecordScope {
    static func activityAccount(_ account: String, _ principal: CodexActivityPrincipal) -> String {
        // User/workspace IDs are case-sensitive, unlike the quota email.
        let parts = [account.lowercased(), principal.userID, principal.accountID]
        let bytes = parts.map { "\($0.utf8.count):\($0)" }.joined().utf8
        return SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    static func key(_ account: String) -> String {
        SHA256.hash(data: Data(account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

enum ThreadRecoveryPolicy {
    static func shouldRefreshReadState(runtime: String?, unread: Bool?, awaitingSnapshot: Bool,
                                       recoveryDue: Bool) -> Bool {
        // A subscribed thread may never have received its first snapshot. Treat
        // missing runtime metadata as recoverable, not as an idle/read thread.
        if awaitingSnapshot || runtime == nil { return recoveryDue }
        return runtime == "idle" && unread == true
    }

    static func shouldRetain(waitingSince: Date?, now: Date) -> Bool {
        waitingSince.map { now.timeIntervalSince($0) < 300 } ?? true
    }
}

enum ThreadAttentionKind: Hashable {
    case approval
    case answer
    case mcp
    case appApproval

    var isApproval: Bool { self == .approval || self == .appApproval }
}

struct PendingThreadRequest: Hashable {
    let localID: String
    let kind: ThreadAttentionKind
    let turnID: String?

    init(identity: String, kind: ThreadAttentionKind, turnID: String? = nil) {
        localID = identity
        self.kind = kind
        self.turnID = turnID
    }

    var identity: String { identity(in: turnID) }

    func identity(in turnID: String?) -> String {
        guard let turnID else { return localID }
        return "\(turnID.utf8.count):\(turnID):\(localID)"
    }
}

struct ThreadTurnState: Equatable {
    let key: String
    let id: String
    var status: String
    let startedAtMs: Double

    var isTerminal: Bool { status == "completed" || status == "failed" || status == "interrupted" }

    init(key: String, id: String, status: String, startedAtMs: Double = 0) {
        self.key = key
        self.id = id
        self.status = status
        self.startedAtMs = startedAtMs
    }

    init?(key: String, value: Any) {
        guard let value = value as? [String: Any],
              let id = value["turnId"] as? String,
              let status = value["status"] as? String else { return nil }
        self.key = key
        self.id = id
        self.status = status
        startedAtMs = (value["turnStartedAtMs"] as? NSNumber)?.doubleValue ?? 0
    }
}

struct ThreadActivity: Equatable {
    let id: String
    var title: String
    var runtime: String
    var activeFlags: [String] = []
    var pendingRequests: Set<PendingThreadRequest> = []
    var latestTurn: ThreadTurnState?
    var unread: Bool
    var updatedAt: Double
    var stateConfirmed = true
    var provider: AIProvider = .codex
    var statusLabel: String {
        !stateConfirmed ? L10n.text("작업 상태 확인 불가")
            : isRunning ? L10n.text("작업 중") : L10n.text("완료 · 미확인")
    }

    private static func normalizedRuntime(_ runtime: String) -> String {
        runtime
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
    }

    static func isApprovalWaitingRuntime(_ runtime: String) -> Bool {
        let normalized = normalizedRuntime(runtime)
        return normalized == "waitingonapproval"
            || normalized == "waitingforapproval"
            || normalized == "waitingonpermission"
            || normalized == "waitingforpermission"
            || normalized == "awaitingapproval"
    }

    var hasApprovalFlag: Bool {
        Self.isApprovalWaitingRuntime(runtime)
            || activeFlags.contains(where: Self.isApprovalWaitingRuntime)
    }
    var isWaitingForApproval: Bool {
        hasApprovalFlag || pendingRequests.contains(where: { $0.kind.isApproval })
    }
    // The runtime can become idle before the corresponding turn status arrives.
    var hasUnfinishedIdleTurn: Bool { runtime == "idle" && latestTurn?.isTerminal == false }

    var isRunning: Bool {
        runtime == "active" || hasUnfinishedIdleTurn || isWaitingForApproval || !pendingRequests.isEmpty
    }
    var isVisible: Bool { isRunning || (runtime == "idle" && unread) }
    var url: URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        switch provider {
        case .gemini:
            return URL(string: "antigravity://conversations/\(id)")
        case .codex, .claude, .grok:
            return URL(string: "codex://threads/\(id)")
        }
    }
}

struct ThreadTurnResult {
    enum Kind { case completed, failed }
    let activity: ThreadActivity
    let kind: Kind
}

/// A terminal turn status distinguishes failures from successful completion.
/// For older snapshots without turn history, keep the existing active-to-idle fallback.
struct CompletionTracker {
    private struct TurnRecord: Codable {
        let thread: String
        let turn: String
        let running: Bool
        let notified: Bool
        let savedAt: Date
    }
    private let defaults: UserDefaults?
    private var savedTurns: [String: TurnRecord] = [:]
    private var needsPersistence = false
    private let storageKey: String
    private var previous: [String: ThreadActivity] = [:]
    private var notifiedTurnIDs: [String: Set<String>] = [:]
    private let sessionStartedAtMs = Date().timeIntervalSince1970 * 1000

    init(defaults: UserDefaults? = nil, account: String = "test-local") {
        self.defaults = defaults
        storageKey = "threadCompletionTurns.v2." + ThreadRecordScope.key(account)
        if let data = defaults?.data(forKey: storageKey),
           let records = try? JSONDecoder().decode([String: TurnRecord].self, from: data) {
            savedTurns = records.filter { Date().timeIntervalSince($0.value.savedAt) < 30 * 86400 }
            needsPersistence = savedTurns.count != records.count
            for record in savedTurns.values where record.notified {
                notifiedTurnIDs[record.thread, default: []].insert(record.turn)
            }
        }
    }

    /// Called once a live transition or an ordered history interval proves the outcome.
    /// The next update flushes all records from the same snapshot together.
    mutating func recordTerminal(_ activity: ThreadActivity, now: Date) -> ThreadTurnResult? {
        guard let turn = activity.latestTurn, turn.isTerminal,
              notifiedTurnIDs[activity.id, default: []].insert(turn.id).inserted else { return nil }
        savedTurns[activity.id + ":" + turn.id] = TurnRecord(thread: activity.id, turn: turn.id,
            running: false, notified: true, savedAt: now)
        needsPersistence = true
        switch turn.status {
        case "completed": return ThreadTurnResult(activity: activity, kind: .completed)
        case "failed": return ThreadTurnResult(activity: activity, kind: .failed)
        default: return nil // Interrupted turns are recorded without an alert.
        }
    }

    mutating func update(_ rows: [ThreadActivity], connected: Bool, now: Date = Date(), retainingIDs: Set<String> = []) -> [ThreadTurnResult] {
        guard connected else {
            // Only identified turns can be reconciled safely across a gap.
            previous = previous.filter { $0.value.latestTurn != nil }
            return []
        }
        var results: [ThreadTurnResult] = []
        for activity in rows {
            let prior = previous[activity.id]
            let waitingForInput = activity.isWaitingForApproval || !activity.pendingRequests.isEmpty
            let becameIdle = prior?.isRunning == true && activity.runtime == "idle" && !activity.isRunning
            if let turn = activity.latestTurn {
                let key = activity.id + ":" + turn.id
                let sameTurn = prior?.latestTurn?.id == turn.id
                let observedRunningTurn = sameTurn
                    && prior?.latestTurn?.status == "inProgress"
                    || ((activity.unread || sameTurn) && savedTurns[key]?.running == true)
                let firstObservedRecentTerminalTurn = prior?.latestTurn?.id != turn.id
                    && turn.startedAtMs >= sessionStartedAtMs
                    && turn.startedAtMs <= now.timeIntervalSince1970 * 1000
                    && now.timeIntervalSince1970 * 1000 - turn.startedAtMs <= 120_000
                    && turn.isTerminal
                let observedTurn = observedRunningTurn || firstObservedRecentTerminalTurn
                // Runtime and turn patches can arrive separately. An outstanding
                // request is not completion, even if a terminal turn is present.
                let terminalResolved = !waitingForInput && (turn.status != "completed" || !activity.isRunning)
                if observedTurn, terminalResolved, let result = recordTerminal(activity, now: now) {
                    results.append(result)
                }
                let notified = notifiedTurnIDs[activity.id, default: []].contains(turn.id)
                // Preserve observed work until the conflicting input/runtime
                // state clears, so an open (already-read) chat still notifies once.
                let running = turn.status == "inProgress"
                    || (!notified && observedTurn
                        && !terminalResolved && ["completed", "failed"].contains(turn.status))
                if savedTurns[key]?.running != running || savedTurns[key]?.notified != notified {
                    savedTurns[key] = TurnRecord(thread: activity.id, turn: turn.id, running: running,
                                                 notified: notified, savedAt: now)
                    needsPersistence = true
                }
            } else if becameIdle, prior?.latestTurn == nil {
                results.append(ThreadTurnResult(activity: activity, kind: .completed))
            }
            previous[activity.id] = activity
        }
        previous = previous.filter { id, _ in retainingIDs.contains(id) || rows.contains(where: { $0.id == id }) }
        let retainedTurns = savedTurns.filter { now.timeIntervalSince($0.value.savedAt) < 30 * 86400 }
        if retainedTurns.count != savedTurns.count {
            savedTurns = retainedTurns
            needsPersistence = true
        }
        // Encoding the same dictionary can reorder JSON keys and trigger a new
        // preferences write on every stream patch. Persist actual record changes;
        // keep the flag set if encoding fails so a later update can retry.
        if needsPersistence, let defaults, let data = try? JSONEncoder().encode(savedTurns) {
            if defaults.data(forKey: storageKey) != data { defaults.set(data, forKey: storageKey) }
            needsPersistence = false
        }
        return results
    }
}

struct ThreadAttentionEvent {
    let activity: ThreadActivity
    let kind: ThreadAttentionKind
    var requestIdentity: String? = nil
}

/// Request IDs prevent repeat alerts, including after an IPC reconnect. Give an
/// approval flag a brief chance to acquire its request identity before falling
/// back to a generic approval notification.
struct AttentionTracker {
    private struct State {
        var turnID: String?
        var waitingForApproval = false
        var fallbackDeadline: TimeInterval?
        var unidentifiedFallback = false
        var notifiedIDs: Set<String> = []
    }
    private var previous: [String: State] = [:]
    private var nextFallbackDeadline: TimeInterval?
    var hasPendingFallback: Bool { nextFallbackDeadline != nil }

    func pollTimeout(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int32 {
        guard let deadline = nextFallbackDeadline else { return 1000 }
        return Int32(ceil(max(0, min(1, deadline - now)) * 1000))
    }

    mutating func update(_ rows: [ThreadActivity], connected: Bool,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [ThreadAttentionEvent] {
        guard connected else { return [] }
        if hasPendingFallback {
            let confirmedIDs = Set(rows.map(\.id))
            for id in previous.keys where !confirmedIDs.contains(id) && previous[id]?.fallbackDeadline != nil {
                // Retain dedupe state, even when recovery briefly removes a row.
                previous[id]?.fallbackDeadline = nil
                previous[id]?.waitingForApproval = false
            }
        }
        nextFallbackDeadline = nil
        var events: [ThreadAttentionEvent] = []
        for activity in rows {
            var state = previous[activity.id] ?? State()
            if let turnID = activity.latestTurn?.id, turnID != state.turnID {
                if state.turnID == nil {
                    // The first turn metadata may arrive after the request itself.
                    for request in activity.pendingRequests where state.notifiedIDs.remove(request.localID) != nil {
                        state.notifiedIDs.insert(request.identity(in: turnID))
                    }
                } else {
                    state = State(notifiedIDs: state.notifiedIDs)
                }
                state.turnID = turnID
            }
            let currentRequests = activity.pendingRequests.filter {
                $0.turnID == nil || $0.turnID == state.turnID
            }
            for request in currentRequests.sorted(by: { $0.localID < $1.localID }) {
                let identity = request.identity(in: request.turnID ?? state.turnID)
                guard state.notifiedIDs.insert(identity).inserted else { continue }
                if request.kind.isApproval && state.unidentifiedFallback {
                    state.unidentifiedFallback = false
                } else {
                    events.append(ThreadAttentionEvent(activity: activity, kind: request.kind, requestIdentity: request.identity))
                }
            }
            if currentRequests.contains(where: { $0.kind.isApproval }) {
                state.unidentifiedFallback = false
                state.fallbackDeadline = nil
                state.waitingForApproval = true
            } else if activity.hasApprovalFlag {
                if !state.waitingForApproval {
                    state.fallbackDeadline = now + 0.5
                }
                if let deadline = state.fallbackDeadline, now >= deadline {
                    events.append(ThreadAttentionEvent(activity: activity, kind: .approval))
                    state.fallbackDeadline = nil
                    state.unidentifiedFallback = true
                }
                state.waitingForApproval = true
            } else {
                state.waitingForApproval = false
                state.fallbackDeadline = nil
                state.unidentifiedFallback = false
            }
            if let deadline = state.fallbackDeadline {
                nextFallbackDeadline = min(nextFallbackDeadline ?? deadline, deadline)
            }
            previous[activity.id] = state
        }
        return events
    }
}

/// Keep completed rows visible even when Codex's unread flag disagrees with what
/// the user has actually opened. Opening a completed row acknowledges it.
struct ThreadActivityReadReceipts {
    private struct Receipt: Codable {
        let turn: String
        let updatedAt: Double
        let savedAt: Date
    }
    private let defaults: UserDefaults?
    private var receipts: [String: Receipt] = [:]
    private let storageKey: String
    private var opened: [String: Double] = [:]
    private var openedTurns: [String: String] = [:]
    private var pendingCompletions: [String: ThreadActivity] = [:]

    init(defaults: UserDefaults? = nil, account: String = "test-local") {
        self.defaults = defaults
        storageKey = "threadReadReceipts.v2." + ThreadRecordScope.key(account)
        if let data = defaults?.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([String: Receipt].self, from: data) {
            receipts = saved.filter { Date().timeIntervalSince($0.value.savedAt) < 30 * 86400 }
            opened = receipts.mapValues(\.updatedAt)
            openedTurns = receipts.mapValues(\.turn)
        }
    }

    private mutating func persist() {
        receipts = receipts.filter { Date().timeIntervalSince($0.value.savedAt) < 30 * 86400 }
        if let data = try? JSONEncoder().encode(receipts) { defaults?.set(data, forKey: storageKey) }
    }

    private func followsReceipt(_ activity: ThreadActivity, openedAt: Double) -> Bool {
        // SQL may give consecutive turns the same second. The receipt names
        // just one turn; older timestamps still reject delayed snapshots.
        if activity.updatedAt == openedAt, let readTurn = openedTurns[activity.id],
           let turn = activity.latestTurn { return turn.id != readTurn }
        return activity.updatedAt > openedAt
    }

    mutating func markCompleted(_ activity: ThreadActivity) {
        if let turn = activity.latestTurn?.id, openedTurns[activity.id] == turn { return }
        // A delayed completion must not undo an explicit acknowledgement.
        if let openedAt = opened[activity.id], !followsReceipt(activity, openedAt: openedAt) { return }
        var completed = activity
        completed.runtime = "idle"
        completed.activeFlags = []
        completed.pendingRequests = []
        pendingCompletions[activity.id] = completed
        opened.removeValue(forKey: activity.id)
    }

    mutating func acknowledge(_ activity: ThreadActivity) {
        guard activity.stateConfirmed, activity.runtime == "idle", !activity.isRunning else { return }
        pendingCompletions.removeValue(forKey: activity.id)
        opened[activity.id] = activity.updatedAt
        openedTurns[activity.id] = activity.latestTurn?.id
        if let turn = activity.latestTurn?.id {
            receipts[activity.id] = Receipt(turn: turn, updatedAt: activity.updatedAt, savedAt: Date())
            persist()
        }
    }

    mutating func forget(_ id: String) {
        opened.removeValue(forKey: id)
        openedTurns.removeValue(forKey: id)
        pendingCompletions.removeValue(forKey: id)
        receipts.removeValue(forKey: id)
        persist()
    }

    /// Acknowledge a completed row when Codex reports that it was read outside
    /// the PlusCodex menu. Keep the timestamp guard so a stale unread snapshot
    /// cannot immediately restore the row after the read-state event.
    mutating func acknowledgeExternally(_ activity: ThreadActivity) {
        acknowledge(activity)
    }

    mutating func visibleRows(_ rows: [ThreadActivity]) -> [ThreadActivity] {
        for row in rows {
            if !row.stateConfirmed { pendingCompletions.removeValue(forKey: row.id) }
            let sameReadTurn = row.latestTurn.map { openedTurns[row.id] == $0.id } ?? false
            let followsRead = opened[row.id].map { followsReceipt(row, openedAt: $0) } ?? false
            if !sameReadTurn && (row.isRunning || followsRead) {
                opened.removeValue(forKey: row.id)
                openedTurns.removeValue(forKey: row.id)
                if receipts.removeValue(forKey: row.id) != nil { persist() }
            }
            guard row.isRunning, let pending = pendingCompletions[row.id] else { continue }
            let pendingTurnID = pending.latestTurn?.id
            if pendingTurnID == nil || row.latestTurn?.id != pendingTurnID {
                pendingCompletions.removeValue(forKey: row.id)
            }
        }

        var merged = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        for (id, activity) in pendingCompletions where merged[id] == nil {
            merged[id] = activity
        }
        return merged.values
            .filter { $0.isVisible || pendingCompletions[$0.id] != nil }
            .filter { opened[$0.id] == nil || $0.isRunning }
            .sorted {
                if $0.isRunning != $1.isRunning { return $0.isRunning }
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id < $1.id
            }
    }
}

/// Read-only adapter for the installed desktop app's versioned local IPC protocol.
/// No tokens, message bodies, or read-state changes are persisted by this app.
final class ThreadActivityMonitor {
    // Long-running threads can carry large tool outputs in their first snapshot.
    // Keep a hard limit, but do not discard ordinary large conversations before
    // their small runtime-status fields can be read.
    private static let maximumBufferedFrameSize = 128 * 1024 * 1024
    private static let maximumDiscardedFrameSize = 256 * 1024 * 1024
    private let queue = DispatchQueue(label: "local.codexquota.activity", qos: .utility)
    private let onUpdate: ([ThreadActivity], Bool) -> Void
    private var socketFD: Int32 = -1
    private var clientID = ""
    private var pending = Data()
    private var snapshotRequests: [String: Date] = [:]
    private static let turnProbeInterval: TimeInterval = 10
    private var turnProbes: [String: (turnID: String, due: TimeInterval)] = [:]
    private var recoveredTurns: [String: CodexHistoryActivity.TerminalTurn] = [:]
    private var candidateDatabase: OpaquePointer?
    private var candidateDatabaseIdentity: String?
    private var discardedFrameBytesRemaining = 0
    private var followed = Set<String>()
    private var activities: [String: ThreadActivity] = [:]
    private var owners: [String: String] = [:]
    private var revisions: [String: Int] = [:]
    private var requestSlots: [String: [IPCRequestSlot]] = [:]
    private var lastPublished: [ThreadActivity] = []
    private var lastConnected = false
    private var hasPublished = false
    private var usingHistoryFallback = false
    private lazy var historyChanges = CodexHistoryChangeWatcher(home: Self.codexHome)
    private var historyRollout = CodexRolloutActivity()
    private var resumeRollout = CodexRolloutActivity()
    private var resumedIDs: Set<String> = []
    private var completionTracker = CompletionTracker()
    private let accountLock = NSLock()
    private var requestedAccount: String?
    private var activeAccount: String?
    private var requestedPrincipal: CodexActivityPrincipal?
    private var activePrincipal: CodexActivityPrincipal?
    private var requestedGeneration: UInt64 = 0
    private var activeGeneration: UInt64 = 0
    private var lastRequestedPrincipal: CodexActivityPrincipal?
    private var requestedIdentityGeneration: UInt64 = 0
    private var activeIdentityGeneration: UInt64 = 0
    private var requestedLegacyNotBefore: Date?
    private var legacyHistoryNotBefore: Date?
    private typealias AccountEvent = (ThreadActivityMonitor) -> Void
    // Two normal quota polls cover a brief account/read gap. A long outage
    // must not accumulate closures or replay old banners when it ends.
    private static let deferredLifetime: TimeInterval = 120
    private static let maximumDeferredBatches = 128
    private let eventClock: () -> Date
    private var deferredEvents: [(expires: Date, deliver: AccountEvent)] = []
    private var awaitingSince: [String: Date] = [:]
    func selectAccount(_ account: String?, principal: CodexActivityPrincipal? = nil) {
        accountLock.lock()
        if requestedAccount != account || requestedPrincipal != principal { requestedGeneration &+= 1 }
        // Missing optional metadata suspends history reads, but is not a new
        // identity. Remember real switches even if A -> B -> A occurs between polls.
        let emailChanged = requestedAccount != account
        if emailChanged || (principal != nil && principal != lastRequestedPrincipal) {
            if requestedAccount != nil && (emailChanged || lastRequestedPrincipal != nil) {
                requestedLegacyNotBefore = Date()
            }
            requestedIdentityGeneration &+= 1
            deferredEvents.removeAll()
            lastRequestedPrincipal = principal
        }
        requestedAccount = account
        requestedPrincipal = principal
        let now = eventClock()
        deferredEvents.removeAll { $0.expires <= now }
        let ready = principal == nil ? [] : deferredEvents
        if !ready.isEmpty { deferredEvents.removeAll() }
        accountLock.unlock()
        // Selection and callbacks both run on the main thread, after the UI has
        // selected its receipt store. Resume only events from this identity.
        for event in ready { event.deliver(self) }
    }

    private func deliverAccountEvent(_ event: @escaping AccountEvent) {
        let identity = activeIdentityGeneration
        let generation = activeGeneration
        let expires = eventClock().addingTimeInterval(Self.deferredLifetime)
        RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) { [weak self] in
            guard let self else { return }
            self.accountLock.lock()
            let current = identity == self.requestedIdentityGeneration
            let suspended = self.requestedAccount != nil && self.requestedPrincipal == nil
            let now = self.eventClock()
            let fresh = self.requestedGeneration == generation || expires > now
            // A legacy account that has never supplied a principal has no
            // verified identity to which a withheld callback could return.
            if current && suspended && self.lastRequestedPrincipal != nil && expires > now {
                self.deferredEvents.removeAll { $0.expires <= now }
                if self.deferredEvents.count == Self.maximumDeferredBatches { self.deferredEvents.removeFirst() }
                self.deferredEvents.append((expires, event))
            }
            self.accountLock.unlock()
            if current && !suspended && fresh { event(self) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func accountIsCurrent(_ account: String?, generation: UInt64) -> Bool {
        accountLock.lock()
        defer { accountLock.unlock() }
        return requestedAccount == account && requestedGeneration == generation
    }

    private func synchronizeAccount() {
        accountLock.lock()
        let account = requestedAccount
        let principal = requestedPrincipal
        let generation = requestedGeneration
        let recordPrincipal = lastRequestedPrincipal
        let identityGeneration = requestedIdentityGeneration
        let boundary = requestedLegacyNotBefore
        accountLock.unlock()
        guard generation != activeGeneration else { return }
        let identityChanged = identityGeneration != activeIdentityGeneration
        legacyHistoryNotBefore = boundary
        activeAccount = account
        activePrincipal = principal
        activeGeneration = generation
        activeIdentityGeneration = identityGeneration
        hasPublished = false
        guard identityChanged else { return }
        turnProbes.removeAll()
        recoveredTurns.removeAll()
        historyRollout = CodexRolloutActivity()
        resumeRollout = CodexRolloutActivity()
        resumedIDs.removeAll()
        if let account, let recordPrincipal {
            let scope = ThreadRecordScope.activityAccount(account, recordPrincipal)
            completionTracker = CompletionTracker(defaults: .standard, account: scope)
        } else {
            completionTracker = CompletionTracker()
        }
        attentionTracker = AttentionTracker()
        activities.removeAll()
        lastPublished.removeAll()
        lastConnected = false
        hasPublished = false
        awaitingSnapshots.removeAll()
        awaitingSince.removeAll()
        owners.removeAll()
        revisions.removeAll()
        requestSlots.removeAll()
        followed.removeAll()
        pendingReadActivities.removeAll()
        snapshotRequests.removeAll()
    }
    private var attentionTracker = AttentionTracker()
    private var pendingReadActivities: [String: ThreadActivity] = [:]
    private var awaitingSnapshots = Set<String>()
    private var lastReadRefresh = Date.distantPast
    var onArchive: ((String) -> Void)?
    var onCompletion: ((ThreadActivity) -> Void)?
    var onFailure: ((ThreadActivity) -> Void)?
    var onAttention: ((ThreadAttentionEvent) -> Void)?
    var onRead: ((ThreadActivity) -> Void)?
    var onCompatibilityChanged: ((Bool) -> Void)?

    init(eventClock: @escaping () -> Date = Date.init, onUpdate: @escaping ([ThreadActivity], Bool) -> Void) {
        self.eventClock = eventClock
        self.onUpdate = onUpdate
    }

    // Keep slots for unrecognized and completed requests as well so an IPC
    // index remains meaningful. Never retain arguments or question bodies.
    private struct IPCRequestSlot {
        let request: PendingThreadRequest?
        var completed: Bool
        var pending: PendingThreadRequest? { completed ? nil : request }
    }
    private static let maximumRequestSlots = 256

    private static func requestSlot(_ object: [String: Any], turnID: String?) -> IPCRequestSlot {
        let request = projectedRequest(object, turnID: turnID)
        return IPCRequestSlot(request: request, completed: object["completed"] as? Bool == true)
    }

    static func pendingRequests(in requests: [[String: Any]], turnID: String? = nil) -> Set<PendingThreadRequest> {
        Set(requests.lazy.map { requestSlot($0, turnID: turnID) }.compactMap(\.pending))
    }

    private static func projectedRequest(_ request: [String: Any], turnID: String?) -> PendingThreadRequest? {
        guard let method = request["method"] as? String, let id = request["id"] else { return nil }
        let kind: ThreadAttentionKind
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
             "item/permissions/requestApproval": kind = .approval
        case "mcpServer/elicitation/request": kind = .mcp
        case "tool/requestUserInput", "item/tool/requestUserInput":
            kind = isAppApproval(request) ? .appApproval : .answer
        default: return nil
        }
        return PendingThreadRequest(identity: "\(method):\(id)", kind: kind, turnID: turnID)
    }

    private static func applyRequestPatch(_ patch: [String: Any], path: [Any], turnID: String?,
                                          to slots: inout [IPCRequestSlot]) -> Bool {
        let operation = (patch["op"] as? String ?? patch["type"] as? String ?? "replace").lowercased()
        let index = path[1] as? Int ?? (path[1] as? String).flatMap { $0 == "-" && operation == "add" ? slots.count : Int($0) }
        guard let index, index >= 0 else { return false }
        if path.count == 2 {
            if operation == "remove", slots.indices.contains(index) { slots.remove(at: index); return true }
            guard let value = patch["value"] as? [String: Any],
                  value["id"] is String || value["id"] is NSNumber, value["method"] is String else { return false }
            if operation == "add", index <= slots.count, slots.count < maximumRequestSlots {
                slots.insert(requestSlot(value, turnID: turnID), at: index)
                return true
            }
            if operation == "replace", slots.indices.contains(index) {
                slots[index] = requestSlot(value, turnID: turnID)
                return true
            }
        } else if path.count == 3, path[2] as? String == "completed", slots.indices.contains(index) {
            if operation == "remove" { slots[index].completed = false; return true }
            if ["add", "replace"].contains(operation), let completed = patch["value"] as? Bool {
                slots[index].completed = completed
                return true
            }
        }
        return false
    }

    private static func isAppApproval(_ request: [String: Any]) -> Bool {
        // Connector approval and ordinary questions share requestUserInput.
        // Prefer app metadata, then recognize the approval-specific choices.
        let params = request["params"] as? [String: Any] ?? [:]
        if ["appContext", "connectorId", "pluginId", "mcpToolCall", "appName"].contains(where: {
            request[$0] != nil || params[$0] != nil
        }) { return true }
        let questions = params["questions"] as? [[String: Any]]
            ?? request["questions"] as? [[String: Any]] ?? []
        let labels = Set(questions.flatMap { $0["options"] as? [[String: Any]] ?? [] }
            .compactMap { $0["label"] as? String }
            .map { $0.replacingOccurrences(of: " ", with: "").lowercased() })
        let accepts: Set<String> = ["accept", "allow", "allowonce", "approve", "한번만허용", "허용", "승인"]
        let declines: Set<String> = ["decline", "deny", "reject", "거부"]
        return !labels.isDisjoint(with: accepts) && !labels.isDisjoint(with: declines)
    }

    static func latestTurn(in state: [String: Any]) -> ThreadTurnState? {
        guard let history = state["turnHistory"] as? [String: Any],
              let payload = history["history"] as? [String: Any],
              let entities = payload["entitiesByKey"] as? [String: Any] else { return nil }
        return latestTurn(inEntities: entities)
    }

    private static func latestTurn(inEntities entities: [String: Any]) -> ThreadTurnState? {
        entities.compactMap { ThreadTurnState(key: $0.key, value: $0.value) }
            .max { lhs, rhs in
                lhs.startedAtMs == rhs.startedAtMs
                    ? lhs.key < rhs.key : lhs.startedAtMs < rhs.startedAtMs
            }
    }

    static func applyTurnPatch(_ patch: [String: Any], to activity: inout ThreadActivity) {
        guard let path = patch["path"] as? [Any],
              path.first as? String == "turnHistory" else { return }
        let value = patch["value"]
        if path.count == 1 {
            activity.latestTurn = value.flatMap { latestTurn(in: ["turnHistory": $0]) }
        } else if path.count == 3,
                  path[1] as? String == "history", path[2] as? String == "entitiesByKey",
                  let entities = value as? [String: Any] {
            activity.latestTurn = latestTurn(inEntities: entities)
        } else if path.count >= 4,
                  path[1] as? String == "history", path[2] as? String == "entitiesByKey",
                  let key = path[3] as? String {
            if path.count == 4, let value, let turn = ThreadTurnState(key: key, value: value),
               turn.startedAtMs >= (activity.latestTurn?.startedAtMs ?? 0) {
                activity.latestTurn = turn
            } else if path.count == 5, activity.latestTurn?.key == key,
                      path[4] as? String == "status", let status = value as? String {
                activity.latestTurn?.status = status
            }
        }
    }

    static func readStateChange(from message: [String: Any]) -> (id: String, unread: Bool)? {
        guard message["type"] as? String == "broadcast",
              message["method"] as? String == "thread-read-state-changed",
              message["version"] as? Int == 3,
              let params = message["params"] as? [String: Any],
              params["hostId"] as? String == "local",
              let id = params["conversationId"] as? String,
              let unread = params["hasUnreadTurn"] as? Bool else { return nil }
        return (id, unread)
    }

    static func refollowIDs(for message: [String: Any], followed: Set<String>, clientID: String) -> [String] {
        guard message["type"] as? String == "broadcast",
              message["version"] as? Int == 1 else { return [] }
        switch message["method"] as? String {
        case "ipc-connection-reset":
            return followed.sorted()
        case "thread-stream-following-status-requested":
            guard let params = message["params"] as? [String: Any],
                  params["hostId"] as? String == "local",
                  let id = params["conversationId"] as? String,
                  followed.contains(id),
                  let requester = message["sourceClientId"] as? String,
                  requester != clientID else { return [] }
            return [id]
        default:
            return []
        }
    }

    func start() { queue.async { self.run() } }

    private func run() {
        while true {
            do {
                try connect()
                usingHistoryFallback = false
                try send(["type": "request", "requestId": UUID().uuidString,
                          "method": "initialize", "version": 0,
                          "params": ["clientType": "codex-quota"]])
                var refreshAt = Date.distantPast
                let initializationDeadline = Date().addingTimeInterval(10)
                var bytes = [UInt8](repeating: 0, count: 65536)
                while true {
                    try autoreleasepool {
                    let subscriptions = followed
                    let generation = activeGeneration
                    synchronizeAccount()
                    if generation != activeGeneration {
                        for id in subscriptions { try follow(id, enabled: false) }
                        followed.removeAll()
                        awaitingSnapshots.formUnion(activities.keys)
                        snapshotRequests.removeAll()
                        refreshAt = .distantPast
                    }
                    if clientID.isEmpty && Date() >= initializationDeadline { throw ActivityError.connection }
                    if !clientID.isEmpty && Date() >= refreshAt {
                        try refreshCandidates()
                        refreshConnectedActivity(state: candidateDatabase, home: Self.codexHome,
                                                 desktopLaunchedAt: Self.desktopLaunchDate)
                        refreshAt = Date().addingTimeInterval(5)
                    }
                    var descriptor = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
                    // Busy streams can deliver unrelated frames continuously.
                    // A generic approval still becomes due at its own deadline.
                    var timeout = attentionTracker.pollTimeout()
                    if timeout == 0 {
                        publish(connected: true)
                        timeout = attentionTracker.pollTimeout()
                    }
                    let result = poll(&descriptor, 1, timeout)
                    if result < 0 { throw ActivityError.connection }
                    if result == 0 {
                        if attentionTracker.hasPendingFallback { publish(connected: true) }
                        return
                    }
                    let count = Darwin.read(socketFD, &bytes, bytes.count)
                    guard count > 0 else { throw ActivityError.connection }
                    pending.append(contentsOf: bytes.prefix(count))
                    while true {
                        if discardedFrameBytesRemaining > 0 {
                            let discarded = min(discardedFrameBytesRemaining, pending.count)
                            pending.removeFirst(discarded)
                            discardedFrameBytesRemaining -= discarded
                            if discardedFrameBytesRemaining > 0 { break }
                            continue
                        }
                        guard pending.count >= 4 else { break }
                        let length = pending.prefix(4).enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset * 8)) }
                        guard length > 0 else { throw ActivityError.protocolMismatch }
                        if length > Self.maximumBufferedFrameSize {
                            guard length <= Self.maximumDiscardedFrameSize else {
                                throw ActivityError.protocolMismatch
                            }
                            pending.removeFirst(4)
                            discardedFrameBytesRemaining = length
                            NSLog("PlusCodex activity monitor skipped oversized IPC frame (%lld bytes)", Int64(length))
                            continue
                        }
                        guard pending.count >= length + 4 else { break }
                        try autoreleasepool {
                            let frame = Data(pending.dropFirst(4).prefix(length))
                            pending.removeFirst(length + 4)
                            if pending.isEmpty { pending = Data() }
                            try handle(ActivityIPCDecoder.decode(frame))
                        }
                    }
                    }
                }
            } catch {
                if let candidateDatabase { sqlite3_close(candidateDatabase) }
                candidateDatabase = nil
                candidateDatabaseIdentity = nil
                if socketFD >= 0 { Darwin.close(socketFD) }
                socketFD = -1
                clientID = ""
                pending.removeAll()
                discardedFrameBytesRemaining = 0
                followed.removeAll()
                awaitingSnapshots = Set(activities.keys)
                owners.removeAll()
                revisions.removeAll()
                requestSlots.removeAll()
                pendingReadActivities.removeAll()
                snapshotRequests.removeAll()
                turnProbes.removeAll()
                recoveredTurns.removeAll()
                if runHistoryFallback() { continue }
                usingHistoryFallback = false
                publish(connected: false)
                if case ActivityError.protocolMismatch = error {
                    RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) { self.onCompatibilityChanged?(true) }
                    CFRunLoopWakeUp(CFRunLoopGetMain())
                    NSLog("PlusCodex activity monitor: unsupported IPC protocol or database schema; retrying in 60 seconds")
                    Thread.sleep(forTimeInterval: 60)
                } else {
                    Thread.sleep(forTimeInterval: 5)
                }
            }
        }
    }

    private func runHistoryFallback() -> Bool {
        let safetyPoll: TimeInterval = 2
        let retryAt = ProcessInfo.processInfo.systemUptime + 3 * safetyPoll
        repeat {
            historyChanges?.synchronizeWatches()
            guard refreshHistoryFallback() else { return false }
            let interval = min(safetyPoll, retryAt - ProcessInfo.processInfo.systemUptime)
            if interval <= 0 { return true }
            if let historyChanges { historyChanges.wait(upTo: interval) }
            else { Thread.sleep(forTimeInterval: interval) }
        } while ProcessInfo.processInfo.systemUptime < retryAt
        return true
    }

    /// Use the existing serial monitor and notification pipeline. No extra
    /// app-server process, transcript scan, or writer is started for this path.
    private func refreshHistoryFallback() -> Bool {
        synchronizeAccount()
        let account = activeAccount
        let generation = activeGeneration
        guard account != nil, let principal = activePrincipal, let launched = Self.desktopLaunchDate else { return false }
        do {
            let snapshot = try CodexHistoryActivity.read(home: Self.codexHome,
                desktopLaunchedAt: launched, principal: principal, retainingIDs: Set(activities.keys),
                observedTurns: activities.compactMapValues(\.latestTurn), legacyNotBefore: legacyHistoryNotBefore,
                rollout: historyRollout)
            guard accountIsCurrent(account, generation: generation) else { return false }
            if !usingHistoryFallback {
                NSLog("PlusCodex activity monitor: using read-only paginated history metadata")
                usingHistoryFallback = true
            }
            applyHistorySnapshot(snapshot)
            return true
        } catch { return false }
    }

    private static var desktopLaunchDate: Date? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
            .first(where: { !$0.isTerminated })?.launchDate
    }

    func refreshConnectedActivity(state: OpaquePointer?, home: URL, desktopLaunchedAt: @autoclosure () -> Date?,
                                  now: Date = Date()) {
        // Finish the same poll with owned IPC turn recovery and a single menu update.
        defer { refreshConnectedTurns(home: home) }
        guard let state, let account = activeAccount, let principal = activePrincipal else { return }
        let generation = activeGeneration
        let recent = (try? CodexHistoryActivity.recentResumeIDs(in: state, principal: principal, now: now)) ?? []
        let previous = resumedIDs.subtracting(followed)
        resumedIDs = previous
        guard !recent.isEmpty || !previous.isEmpty || !resumeRollout.deferredHistoryIDs.isEmpty else { return }
        // A verified running or unread turn can outlive the discovery window.
        // Keep the active turns first and bound both retention and deferred I/O.
        let retained = Set(previous.compactMap { activities[$0] }.filter(\.isVisible).sorted {
            if $0.isRunning != $1.isRunning { return $0.isRunning }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }.prefix(16).map(\.id))
        let ids = recent.union(retained).union(resumeRollout.deferredHistoryIDs.sorted().prefix(8)).subtracting(followed)
        var snapshot = CodexHistoryActivity.Snapshot(activities: [], readIDs: [], archivedIDs: [])
        if !ids.isEmpty, let launched = desktopLaunchedAt() {
            let observed = activities.filter { previous.contains($0.key) }.compactMapValues(\.latestTurn)
            do {
                snapshot = try CodexHistoryActivity.read(home: home, desktopLaunchedAt: launched, principal: principal,
                    retainingIDs: retained, observedTurns: observed, legacyNotBefore: legacyHistoryNotBefore,
                    resumedCandidates: ids, rollout: resumeRollout, now: now)
            } catch {
                // A busy or replaced history DB cannot acknowledge a read or
                // revoke a verified turn. Retry it without confirming the row.
                awaitingSnapshots.formUnion(previous)
                return
            }
        }
        guard accountIsCurrent(account, generation: generation) else { return }
        applyHistorySnapshot(snapshot, replacing: previous)
    }

    private func applyHistorySnapshot(_ snapshot: CodexHistoryActivity.Snapshot, replacing resumed: Set<String>? = nil) {
        let previous = activities
        let previousResumes = resumedIDs
        let rows = Dictionary(uniqueKeysWithValues: snapshot.activities.map { activity in
            var row = activity
            // A read receipt can lag behind the history transaction. Preserve a
            // locally observed result until that exact turn is acknowledged.
            if row.latestTurn?.status == "completed", !snapshot.readIDs.contains(row.id),
               let prior = previous[row.id], prior.latestTurn?.id == row.latestTurn?.id,
               prior.isRunning || prior.unread { row.unread = true }
            return (row.id, row)
        })
        if let resumed {
            for id in resumed { activities.removeValue(forKey: id) }
            activities.merge(rows) { _, verified in verified }
            awaitingSnapshots.subtract(resumed)
        } else {
            activities = rows
            awaitingSnapshots.removeAll()
        }
        resumedIDs = snapshot.resumedIDs
        if !snapshot.previousTurns.isEmpty {
            // History returns terminal turns between the observed and latest IDs in order.
            // Replaying the same final snapshot must not reopen the interval.
            var advancedThreads: Set<String> = []
            var reads = snapshot.previousReadTurnIDs
            var events: [(row: ThreadActivity, outcome: ThreadTurnResult.Kind?, read: Bool)] = []
            let now = Date()
            func record(_ row: ThreadActivity, read: Bool) {
                let outcome = completionTracker.recordTerminal(row, now: now)?.kind
                if outcome != nil || read { events.append((row, outcome, read)) }
            }
            for row in snapshot.previousTurns {
                guard row.stateConfirmed, !row.isRunning, let turn = row.latestTurn, turn.isTerminal,
                      let prior = previous[row.id]?.latestTurn, let latest = activities[row.id]?.latestTurn,
                      prior.id != latest.id, turn.id != latest.id else { continue }
                advancedThreads.insert(row.id)
                let read = reads[row.id] == turn.id
                if read { reads.removeValue(forKey: row.id) }
                record(row, read: read)
            }
            // The final turn may also have finished between the two polls. Its read
            // receipt is handled below with the final snapshot's own readIDs.
            for row in snapshot.activities where advancedThreads.contains(row.id) && row.stateConfirmed && !row.isRunning {
                record(row, read: false)
            }
            if !events.isEmpty {
                deliverAccountEvent { monitor in
                    for event in events {
                        switch event.outcome {
                        case .completed: monitor.onCompletion?(event.row)
                        case .failed: monitor.onFailure?(event.row)
                        case nil: break
                        }
                        if event.read { monitor.onRead?(event.row) }
                    }
                }
            }
        }
        awaitingSnapshots.formUnion(snapshot.activities.filter { !$0.stateConfirmed }.map(\.id))
        for row in snapshot.activities where snapshot.readIDs.contains(row.id) {
            let prior = previous[row.id]
            if prior?.latestTurn?.id != row.latestTurn?.id || prior?.isRunning == true || prior?.unread != false {
                pendingReadActivities[row.id] = row
            }
        }
        // Forget pinned titles too when a later turn no longer verifies.
        let withdrawn = previousResumes.filter { previous[$0]?.isVisible == true && rows[$0] == nil }
        let ids = snapshot.archivedIDs.union(withdrawn)
        if !ids.isEmpty {
            deliverAccountEvent { monitor in
                for id in ids { monitor.onArchive?(id) }
            }
        }
        if resumed == nil { publish(connected: true) }
    }

    func testHookHistorySnapshot(_ snapshot: CodexHistoryActivity.Snapshot) {
        synchronizeAccount()
        usingHistoryFallback = true
        applyHistorySnapshot(snapshot)
    }

    func testHookDisconnected() {
        synchronizeAccount()
        publish(connected: false)
    }

    var testHookLegacyHistoryNotBefore: Date? { legacyHistoryNotBefore }

    private func connect() throws {
        let path = Self.codexHome.appendingPathComponent("ipc/ipc.sock").path
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == getuid(),
              (info.st_mode & S_IFMT) == S_IFSOCK else { throw ActivityError.connection }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { throw ActivityError.connection }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
                path.withCString { source in _ = strlcpy(destination, source, capacity) }
            }
        }
        socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFD >= 0 else { throw ActivityError.connection }
        var noSignal: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(socketFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw ActivityError.connection }
    }

    private func send(_ object: [String: Any]) throws {
        let body = try JSONSerialization.data(withJSONObject: object)
        var length = UInt32(body.count).littleEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(body)
        try frame.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(socketFD, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                guard count > 0 else { throw ActivityError.connection }
                offset += count
            }
        }
    }

    private func follow(_ id: String, enabled: Bool) throws {
        try send(["type": "broadcast", "method": "thread-stream-following-changed", "version": 1,
                  "sourceClientId": clientID,
                  "params": ["conversationId": id, "hostId": "local", "following": enabled]])
    }

    /// A revision gap can affect every arriving patch until its snapshot arrives.
    /// Send only one recovery request in that interval, not one full history per patch.
    private func requestSnapshot(_ id: String, now: Date = Date()) throws {
        if let requested = snapshotRequests[id], now.timeIntervalSince(requested) < 30 { return }
        try follow(id, enabled: false)
        try follow(id, enabled: true)
        snapshotRequests[id] = now
    }

    private static var codexHome: URL {
        ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    private func refreshCandidates() throws {
        guard activeAccount != nil, let principal = activePrincipal else { return }
        let path = Self.codexHome.appendingPathComponent("state_5.sqlite").path
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard let inode = attributes[.systemFileNumber] as? NSNumber,
              let device = attributes[.systemNumber] as? NSNumber else { throw ActivityError.connection }
        let identity = "\(device):\(inode)"
        // Reuse the read-only connection, but reopen if the desktop replaces
        // its database. Statements are finalized each poll, releasing WAL reads.
        if candidateDatabaseIdentity != identity {
            if let candidateDatabase { sqlite3_close(candidateDatabase) }
            candidateDatabase = nil
            candidateDatabaseIdentity = nil
        }
        if candidateDatabase == nil {
            guard sqlite3_open_v2(path, &candidateDatabase, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                throw ActivityError.connection
            }
            candidateDatabaseIdentity = identity
            sqlite3_busy_timeout(candidateDatabase, 500)
        }
        let database = candidateDatabase
        var statement: OpaquePointer?
        // IPC has no principal or proof of a resumed user turn. Subscribe only
        // to exact owners; the history reader separately verifies old chats.
        let owner = "creator_user_id = ?1 AND creator_account_id = ?2"
        func bindOwner(_ statement: OpaquePointer?) {
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, principal.userID, -1, copy)
            sqlite3_bind_text(statement, 2, principal.accountID, -1, copy)
        }
        let sql = "SELECT id FROM threads WHERE archived = 0 AND \(owner) ORDER BY recency_at_ms DESC LIMIT 100"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw ActivityError.protocolMismatch }
        defer { sqlite3_finalize(statement) }
        bindOwner(statement)
        var candidates = Set<String>()
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let value = sqlite3_column_text(statement, 0) {
                let id = String(cString: value)
                if UUID(uuidString: id) != nil { candidates.insert(id) }
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw ActivityError.connection }
        // The top-100 query cannot prove that an older row was archived.
        // Resolve each retained row by ID before removing it.
        var retained: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT archived, (\(owner)) FROM threads WHERE id = ?3", -1, &retained, nil) == SQLITE_OK else {
            throw ActivityError.protocolMismatch
        }
        defer { sqlite3_finalize(retained) }
        bindOwner(retained)
        for id in activities.keys.filter({ !candidates.contains($0) && !resumedIDs.contains($0) }) {
            sqlite3_reset(retained)
            let outcome = id.withCString { pointer -> Int32 in
                sqlite3_bind_text(retained, 3, pointer, -1, nil)
                return sqlite3_step(retained)
            }
            guard outcome == SQLITE_ROW || outcome == SQLITE_DONE else { throw ActivityError.connection }
            if outcome == SQLITE_DONE || sqlite3_column_int(retained, 0) != 0 {
                activities.removeValue(forKey: id)
                awaitingSnapshots.remove(id)
                deliverAccountEvent { $0.onArchive?(id) }
            } else if sqlite3_column_int(retained, 1) == 0 {
                // History can verify a cross-account resume; an IPC broadcast cannot.
                // Retire stale IPC state if the DB now identifies another owner.
                if followed.contains(id) || owners[id] != nil { deliverAccountEvent { $0.onArchive?(id) } }
                activities.removeValue(forKey: id)
                awaitingSnapshots.remove(id)
            } else if activities[id]?.isVisible == true {
                candidates.insert(id)
            }
        }
        for id in followed.subtracting(candidates) {
            try follow(id, enabled: false)
            activities.removeValue(forKey: id)
            awaitingSnapshots.remove(id)
            owners.removeValue(forKey: id)
            revisions.removeValue(forKey: id)
            requestSlots.removeValue(forKey: id)
        }
        // Read broadcasts can be missed while the desktop changes owners/windows.
        // Refresh outstanding completed rows from the owner's authoritative snapshot.
        // Keep the previous state until it arrives; absence is not completion evidence.
        let now = Date()
        awaitingSnapshots.formIntersection(candidates)
        snapshotRequests = snapshotRequests.filter { candidates.contains($0.key) }
        let recoveryDue = now.timeIntervalSince(lastReadRefresh) >= 30
        // Completed unread rows use the existing five-second refresh. Unknown
        // states retain the slower recovery cadence to avoid repeated retries.
        for id in candidates.intersection(followed) {
            let row = activities[id].map(reportedActivity)
            guard ThreadRecoveryPolicy.shouldRefreshReadState(runtime: row?.runtime, unread: row?.unread,
                awaitingSnapshot: awaitingSnapshots.contains(id), recoveryDue: recoveryDue) else { continue }
            // Do not request another full history while one is outstanding.
            // Read broadcasts still apply immediately; a lost response retries.
            try requestSnapshot(id, now: now)
        }
        if recoveryDue { lastReadRefresh = now }
        for id in candidates.subtracting(followed) {
            // Register the wait before subscribing so a lost initial response
            // remains eligible for bounded retry on the next recovery cycle.
            awaitingSnapshots.insert(id)
            try follow(id, enabled: true)
            snapshotRequests[id] = now
        }
        followed = candidates
    }

    private func observeStreamTurn(_ row: ThreadActivity, revisionChanged: Bool) {
        let id = row.id
        guard let turn = row.latestTurn, !turn.id.isEmpty,
              row.pendingRequests.isEmpty, !row.isWaitingForApproval,
              row.runtime == "active" || row.runtime == "idle" else {
            turnProbes[id] = nil
            recoveredTurns[id] = nil
            return
        }
        if let terminal = recoveredTurns[id], turn.id == terminal.id,
           turn.status == "inProgress" || (turn.status == terminal.status && row.runtime == "active") {
            return
        }
        recoveredTurns[id] = nil
        // A completed turn with a still-active runtime can be the preceding
        // turn of a new task. Require that we saw this exact turn in progress.
        let unresolved = turn.status == "inProgress" || (turnProbes[id]?.turnID == turn.id
            && row.runtime == "active" && turn.status == "completed")
        if !unresolved {
            turnProbes[id] = nil
        } else if revisionChanged || turnProbes[id]?.turnID != turn.id {
            turnProbes[id] = (turn.id, ProcessInfo.processInfo.systemUptime + Self.turnProbeInterval)
        }
    }

    // Keep the IPC projection intact: a later revision may start another turn
    // without repeating the runtime field that was already active on the wire.
    private func reportedActivity(_ activity: ThreadActivity) -> ThreadActivity {
        guard let terminal = recoveredTurns[activity.id], activity.latestTurn?.id == terminal.id else {
            return activity
        }
        var row = activity
        row.runtime = "idle"
        row.latestTurn?.status = terminal.status
        if let endedAt = terminal.endedAt { row.updatedAt = max(row.updatedAt, endedAt) }
        return row
    }

    func refreshConnectedTurns(home: URL, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        defer { publish(connected: true) }
        turnProbes = turnProbes.filter { followed.contains($0.key) }
        recoveredTurns = recoveredTurns.filter { followed.contains($0.key) }
        guard let account = activeAccount, let principal = activePrincipal else { return }
        let generation = activeGeneration
        var due = [String: String]()
        for (id, probe) in turnProbes where now >= probe.due && !awaitingSnapshots.contains(id) {
            due[id] = probe.turnID
        }
        guard !due.isEmpty, accountIsCurrent(account, generation: generation) else { return }
        for (id, turnID) in due { turnProbes[id] = (turnID, now + Self.turnProbeInterval) }
        guard let terminals = try? CodexHistoryActivity.terminalTurns(home: home, principal: principal, observed: due),
              accountIsCurrent(account, generation: generation) else { return }
        for (id, terminal) in terminals {
            recoveredTurns[id] = terminal
            turnProbes[id] = nil
            activities[id]?.unread = terminal.status == "completed" && !terminal.wasRead
            if terminal.wasRead, let row = activities[id] { pendingReadActivities[id] = reportedActivity(row) }
        }
    }

    private func handle(_ message: [String: Any]) throws {
        let type = message["type"] as? String
        let method = message["method"] as? String
        if type == "client-discovery-request", let requestID = message["requestId"] as? String {
            try send(["type": "client-discovery-response", "requestId": requestID, "response": ["canHandle": false]])
            return
        }
        if type == "response", method == "initialize",
           let result = message["result"] as? [String: Any], let id = result["clientId"] as? String {
            clientID = id
            publish(connected: true)
            return
        }
        guard type == "broadcast", let params = message["params"] as? [String: Any] else { return }
        // An owner may lose its follower list without closing our socket. Codex
        // asks followers to reannounce after reconnect; missing that request
        // leaves an active thread invisible until another full subscription.
        for id in Self.refollowIDs(for: message, followed: followed, clientID: clientID) {
            try follow(id, enabled: true)
        }
        if method == "ipc-connection-reset" || method == "thread-stream-following-status-requested" { return }
        if method == "client-status-changed", params["status"] as? String == "disconnected",
           let owner = params["clientId"] as? String {
            for id in Array(owners.keys) where owners[id] == owner {
                awaitingSnapshots.insert(id)
                owners.removeValue(forKey: id)
                revisions.removeValue(forKey: id)
                requestSlots.removeValue(forKey: id)
                followed.remove(id)
            }
            publish(connected: true)
            return
        }
        guard params["hostId"] as? String == "local" else { return }
        if let change = Self.readStateChange(from: message), followed.contains(change.id) {
            activities[change.id]?.unread = change.unread
            if !change.unread, let activity = activities[change.id] {
                pendingReadActivities[change.id] = activity
            }
            publish(connected: true)
            return
        }
        if method == "thread-archived", let id = params["conversationId"] as? String, followed.contains(id) {
            activities.removeValue(forKey: id)
            awaitingSnapshots.remove(id)
            followed.remove(id)
            owners.removeValue(forKey: id)
            revisions.removeValue(forKey: id)
            requestSlots.removeValue(forKey: id)
            deliverAccountEvent { $0.onArchive?(id) }
            publish(connected: true)
            return
        }
        guard method == "thread-stream-state-changed" else { return }
        // v13 retains the runtime, read-state and turn-history fields projected
        // by ActivityIPCDecoder. Keep unknown versions fail-closed.
        guard let version = message["version"] as? Int, [11, 13].contains(version) else {
            throw ActivityError.protocolMismatch
        }
        guard let id = params["conversationId"] as? String, followed.contains(id),
              let change = params["change"] as? [String: Any],
              let revision = change["revision"] as? Int,
              let owner = message["sourceClientId"] as? String else { return }
        let revisionChanged = owners[id] != owner || revisions[id] != revision
        if change["type"] as? String == "snapshot",
           let state = change["conversationState"] as? [String: Any],
           let runtime = state["threadRuntimeStatus"] as? [String: Any], let status = runtime["type"] as? String {
            let requests = state["requests"] as? [[String: Any]] ?? []
            let turn = Self.latestTurn(in: state)
            requestSlots[id] = requests.count <= Self.maximumRequestSlots
                ? requests.map { Self.requestSlot($0, turnID: turn?.id) } : nil
            var activity = ThreadActivity(id: id, title: state["title"] as? String ?? L10n.text("Codex 채팅"),
                runtime: status,
                activeFlags: runtime["activeFlags"] as? [String] ?? [],
                pendingRequests: Self.pendingRequests(in: requests, turnID: turn?.id),
                latestTurn: turn,
                unread: state["hasUnreadTurn"] as? Bool ?? false,
                updatedAt: state["updatedAt"] as? Double ?? 0)
            // A replay of the old running snapshot carries the pre-completion
            // unread bit. A dedicated read event or a terminal snapshot wins.
            if let recovered = recoveredTurns[id], recovered.id == activity.latestTurn?.id,
               activity.latestTurn?.status == "inProgress", let prior = activities[id] {
                activity.unread = prior.unread
            }
            activities[id] = activity
            snapshotRequests.removeValue(forKey: id)
            awaitingSnapshots.remove(id)
            if state["hasUnreadTurn"] as? Bool == false, !activity.isRunning {
                pendingReadActivities[id] = activity
            }
            owners[id] = owner
            revisions[id] = revision
        } else if change["type"] as? String == "patches", owners[id] == owner {
            guard let base = change["baseRevision"] as? Int, revisions[id] == base,
                  !awaitingSnapshots.contains(id) else {
                awaitingSnapshots.insert(id)
                requestSlots.removeValue(forKey: id)
                try requestSnapshot(id)
                publish(connected: true)
                return
            }
            var refreshPendingRequests = false
            var explicitlyRead = false
            let patches = change["patches"] as? [[String: Any]] ?? []
            // Bind newly announced requests to this revision's turn, regardless
            // of patch order. Untouched slots still belong to their original turn.
            if var activity = activities[id] {
                for patch in patches { Self.applyTurnPatch(patch, to: &activity) }
                activities[id] = activity
            }
            let turnID = activities[id]?.latestTurn?.id
            for patch in patches {
                guard let path = patch["path"] as? [Any], let key = path.first as? String else { continue }
                let value = patch["value"]
                if key == "requests" {
                    if let requests = value as? [[String: Any]], path.count == 1 {
                        requestSlots[id] = requests.count <= Self.maximumRequestSlots
                            ? requests.map { Self.requestSlot($0, turnID: turnID) } : nil
                        activities[id]?.pendingRequests = Self.pendingRequests(in: requests, turnID: turnID)
                    } else if !refreshPendingRequests, path.count > 1, var slots = requestSlots[id],
                              Self.applyRequestPatch(patch, path: path, turnID: turnID, to: &slots) {
                        requestSlots[id] = slots
                        activities[id]?.pendingRequests = Set(slots.compactMap(\.pending))
                    } else {
                        refreshPendingRequests = true
                    }
                }
                if key == "title", path.count == 1, let title = value as? String { activities[id]?.title = title }
                if key == "hasUnreadTurn", path.count == 1 {
                    guard let unread = value as? Bool else { continue }
                    activities[id]?.unread = unread
                    explicitlyRead = !unread
                }
                if key == "updatedAt", path.count == 1, let timestamp = value as? Double { activities[id]?.updatedAt = timestamp }
                if key == "activeFlags" {
                    if path.count == 1 {
                        activities[id]?.activeFlags = value as? [String] ?? []
                    } else if path.count >= 2 {
                        var flags = activities[id]?.activeFlags ?? []
                        let operation = (patch["op"] as? String ?? patch["type"] as? String ?? "replace").lowercased()
                        let index: Int? = {
                            if let index = path[1] as? Int { return index }
                            if let index = path[1] as? String { return index == "-" ? flags.count : Int(index) }
                            return nil
                        }()
                        if operation == "remove" {
                            if let index, flags.indices.contains(index) { flags.remove(at: index) }
                        } else if let flag = value as? String, let index {
                            if operation == "add", (0...flags.count).contains(index) { flags.insert(flag, at: index) }
                            else if flags.indices.contains(index) { flags[index] = flag }
                            else if index == flags.count { flags.append(flag) }
                        }
                        activities[id]?.activeFlags = flags
                    }
                }
                if key == "threadRuntimeStatus" {
                    if path.count == 1, let payload = value as? [String: Any] {
                        activities[id]?.runtime = payload["type"] as? String ?? "unknown"
                        activities[id]?.activeFlags = payload["activeFlags"] as? [String] ?? []
                    } else if path.count == 2, path[1] as? String == "type" {
                        activities[id]?.runtime = value as? String ?? "unknown"
                    } else if path.count == 2, path[1] as? String == "activeFlags" {
                        activities[id]?.activeFlags = value as? [String] ?? []
                    } else if path.count >= 3, path[1] as? String == "activeFlags" {
                        var flags = activities[id]?.activeFlags ?? []
                        let operation = (patch["op"] as? String ?? patch["type"] as? String ?? "replace").lowercased()
                        let index: Int? = {
                            if let index = path[2] as? Int { return index }
                            if let index = path[2] as? String { return index == "-" ? flags.count : Int(index) }
                            return nil
                        }()
                        if operation == "remove" {
                            if let index, flags.indices.contains(index) { flags.remove(at: index) }
                        } else if let flag = value as? String, let index {
                            if operation == "add", (0...flags.count).contains(index) { flags.insert(flag, at: index) }
                            else if flags.indices.contains(index) { flags[index] = flag }
                            else if index == flags.count { flags.append(flag) }
                        }
                        activities[id]?.activeFlags = flags
                    }
                }
            }
            // Resolve after all patches so runtime and timestamp are current,
            // even when the read flag precedes the idle transition.
            if explicitlyRead, let activity = activities[id] {
                pendingReadActivities[id] = activity
            }
            revisions[id] = revision
            if refreshPendingRequests {
                // Unknown request changes must recover from an authoritative list.
                awaitingSnapshots.insert(id)
                requestSlots.removeValue(forKey: id)
                try requestSnapshot(id)
                publish(connected: true)
                return
            }
        } else {
            return
        }
        if let row = activities[id] { observeStreamTurn(row, revisionChanged: revisionChanged) }
        publish(connected: true)
    }

    func testHookReceive(_ message: [String: Any], following id: String) throws -> ThreadActivity? {
        followed.insert(id)
        try handle(message)
        return activities[id]
    }

    private func publish(connected: Bool) {
        let account = activeAccount
        let generation = activeGeneration
        // A snapshot already attributed to this identity may finish as its
        // metadata goes missing. Preserve its events; rows still require the
        // exact revision when they reach the menu.
        accountLock.lock()
        let sameIdentity = activeIdentityGeneration == requestedIdentityGeneration
        accountLock.unlock()
        guard sameIdentity else { return }
        let connected = connected && (activeAccount == nil || activePrincipal != nil)
        let now = Date()
        awaitingSince = awaitingSince.filter { awaitingSnapshots.contains($0.key) }
        for id in awaitingSnapshots where awaitingSince[id] == nil { awaitingSince[id] = now }
        if connected {
            RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) { self.onCompatibilityChanged?(false) }
        }
        let reported = recoveredTurns.isEmpty ? activities : activities.mapValues(reportedActivity)
        let confirmed = reported.values.filter { !awaitingSnapshots.contains($0.id) }
        let results = completionTracker.update(confirmed, connected: connected, retainingIDs: awaitingSnapshots)
        if !results.isEmpty {
            deliverAccountEvent { monitor in
                for result in results {
                    switch result.kind {
                    case .completed: monitor.onCompletion?(result.activity)
                    case .failed: monitor.onFailure?(result.activity)
                    }
                }
            }
        }
        let attentionEvents = attentionTracker.update(confirmed, connected: connected)
        if !attentionEvents.isEmpty {
            deliverAccountEvent { monitor in
                for event in attentionEvents { monitor.onAttention?(event) }
            }
        }
        let readActivities = pendingReadActivities.values.map(reportedActivity).filter {
            !awaitingSnapshots.contains($0.id) && $0.stateConfirmed && !$0.hasUnfinishedIdleTurn
        }
        pendingReadActivities.removeAll()
        if !readActivities.isEmpty {
            deliverAccountEvent { monitor in
                for activity in readActivities { monitor.onRead?(activity) }
            }
        }
        let rows = reported.values.filter {
            $0.isVisible && (usingHistoryFallback || ThreadRecoveryPolicy.shouldRetain(waitingSince: awaitingSince[$0.id], now: now))
        }.map { activity -> ThreadActivity in
            var row = activity
            row.stateConfirmed = connected && !awaitingSnapshots.contains(row.id)
            return row
        }.sorted {
            if $0.isRunning != $1.isRunning { return $0.isRunning }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        // Snapshot recovery belongs to each row's stateConfirmed flag. It must
        // not turn a healthy transport into a disconnection when no row is visible.
        guard !hasPublished || rows != lastPublished || connected != lastConnected else { return }
        hasPublished = true
        lastPublished = rows
        lastConnected = connected
        // Menu tracking uses a separate run-loop mode; deliver updates there as well.
        RunLoop.main.perform(inModes: [.default, .eventTracking, .modalPanel]) {
            guard self.accountIsCurrent(account, generation: generation) else { return }
            self.onUpdate(rows, connected)
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private enum ActivityError: Error { case connection, protocolMismatch }
}
