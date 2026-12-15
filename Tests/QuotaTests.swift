import Foundation

@main
struct QuotaTests {
    static func main() throws {
        let planLabels: [(String?, String)] = [
            ("prolite", "Pro 100"), ("pro", "Pro 200"), ("promax", "Pro 500"),
            ("pro_5x", "Pro 100"), ("pro_20x", "Pro 200"),
            ("pro_100", "Pro 100"), ("pro-200", "Pro 200"), ("Pro 500", "Pro 500"),
            (" PROLITE ", "Pro 100"), ("ProMax", "Pro 500"),
            ("plus", "Plus"), ("free", "Free"), (nil, "—"), ("  ", "—"),
            ("pro_50x", "Pro_50X"), ("custom", "Custom")
        ]
        for (raw, expected) in planLabels {
            let account = CodexAccount(email: nil, planType: raw)
            assert(account.codexPlanDisplayName == expected)
            assert(account.planType == raw, "Display names must not mutate raw quota plan metadata")
        }
        func decode(_ json: String) throws -> QuotaResponse {
            try JSONDecoder().decode(QuotaResponse.self, from: Data(json.utf8))
        }
        let legacy = try decode(#"{"rateLimits":{"primary":{"usedPercent":36,"windowDurationMins":300,"resetsAt":1800000000},"secondary":{"usedPercent":55,"windowDurationMins":10080}}}"#)
        assert(legacy.codex?.primary?.remaining == 64)
        assert(legacy.codex?.primary?.label == "5시간")
        assert(legacy.codex?.secondary?.remaining == 45)
        assert(legacy.codex?.secondary?.label == "주간")
        let stalePlus = CodexAccount(email: "plan@example.invalid", planType: "plus")
        let upgraded = try decode(#"{"rateLimitsByLimitId":{"codex":{"planType":"pro_20x","primary":{"usedPercent":36,"windowDurationMins":300},"secondary":{"usedPercent":55,"windowDurationMins":10080}}}}"#).codex!
        assert(upgraded.resolvedPlan(fallback: stalePlus.planType) == "pro_20x")
        let effective = upgraded.effectiveQuota(account: stalePlus)
        assert(effective.primary == nil && effective.secondary?.remaining == 45)
        assert(effective.effectiveQuota(account: stalePlus).windows.count == 1)
        for plan in ["pro", "pro_5x", "pro_20x", "pro-200", " Pro ", "prolite", "promax",
                     "PRO100", "pro 200", "Pro 500", "pro_50x"] {
            let account = CodexAccount(email: stalePlus.email, planType: plan)
            let resolved = legacy.codex!.effectiveQuota(account: account)
            precondition(resolved.primary == nil && resolved.secondary?.remaining == 45,
                         "All recognized Pro names use the same window policy: \(plan)")
        }
        precondition(legacy.codex!.effectiveQuota(account: .init(email: nil, planType: "product")).primary != nil)
        assert(legacy.codex!.effectiveQuota(account: nil).primary != nil, "Unknown is not Pro")
        var downgraded = upgraded
        downgraded.planType = "plus"
        assert(downgraded.effectiveQuota(account: CodexAccount(email: stalePlus.email, planType: "pro")).primary != nil,
               "A fresh Plus bucket overrides stale Pro login metadata")
        let buckets = try decode(#"{"rateLimits":{"primary":{"usedPercent":99}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":20}},"other":{"primary":{"usedPercent":0}}}}"#)
        assert(buckets.codex?.primary?.remaining == 80)
        let missing = try decode(#"{"rateLimits":{"primary":{"usedPercent":99}},"rateLimitsByLimitId":{"other":{"primary":{"usedPercent":0}}}}"#)
        assert(missing.codex == nil, "다른 모델의 한도를 Codex 한도로 표시하면 안 됨")
        assert(QuotaWindow(usedPercent: 110, windowDurationMins: nil, resetsAt: nil).remaining == 0)
        assert(QuotaWindow(usedPercent: -1, windowDurationMins: nil, resetsAt: nil).remaining == 100)
        assert(QuotaWindow(usedPercent: 36.8, windowDurationMins: nil, resetsAt: nil).remaining == 63)
        let absent = try decode(#"{"rateLimits":null}"#)
        assert(absent.codex == nil)
        assert(legacy.rateLimitResetCredits == nil, "Older CLI responses must remain supported")
        let rewards = try decode(#"{"rateLimits":{"primary":{"usedPercent":20}},"rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"credit-1","resetType":"codexRateLimits","status":"available","expiresAt":1791176400},{"id":"credit-2","resetType":"unknown","status":"unknown","expiresAt":null}]}}"#)
        assert(rewards.codex?.primary?.remaining == 80)
        assert(rewards.rateLimitResetCredits?.credits?.first?.expiresAt == 1791176400)
        assert(rewards.rateLimitResetCredits?.credits?.last?.expiresAt == nil)
        let countOnly = try decode(#"{"rateLimitResetCredits":{"availableCount":2,"credits":null}}"#)
        assert(countOnly.rateLimitResetCredits?.availableCount == 2)
        assert(countOnly.rateLimitResetCredits?.credits == nil)
        let malformedReward = try decode(#"{"rateLimits":{"primary":{"usedPercent":20}},"rateLimitResetCredits":{"availableCount":"invalid"}}"#)
        assert(malformedReward.codex?.primary?.remaining == 80)
        assert(malformedReward.rateLimitResetCredits == nil, "Reward metadata must not break usage decoding")
        assert(QuotaError.missingExecutable.isMissingExecutable)
        assert(!QuotaError.unavailable("other error").isMissingExecutable)
        let authHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let authDirectory = authHome.appendingPathComponent(".codex")
        let authFile = authDirectory.appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: authDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: authHome) }
        let missingRevision = CodexAuthRevision.current(home: authHome, environment: [:])
        try Data("{}".utf8).write(to: authFile)
        let firstRevision = CodexAuthRevision.current(home: authHome, environment: [:])
        assert(firstRevision != missingRevision)
        try Data("{\"account\":\"new\"}".utf8).write(to: authFile)
        assert(CodexAuthRevision.current(home: authHome, environment: [:]) != firstRevision)
        try FileManager.default.removeItem(at: authFile)
        assert(CodexAuthRevision.current(home: authHome, environment: [:]) == missingRevision)
        try checkCLI(in: authHome)
        print("PASS: remaining %, bucket selection, missing quota, bounds, labels")
    }

    private static func checkCLI(in directory: URL) throws {
        let executable = directory.appendingPathComponent("fixture")
        func read(_ body: String, onQuota: ((Quota) -> Void)? = nil) throws -> QuotaSnapshot {
            try Data(("#!/bin/sh\nset -e\n" + body + "\n").utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            return try QuotaClient.fetchSnapshot(binary: executable.path, timeout: 0.5, accountTimeout: 0.25, onQuota: onQuota)
        }
        let initialize = """
            read -r request
            echo '{"id":1,"result":{}}'
            read -r initialized
            read -r account
            case "$account" in *account*read*) ;; *) exit 1 ;; esac

            """
        let usage = """
            read -r limits
            case "$limits" in *account*rateLimits*read*) ;; *) exit 1 ;; esac
            echo '{"method":"ignore"}'
            printf '%s' '{"id":3,"result":{"rateLimits":'
            echo '{"primary":{"usedPercent":32,"windowDurationMins":300}}}}'

            """
        // API mode must never rely on a limits reply or inherit stale account fields.
        var deliveries = 0
        let api = try read(initialize + """
            echo '{"id":2,"result":{"account":{"type":"apiKey","email":"old@example.invalid","planType":"plus"},"userId":"old","workspaceRouting":{"chatgptAccountId":"old"}}}'
            """) { quota in
                precondition(quota.windows.isEmpty)
                deliveries += 1
            }
        precondition(api.account?.isAPIKey == true && api.account?.email == nil && api.account?.planType == nil)
        precondition(api.accountIdentity == nil && api.activityPrincipal == nil && deliveries == 1)
        precondition(api.quota.windows.isEmpty && api.rateLimitResetCredits == nil)
        let noAccount = "echo '{\"id\":2,\"result\":{\"account\":null}}'\n"
        let stall = "exec /bin/sleep 4"
        for (input, expected) in [(stall, QuotaError.Stage.initialize), (initialize + noAccount + stall, .usage)] {
            do {
                _ = try read(input)
                preconditionFailure("A stalled read must time out")
            } catch QuotaError.timedOut(let stage) {
                precondition(stage == expected)
                let message = QuotaError.timedOut(stage).localizedDescription
                precondition(!message.contains("60") && !message.contains("로그인"))
            }
        }
        // Withhold the account response but keep the limits endpoint responsive.
        let partial = try read(initialize + usage)
        precondition(partial.account == nil && partial.quota.primary?.remaining == 68)
        let missing = try read(initialize + "echo '{\"id\":2,\"error\":{\"code\":-32601}}'\n" + usage)
        precondition(missing.account == nil && missing.quota.primary?.remaining == 68)
        do {
            _ = try read(initialize + noAccount + "read -r limits\necho '{\"id\":3,\"error\":{\"code\":-32600}}'")
            preconditionFailure("A signed-out error must not create an API key session")
        } catch QuotaError.unavailable { }
        for (email, expected) in [(" ", nil), ("  Test@Example.Invalid ", "test@example.invalid")] {
            let snapshot = QuotaSnapshot(quota: partial.quota, account: .init(email: email, planType: "plus"))
            precondition(snapshot.accountIdentity == expected)
        }
        let subscription = try read(initialize + #"echo '{"id":2,"result":{"account":{"type":"chatgpt","email":"user@example.invalid","planType":"plus"}}}'"# + "\n" + usage)
        precondition(subscription.accountIdentity == "user@example.invalid" && subscription.quota.primary?.remaining == 68)
        let complete = try read(initialize + #"echo '{"id":2,"result":{"account":{"planType":"promax"}}}'"# + "\n" + usage)
        precondition(complete.account?.planType == "promax" && complete.quota.primary == nil)
        for invalid in ["null", "true", "[]"] {
            do {
                _ = try read(initialize + noAccount + "read -r limits\necho '{\"id\":3,\"result\":\(invalid)}'")
                preconditionFailure("Malformed results must never be accepted")
            } catch QuotaError.unavailable(let message) {
                precondition(message == L10n.text("Codex 응답을 확인할 수 없습니다."))
            }
        }
        print("PASS: API key without limits, ChatGPT, sign-out, CLI timeouts, partial metadata, split frames and malformed replies")
    }
}
