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
        checkWakePeriods()
        checkPreparationVeto()
        print("PASS: account isolation, bootstrap, weekly Pro and five-hour Plus, scheduled and early resets, retries and duplicate guards")
    }

    private static func checkPreparationVeto() {
        let suite = "PlusCodex.WakePreparation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = CodexWakeSettings(defaults: defaults)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // Keep automatic sends disabled even if a future change breaks the in-flight guard.
        precondition(!settings.enabled)
        for period in [CodexWakePeriod.fiveHours, .weekly] {
            settings.selectAccount("one", period: period)
            let scheduler = CodexWakeScheduler(settings: settings)
            scheduler.testHookBeginPreparation(at: start)
            func read(_ t: Double, used: Double) {
                let now = start.addingTimeInterval(t)
                let limit = QuotaWindow(usedPercent: used, windowDurationMins: period.rawValue,
                                        resetsAt: start.addingTimeInterval(period.interval).timeIntervalSince1970)
                let quota = Quota(primary: limit, secondary: nil, planType: period == .weekly ? "pro" : "plus")
                scheduler.tick(quota: quota, offline: false, quotaFetchedAt: now, now: now)
            }
            read(-1, used: 8)
            read(1, used: 0)
            precondition(scheduler.testHookPreparationValid)
            read(3, used: 1)
            read(6, used: 0)
            precondition(!scheduler.testHookPreparationValid && settings.hasObservedUsage,
                         "A newer manual start must veto a prepared wake even after another zero")
            settings.lastFailure = "previous account"
            settings.selectAccount("two", period: period, windowAvailable: false)
            precondition(settings.lastFailure == nil, "Partial results must not display another account's failure")
            settings.selectAccount("one", period: period)
            precondition(settings.lastFailure == "previous account")
        }
    }

    private static func checkWakePeriods() {
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ seconds: Double) -> Date { epoch.addingTimeInterval(seconds) }
        for plan in ["plus", "prolite", "pro", "promax", "pro_20x", " Pro-100 "] {
            let suite = "PlusCodex.WakePeriods.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = CodexWakeSettings(defaults: defaults)
            settings.setEnabled(true)
            var scheduler = CodexWakeScheduler(settings: settings)
            let plus = plan == "plus"
            let minutes = plus ? 300 : 10080
            let span = Double(minutes) * 60
            let period: CodexWakePeriod = plus ? .fiveHours : .weekly
            func select(_ name: String) {
                settings.selectAccount(name, workspace: "workspace", period: period)
            }
            func sample(_ time: Double, _ used: Double, _ reset: Double?,
                        other: Double = 10, age: Double = 0, extra: Double? = nil) -> Date? {
                let target = QuotaWindow(usedPercent: used, windowDurationMins: minutes,
                                         resetsAt: reset.map { at($0).timeIntervalSince1970 })
                let second = QuotaWindow(usedPercent: other, windowDurationMins: plus ? 10080 : 300,
                                         resetsAt: at(1000).timeIntervalSince1970)
                let additional = extra.map { [QuotaWindow(usedPercent: $0, windowDurationMins: 10080,
                                                           resetsAt: at(300).timeIntervalSince1970)] }
                let quota = Quota(primary: plan == "pro" ? second : target,
                                  secondary: plan == "pro" ? target : second, additional: additional, planType: plan)
                    .effectiveQuota(account: nil)
                precondition(CodexWakePeriod(quota: quota) == period)
                return scheduler.prepareAttempt(quota: quota, offline: false,
                                                quotaFetchedAt: at(time), now: at(time + age))
            }

            select("regular")
            precondition(sample(0, 70, 600) == nil && settings.scheduledResetAt == at(600))
            precondition(sample(600, 0, 600 + span) == nil)
            precondition(sample(660, 0, 660 + span) == at(600))
            settings.recordResult(account: settings.accountIdentity, completedAt: at(665),
                                  cycle: at(600), failure: nil, retryAt: nil)
            precondition(sample(720, 0, 720 + span) == nil && settings.scheduledResetAt == at(665 + span))
            precondition(sample(780, 0, 780 + span) == nil)

            select("early")
            settings.recordResult(account: settings.accountIdentity, completedAt: at(-600),
                                  cycle: at(-660), failure: nil, retryAt: nil)
            precondition(sample(0, 60, 3600) == nil)
            precondition(sample(60, 0, span + 60) == nil)
            precondition(sample(70, 0, span + 70) == nil)
            precondition(sample(90, 0, span + 90) == at(60), "A confirmed early reset supersedes the old interval")
            settings.recordResult(account: settings.accountIdentity, completedAt: at(95),
                                  cycle: at(60), failure: nil, retryAt: nil)
            scheduler = CodexWakeScheduler(settings: CodexWakeSettings(defaults: defaults))
            precondition(sample(120, 2, span + 90) == nil && settings.scheduledResetAt == at(span + 90))
            precondition(sample(3600, 0, span + 90) == nil && sample(3660, 0, span + 90) == nil,
                         "The old deadline must not cause a second wake")

            select("restarted")
            precondition(sample(0, 80, 3600) == nil && sample(60, 0, span) == nil)
            scheduler = CodexWakeScheduler(settings: CodexWakeSettings(defaults: defaults))
            precondition(sample(120, 0, span) == nil && sample(180, 0, span) == at(120))
            settings.nextAttemptAt = at(1080)
            precondition(sample(240, 0, span) == nil && sample(1080, 0, span) == nil)
            precondition(sample(1140, 0, span) == at(120), "A retry needs fresh confirmation after the backoff")

            select("replayed-window")
            precondition(sample(0, 60, 3600) == nil && sample(60, 0, span + 60) == nil)
            precondition(sample(120, 0, span + 60) == at(60))
            settings.recordResult(account: settings.accountIdentity, completedAt: at(125), cycle: at(60),
                                  failure: nil, retryAt: nil, windowEnd: settings.observation?.resetAt)
            scheduler = CodexWakeScheduler(settings: CodexWakeSettings(defaults: defaults))
            precondition(settings.lastWokenWindowEnd == at(span + 60))
            precondition(sample(180, 60, 3600) == nil && sample(240, 0, span + 60) == nil)
            precondition(sample(300, 0, span + 60) == nil,
                         "The pre-wake balance cannot seed a duplicate after relaunch")
            precondition(sample(360, 5, span + 120) == nil && sample(420, 0, span + 420) == nil)
            precondition(sample(480, 0, span + 480) == at(420),
                         "A new active window must remain eligible for a genuinely different reset")

            select("sibling-blocked")
            precondition(settings.lastWokenWindowEnd == nil)
            settings.recordResult(account: settings.accountIdentity, completedAt: at(-600), cycle: at(-660),
                                  failure: nil, retryAt: nil)
            precondition(sample(0, 60, 3600) == nil && sample(60, 0, span + 60, extra: 100) == nil)
            precondition(sample(120, 0, span + 60, extra: 100) == nil)
            scheduler = CodexWakeScheduler(settings: CodexWakeSettings(defaults: defaults))
            precondition(sample(300, 0, span + 60, extra: 0) == nil && sample(360, 0, span + 60, extra: 0) == at(60),
                         "A temporarily exhausted sibling must not lose a confirmed early wake")

            for manual in [true, false] {
                select(manual ? "preparation-manual" : "preparation-blocked")
                let last = manual ? -span : -3600
                settings.recordResult(account: settings.accountIdentity, completedAt: at(last), cycle: at(last - 60),
                                      failure: nil, retryAt: nil)
                let end = span + 60
                precondition(sample(-60, 55, manual ? 0 : 3600) == nil && sample(0, 0, end) == nil)
                let cycle = sample(60, 0, end)!
                settings.nextAttemptAt = at(end)
                scheduler.testHookBeginPreparation(at: at(60))
                let target = QuotaWindow(usedPercent: manual ? 1 : 0, windowDurationMins: minutes,
                                         resetsAt: at(end).timeIntervalSince1970)
                let sibling = QuotaWindow(usedPercent: manual ? 5 : 100, windowDurationMins: 10080,
                                          resetsAt: at(span).timeIntervalSince1970)
                scheduler.tick(quota: Quota(primary: target, secondary: nil, additional: [sibling], planType: plan),
                               offline: false, quotaFetchedAt: at(65), now: at(65))
                precondition(!scheduler.testHookPreparationValid)
                precondition(!scheduler.restoreVetoedSchedule(cycle: cycle, submissionStarted: true, failure: nil)
                             && settings.nextAttemptAt == at(end), "An uncertain submission must stay reserved")
                precondition(scheduler.restoreVetoedSchedule(cycle: cycle, submissionStarted: false, failure: nil))
                scheduler = CodexWakeScheduler(settings: CodexWakeSettings(defaults: defaults))
                if manual {
                    precondition(sample(1020, 0, end) == nil && sample(1080, 0, end) == nil,
                                 "Rounding to zero after cancellation must not revive a manually started window")
                    precondition(sample(end, 0, end + span) == nil && sample(end + 60, 0, end + span) == at(end))
                } else {
                    precondition(sample(300, 0, end) == nil && sample(360, 0, end) == cycle,
                                 "An interrupted early wake requires two new reads after another limit recovers")
                }
            }

            select("active")
            precondition(sample(0, 55, 3600) == nil && sample(60, 0, span) == nil)
            precondition(sample(65, 1, span) == nil && settings.scheduledResetAt == at(span))
            precondition(sample(120, 0, span) == nil && sample(180, 0, span) == nil)
            precondition(sample(3600, 0, span) == nil && sample(3660, 0, span) == nil)
            select("quick-activity")
            precondition(sample(0, 55, 3600) == nil && sample(5, 0, span) == nil)
            precondition(sample(10, 1, span) == nil && sample(60, 0, span) == nil)
            precondition(sample(120, 0, span) == nil, "A quick manual start cancels the pending wake")
            select("partial-response")
            precondition(sample(0, 55, 3600) == nil && sample(60, 0, span) == nil)
            precondition(sample(80, 10, nil) == nil && sample(120, 0, span) == nil)
            precondition(sample(180, 0, span) == nil && settings.scheduledResetAt == at(span),
                         "Manual use without a reset timestamp must invalidate the provisional wake")
            select("invalid-balance")
            precondition(sample(0, 55, 3600) == nil && sample(60, 0, span) == nil)
            precondition(sample(80, .nan, span) == nil && sample(120, 0, span) == nil)
            select("successive")
            precondition(sample(0, 55, 3600) == nil && sample(60, 0, span) == nil)
            precondition(sample(120, 0, span) == at(60))
            settings.recordResult(account: settings.accountIdentity, completedAt: at(125),
                                  cycle: at(60), failure: nil, retryAt: nil)
            precondition(sample(180, 1, span + 120) == nil && sample(3500, 20, span + 120) == nil)
            precondition(sample(3700, 0, span + 3700) == nil && sample(3760, 0, span + 3760) == at(3700),
                         "A second distinct restoration can wake within the same original period")
            select("late-response")
            settings.recordResult(account: settings.accountIdentity, completedAt: at(20),
                                  cycle: at(0), failure: nil, retryAt: nil)
            precondition(sample(10, 60, 3600, age: 20) == nil && sample(60, 0, span) == nil)
            precondition(sample(120, 0, span) == nil, "A pre-success request cannot seed another early wake")
            select("already-started")
            precondition(sample(0, 50, 60) == nil && sample(65, 1, span) == nil)
            precondition(sample(125, 0, span) == nil && sample(185, 0, span) == nil,
                         "Rounding down to zero in the already used new cycle cannot revive the old deadline")

            select("unchanged")
            precondition(sample(0, 55, 3600) == nil && sample(60, 0, 3600) == nil)
            precondition(sample(120, 0, 3600) == nil && sample(180, 0, span) == nil)
            precondition(sample(240, 0, span) == nil, "A zero or a changed date alone is insufficient")
            select("sliding")
            precondition(sample(0, 30, span) == nil && sample(60, 0, span + 60) == nil)
            precondition(sample(120, 0, span + 120) == nil, "A moving forecast is not a new cycle")
            select("delayed")
            precondition(sample(0, 30, span) == nil && sample(60, 0, span + 70, age: 10) == nil)
            precondition(sample(120, 0, span + 130, age: 10) == nil,
                         "An extra ten seconds spent waiting for the response cannot establish a reset")
            select("delay-after-reset")
            precondition(sample(0, 30, 3600) == nil && sample(60, 0, span + 60) == nil)
            precondition(sample(120, 0, span + 130, age: 10) == at(60),
                         "Response jitter must not lose a real reset")
            select("roundtrip")
            precondition(sample(0, 50, 60) == nil && sample(60, 0, span + 60) == nil)
            select("other")
            settings.selectAccount("roundtrip", workspace: "workspace", period: plus ? .weekly : .fiveHours)
            select("roundtrip")
            precondition(settings.scheduledResetAt == nil && settings.observation == nil,
                         "A switch through another account must not resurrect the former plan's zero")
            precondition(sample(120, 0, span + 60) == nil)
            select("sleep")
            precondition(sample(0, 50, 60) == nil && sample(60, 0, span + 60) == nil)
            precondition(sample(300, 0, span + 60) == nil && sample(360, 0, span + 60) == at(60),
                         "A pre-sleep zero alone cannot confirm the new reading")
            select("reserved")
            settings.nextAttemptAt = at(span)
            precondition(sample(0, 45, 3600) == nil && sample(60, 0, span) == nil)
            precondition(sample(120, 0, span) == nil && settings.nextAttemptAt == at(span))
            select("invalid")
            precondition(sample(0, 65, 3600) == nil && sample(60, 0, span, age: 61) == nil)
            precondition(sample(130, 0, span) == nil)
            scheduler.apiKeyMode = true
            precondition(sample(190, 0, span) == nil)
            scheduler.apiKeyMode = false
            precondition(sample(250, 100, span) == nil)
            select("unrelated")
            let unrelated = QuotaWindow(usedPercent: 0, windowDurationMins: minutes, resetsAt: at(span).timeIntervalSince1970)
            let other = Quota(primary: nil, secondary: nil, additional: [unrelated], planType: plan)
            precondition(period.window(in: other) == nil)
            if plus {
                precondition(sample(0, 25, 3600) == nil && sample(60, 25, 3600, other: 0) == nil)
                precondition(sample(120, 25, 3600, other: 0) == nil, "Weekly recovery alone cannot wake Plus")
                precondition(sample(180, 0, span, other: 100) == nil && sample(240, 0, span, other: 100) == nil)
                select("activation-retry")
                settings.nextAttemptAt = at(900)
                precondition(sample(835, 0, span) == nil && sample(895, 0, span, age: 10) == nil)
                precondition(sample(955, 0, span) == nil && sample(1015, 0, span) != nil,
                             "Only reads started after backoff can bootstrap an unused account")
            } else {
                precondition(sample(0, 0, span) == nil && sample(60, 0, span) == nil,
                             "First seeing a full Pro balance is not a weekly reset")
            }
        }
    }
}
