import Foundation

@main struct CodexWakeAccountChecks {
    static func main() {
        let suite = "PlusCodex.WakeAccountChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        defaults.set("A", forKey: "codexWake.account")
        defaults.set(base, forKey: "codexWake.lastAttemptAt")
        let settings = CodexWakeSettings(defaults: defaults)
        settings.setEnabled(true)
        precondition(settings.lastAttemptAt == base, "Migrate the legacy account")
        settings.selectAccount("B")
        precondition(settings.lastAttemptAt == nil)
        let scheduler = CodexWakeScheduler(settings: settings)
        func sample(_ seconds: Double, used: Double = 0, weekly: Double = 10) -> Date? {
            let now = base.addingTimeInterval(seconds)
            let quota = Quota(primary: QuotaWindow(usedPercent: used, windowDurationMins: 300,
                resetsAt: now.addingTimeInterval(18000).timeIntervalSince1970),
                secondary: QuotaWindow(usedPercent: weekly, windowDurationMins: 10080,
                resetsAt: now.addingTimeInterval(604800).timeIntervalSince1970))
            return scheduler.prepareAttempt(quota: quota, offline: false, quotaFetchedAt: now, now: now)
        }
        precondition(sample(0) == nil)
        precondition(sample(10) == nil)
        precondition(sample(60, weekly: 100) == nil)
        precondition(sample(120) != nil, "An unused account must not wait five hours")
        settings.nextAttemptAt = base.addingTimeInterval(18000)
        settings.selectAccount("A")
        precondition(settings.lastAttemptAt == base)
        settings.recordResult(account: "B", completedAt: base.addingTimeInterval(120),
                              cycle: base, failure: nil, retryAt: nil)
        precondition(settings.lastAttemptAt == base, "B completion must not overwrite A")
        settings.selectAccount("B")
        precondition(settings.lastAttemptAt == base.addingTimeInterval(120))
        precondition(sample(180) == nil && sample(240) == nil)
        let restored = CodexWakeSettings(defaults: defaults)
        precondition(restored.lastAttemptAt == settings.lastAttemptAt)
        restored.selectAccount("C")
        restored.nextAttemptAt = base.addingTimeInterval(18000)
        restored.setEnabled(false)
        restored.setEnabled(true)
        precondition(restored.nextAttemptAt == base.addingTimeInterval(18000))
        restored.selectAccount("A")
        precondition(restored.lastAttemptAt == base)
        restored.selectAccount("C")
        precondition(restored.nextAttemptAt == base.addingTimeInterval(18000))
        settings.selectAccount("D")
        precondition(sample(300, used: 25) == nil)
        precondition(sample(360) == nil && sample(420) == nil,
                     "An observed active cycle must wait for its actual deadline")
        settings.selectAccount("E")
        precondition(sample(500) == nil)
        precondition(sample(800) == nil, "An old empty sample cannot bootstrap a new send")
        settings.nextAttemptAt = base.addingTimeInterval(20000)
        precondition(sample(860) == nil, "Ambiguous reservations block bootstrap")
        let email = "same@example.test"
        precondition(ThreadRecordScope.confirmQuotaIdentity(email, workspace: nil, defaults: defaults))
        settings.selectAccount(email)
        precondition(sample(900) == nil)
        precondition(ThreadRecordScope.confirmQuotaIdentity(email, workspace: "one", defaults: defaults))
        settings.selectAccount(email, workspace: "one")
        precondition(settings.observation == nil && settings.scheduledResetAt == nil)
        precondition(sample(960) == nil, "An email-only observation cannot bootstrap a workspace")
        settings.selectAccount(email, workspace: "two")
        precondition(sample(1020) == nil, "The first zero sample in a different workspace is not confirmation")
        precondition(sample(1080) != nil)
        let currentAccount = settings.accountIdentity
        settings.recordAttempt(at: base.addingTimeInterval(1080))
        settings.selectAccount(email, workspace: "one")
        precondition(settings.lastAttemptAt == nil && settings.observation?.fetchedAt == base.addingTimeInterval(960))
        settings.selectAccount(email, workspace: "two")
        let reloaded = CodexWakeSettings(defaults: defaults)
        precondition(reloaded.accountIdentity == currentAccount && reloaded.lastAttemptAt == base.addingTimeInterval(1080))
        let relaunchedDefaults = UserDefaults(suiteName: suite)!
        precondition(!ThreadRecordScope.confirmQuotaIdentity(email.uppercased(), workspace: nil, defaults: relaunchedDefaults),
                     "Missing workspace metadata on restart must not allow a second wake")
        precondition(ThreadRecordScope.confirmQuotaIdentity("legacy@example.test", workspace: nil, defaults: relaunchedDefaults),
                     "Existing email-only clients are not affected by another verified account")
        precondition(ThreadRecordScope.confirmQuotaIdentity(email, workspace: "two", defaults: relaunchedDefaults))
        settings.selectAccount("C", workspace: "new")
        precondition(settings.nextAttemptAt == base.addingTimeInterval(18000),
                     "Migration keeps an old in-flight reservation without adopting the old schedule")
        precondition(QuotaSnapshot.isFresh(requestStartedAt: base, now: base.addingTimeInterval(60)))
        for age in [-1.0, 60.1, 3600] {
            precondition(!QuotaSnapshot.isFresh(requestStartedAt: base, now: base.addingTimeInterval(age)))
        }
        print("PASS: legacy migration, unused account bootstrap, account round trips, late completion ownership, relaunch and ambiguous reservation")
    }
}
