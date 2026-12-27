import Foundation
import Darwin

struct QuotaWindow: Decodable {
    let usedPercent: Double
    let windowDurationMins: Int?
    let resetsAt: Double?
    var customLabel: String? = nil
    var resetDescription: String? = nil
    var remaining: Int { Int(max(0, min(100, 100 - usedPercent)).rounded(.down)) }
    func displayPercent(showRemaining: Bool) -> Int {
        showRemaining ? remaining : Int(max(0, min(100, usedPercent)).rounded(.down))
    }
    var label: String {
        if let customLabel { return L10n.quotaLabel(customLabel) }
        guard let minutes = windowDurationMins else { return L10n.text("사용 한도") }
        if minutes == 10080 { return L10n.text("주간") }
        if minutes == 43200 { return L10n.text("1개월") }
        return minutes % 60 == 0 ? L10n.text("%d시간", minutes / 60) : L10n.text("%d분", minutes)
    }

    /// Plan-specific presentation only; never changes server reset dates or quota math.
    func displayLabel(planType: String?, isPrimary: Bool) -> String {
        guard isPrimary else { return label }
        let plan = planType?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if plan == "free" { return L10n.text("1개월") }
        return label
    }
}

struct Quota: Decodable {
    let primary: QuotaWindow?
    let secondary: QuotaWindow?
    var additional: [QuotaWindow]? = nil
    var planType: String? = nil
    var windows: [QuotaWindow] { [primary, secondary].compactMap { $0 } + (additional ?? []) }

    /// Prefer the plan attached to the fresh usage bucket over login-token metadata.
    func resolvedPlan(fallback: String?) -> String? {
        let plan = planType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return plan.flatMap { $0.isEmpty || $0 == "unknown" ? nil : $0 } ?? fallback
    }

    func effectiveQuota(account: CodexAccount?) -> Quota {
        let plan = resolvedPlan(fallback: account?.planType)?.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard CodexAccount.isProPlan(plan) else {
            return self
        }
        // Apply the same Plus-to-Pro transition policy to every known alias.
        func applicable(_ window: QuotaWindow?) -> QuotaWindow? {
            window?.windowDurationMins == 300 ? nil : window
        }
        return Quota(primary: applicable(primary), secondary: applicable(secondary),
                     additional: additional?.compactMap(applicable), planType: plan)
    }
}

struct QuotaResponse: Decodable {
    let rateLimits: Quota?
    let rateLimitsByLimitId: [String: Quota]?
    let rateLimitResetCredits: RateLimitResetCreditsSummary?

    private enum CodingKeys: String, CodingKey {
        case rateLimits, rateLimitsByLimitId, rateLimitResetCredits
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rateLimits = try values.decodeIfPresent(Quota.self, forKey: .rateLimits)
        rateLimitsByLimitId = try values.decodeIfPresent([String: Quota].self, forKey: .rateLimitsByLimitId)
        // Optional reward metadata must not make otherwise valid usage unavailable.
        rateLimitResetCredits = try? values.decodeIfPresent(RateLimitResetCreditsSummary.self,
                                                          forKey: .rateLimitResetCredits)
    }

    var codex: Quota? {
        if let buckets = rateLimitsByLimitId, !buckets.isEmpty { return buckets["codex"] }
        return rateLimits
    }
}

struct RateLimitResetCreditsSummary: Decodable {
    let availableCount: Int
    let credits: [RateLimitResetCredit]?
}

struct RateLimitResetCredit: Decodable {
    let id: String
    let resetType: String
    let status: String
    let expiresAt: Double?
}

struct CodexAccount: Decodable {
    let email: String?
    let planType: String?
    var type: String? = nil

    var isAPIKey: Bool { type == "apiKey" }

    /// Official desktop plan names use prolite/pro/promax for the three Pro tiers.
    /// Preserve raw plan metadata for quota logic and other providers.
    var codexPlanDisplayName: String {
        guard let plan = planType?.trimmingCharacters(in: .whitespacesAndNewlines), !plan.isEmpty else {
            return "—"
        }
        return Self.proDisplayName(plan) ?? plan.capitalized
    }

    static func isProPlan(_ plan: String) -> Bool {
        proDisplayName(plan) != nil || plan.hasPrefix("pro_") || plan.hasPrefix("pro-")
    }

    fileprivate static func proDisplayName(_ plan: String) -> String? {
        switch plan.lowercased().replacingOccurrences(of: "-", with: "_") {
        case "prolite", "pro_lite", "pro_5x", "pro100", "pro_100", "pro 100":
            return "Pro 100"
        case "pro", "pro_20x", "pro200", "pro_200", "pro 200":
            return "Pro 200"
        case "promax", "pro_max", "pro500", "pro_500", "pro 500":
            return "Pro 500"
        default:
            return nil
        }
    }
}

enum CodexActivityPrincipal: Equatable {
    case chatGPT(userID: String, accountID: String)
    case apiKey

    init(userID: String, accountID: String) {
        self = .chatGPT(userID: userID, accountID: accountID)
    }
}

struct AccountResponse: Decodable {
    let account: CodexAccount?
    let userId: String?
    let workspaceRouting: WorkspaceRouting?
    struct WorkspaceRouting: Decodable { let chatgptAccountId: String? }
    var activityPrincipal: CodexActivityPrincipal? {
        guard account?.isAPIKey != true, let userId, !userId.isEmpty,
              let id = workspaceRouting?.chatgptAccountId, !id.isEmpty else { return nil }
        return CodexActivityPrincipal(userID: userId, accountID: id)
    }
}

struct QuotaSnapshot {
    let quota: Quota
    let account: CodexAccount?
    var rateLimitResetCredits: RateLimitResetCreditsSummary? = nil
    var activityPrincipal: CodexActivityPrincipal? = nil

    // A reply queued before sleep must not be timestamped as a fresh reading on wake.
    static func isFresh(requestStartedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(requestStartedAt)
        return age.isFinite && age >= 0 && age <= 60
    }

    var accountIdentity: String? {
        guard account?.isAPIKey != true,
              let email = account?.email?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else { return nil }
        return email.lowercased()
    }
}

/// Detects a Codex sign-in change without reading or retaining credentials.
struct CodexAuthRevision: Equatable {
    let modifiedAt: Date?
    let size: UInt64?
    let fileNumber: UInt64?

    var fileSignature: String? {
        guard let modifiedAt, let size, size > 0, let fileNumber else { return nil }
        return "\(fileNumber):\(size):\(modifiedAt.timeIntervalSince1970.bitPattern)"
    }

    static func current(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        let directory = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".codex")
        let file = directory.appendingPathComponent("auth.json")
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return Self(modifiedAt: attributes?[.modificationDate] as? Date,
                    size: (attributes?[.size] as? NSNumber)?.uint64Value,
                    fileNumber: (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value)
    }
}

enum QuotaError: LocalizedError {
    enum Stage: String {
        case initialize, usage, account
    }
    case unavailable(String)
    case missingExecutable
    case timedOut(Stage)
    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .missingExecutable: return L10n.text("Codex 실행 파일을 찾을 수 없습니다.")
        case .timedOut(.initialize): return L10n.text("Codex 연결 시간이 초과됐습니다. 잠시 후 다시 시도합니다.")
        case .timedOut(.usage): return L10n.text("사용량 조회 시간이 초과됐습니다. 잠시 후 다시 시도합니다.")
        case .timedOut(.account): return L10n.text("계정 확인 시간이 초과됐습니다.")
        }
    }
    var isMissingExecutable: Bool {
        if case .missingExecutable = self { return true }
        return false
    }
}

/// Uses the installed Codex's login; never reads or copies authentication tokens.
final class QuotaClient {
    static func fetch() throws -> Quota {
        try fetchSnapshot().quota
    }

    static func fetchSnapshot(binary: String? = CLIInstallation.executable(.codex),
                              timeout: TimeInterval = 20, accountTimeout: TimeInterval = 3,
                              onQuota: ((Quota) -> Void)? = nil) throws -> QuotaSnapshot {
        guard let binary else { throw QuotaError.missingExecutable }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            let stopDeadline = ProcessInfo.processInfo.systemUptime + 1
            while process.isRunning && ProcessInfo.processInfo.systemUptime < stopDeadline { Thread.sleep(forTimeInterval: 0.02) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? output.fileHandleForReading.close()
        }
        let fd = output.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        var pending = Data()
        var bytes = [UInt8](repeating: 0, count: 65536)
        func send(_ object: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: object)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        func response(_ id: Int, stage: QuotaError.Stage) throws -> Data {
            let start = ProcessInfo.processInfo.systemUptime
            let deadline = start + (stage == .account ? accountTimeout : timeout)
            var scanned = 0
            while true {
                while let newline = pending.dropFirst(scanned).firstIndex(of: 10) {
                    let line = Data(pending[..<newline])
                    pending.removeSubrange(...newline)
                    scanned = 0
                    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          object["id"] as? Int == id else { continue }
                    if let error = object["error"], !(error is NSNull) {
                        throw QuotaError.unavailable(L10n.text("조회 실패 — Codex의 로그인 상태를 확인하세요."))
                    }
                    guard let result = object["result"] as? [String: Any] else {
                        throw QuotaError.unavailable(L10n.text("Codex 응답을 확인할 수 없습니다."))
                    }
                    return try JSONSerialization.data(withJSONObject: result)
                }
                scanned = pending.count
                let now = ProcessInfo.processInfo.systemUptime
                guard now < deadline else {
                    NSLog("PlusCodex quota timeout stage=%@ elapsed=%.2fs", stage.rawValue, now - start)
                    throw QuotaError.timedOut(stage)
                }
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, Int32(min(20_000, ceil((deadline - now) * 1000))))
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0 else { throw QuotaError.unavailable(L10n.text("Codex 응답을 읽을 수 없습니다.")) }
                let count = Darwin.read(fd, &bytes, bytes.count)
                if count > 0 { pending.append(contentsOf: bytes.prefix(count)) }
                else if count == 0 { throw QuotaError.unavailable(L10n.text("Codex 연결이 종료되었습니다.")) }
                else if errno != EAGAIN && errno != EINTR {
                    throw QuotaError.unavailable(L10n.text("Codex 응답을 읽을 수 없습니다."))
                }
                if pending.count > 4_000_000 { throw QuotaError.unavailable(L10n.text("Codex 응답이 너무 큽니다.")) }
            }
        }
        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "codex_quota", "version": "1.0"]]])
        _ = try response(1, stage: .initialize)
        try send(["method": "initialized"])
        // Only a confirmed API key skips ChatGPT limits. Missing metadata can
        // also mean an older CLI or a slow account lookup with valid limits.
        let accountResponse: AccountResponse?
        do {
            try send(["id": 2, "method": "account/read", "params": ["refreshToken": false]])
            accountResponse = try JSONDecoder().decode(AccountResponse.self, from: response(2, stage: .account))
        } catch {
            accountResponse = nil
        }
        let account = accountResponse?.account
        if account?.isAPIKey == true {
            let empty = Quota(primary: nil, secondary: nil)
            onQuota?(empty)
            return QuotaSnapshot(quota: empty, account: CodexAccount(email: nil, planType: nil, type: "apiKey"))
        }
        try send(["id": 3, "method": "account/rateLimits/read"])
        let result = try JSONDecoder().decode(QuotaResponse.self, from: response(3, stage: .usage))
        // A response without windows does not imply a 5-hour limit or unlimited usage.
        let quota = result.codex ?? Quota(primary: nil, secondary: nil)
        let plan = quota.resolvedPlan(fallback: account?.planType)
        let resolvedAccount = account != nil || plan != nil
            ? CodexAccount(email: account?.email, planType: plan, type: account?.type) : nil
        let effective = quota.effectiveQuota(account: resolvedAccount)
        onQuota?(effective)
        return QuotaSnapshot(quota: effective, account: resolvedAccount, rateLimitResetCredits: result.rateLimitResetCredits,
                             activityPrincipal: accountResponse?.activityPrincipal)
    }
}
