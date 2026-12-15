import Foundation

/// Live check: requires an installed, authenticated Codex CLI; prints no account data.
@main
struct QuotaStartupChecks {
    static func main() throws {
        let start = Date()
        var delivered = false
        var deliveredRemaining: Int?
        let snapshot = try QuotaClient.fetchSnapshot { quota in
            precondition(!delivered, "Deliver usage exactly once")
            delivered = true
            deliveredRemaining = (quota.primary ?? quota.secondary)?.remaining
            print(String(format: "Resolved usage delivered: %.2fs", Date().timeIntervalSince(start)))
        }
        precondition(delivered)
        precondition(deliveredRemaining == (snapshot.quota.primary ?? snapshot.quota.secondary)?.remaining)
        if let credits = snapshot.rateLimitResetCredits {
            print("Reset-credit metadata: available=\(credits.availableCount), details=\(credits.credits != nil)")
        }
        print(String(format: "PASS: matching usage callback and snapshot: %.2fs", Date().timeIntervalSince(start)))
    }
}
