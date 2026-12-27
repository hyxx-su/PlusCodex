import Foundation

enum CodexWakePeriod: Int {
    case fiveHours = 300
    case weekly = 10080

    init(quota: Quota?) {
        let plan = quota?.resolvedPlan(fallback: nil) ?? ""
        self = CodexAccount.isProPlan(plan) ? .weekly : .fiveHours
    }

    var interval: TimeInterval { TimeInterval(rawValue) * 60 }

    func window(in quota: Quota?) -> QuotaWindow? {
        // A model-specific allowance cannot establish a new Codex cycle.
        if let primary = quota?.primary, primary.windowDurationMins == rawValue { return primary }
        if let secondary = quota?.secondary, secondary.windowDurationMins == rawValue { return secondary }
        return nil
    }
}

enum CodexWakeSchedule {
    static func resetDate(now: Date, lastAttemptAt: Date?, quota: Quota?) -> Date? {
        let period = CodexWakePeriod(quota: quota)
        guard let window = period.window(in: quota),
              let seconds = window.resetsAt, seconds.isFinite else { return nil }
        let reset = Date(timeIntervalSince1970: seconds)
        guard reset > (lastAttemptAt ?? .distantPast),
              reset.timeIntervalSince(now) > -period.interval else { return nil }
        return reset
    }

    static func initialDate(now: Date, lastAttemptAt: Date?, quota: Quota?) -> Date {
        let earliest = max(now, lastAttemptAt?.addingTimeInterval(CodexWakePeriod(quota: quota).interval) ?? now)
        guard let reset = resetDate(now: now, lastAttemptAt: lastAttemptAt, quota: quota) else { return earliest }
        return max(earliest, reset)
    }

    static func shouldSubmit(now: Date, due: Date, targetReset: Date?,
                             currentReset: Date?, fetchedAt: Date?) -> Bool {
        guard now >= due, let targetReset, now >= targetReset,
              let currentReset, currentReset.timeIntervalSince1970.isFinite,
              let fetchedAt, fetchedAt >= due, fetchedAt <= now else { return false }
        // A future timestamp may already describe the next cycle. It must not
        // cancel an overdue wake. The caller separately checks available quota.
        return true
    }

    static func revisedReset(now: Date, targetReset: Date?, currentReset: Date?) -> Date? {
        guard let currentReset else { return nil }
        guard let targetReset else { return currentReset }
        guard now < targetReset else { return nil }
        // A repeatedly revised forecast must not keep postponing a pending
        // wake. Earlier deadlines are useful; later ones belong to a future
        // cycle until this reservation has actually been processed.
        guard currentReset.timeIntervalSince(targetReset) < -1 else { return nil }
        return currentReset
    }
}

/// All entry points run on the main thread. The potentially slow Codex process
/// runs on a worker queue, while a persisted attempt time prevents duplicates.
final class CodexWakeScheduler {
    private let settings: CodexWakeSettings
    private var inFlightRead: (fetchedAt: Date, account: String?, veto: CodexWakeSettings.Observation?)?
    private var hasApplicableWindow = true
    private struct EarlyReset {
        let account: String?
        let period: CodexWakePeriod
        let first: CodexWakeSettings.Observation
        let receivedAt: Date

        func matches(_ reading: CodexWakeSettings.Observation, now: Date) -> Bool {
            let shift = reading.resetAt.timeIntervalSince(first.resetAt)
            // The server can measure a rolling window at any point
            // between each request and its response.
            let rolling = shift >= reading.fetchedAt.timeIntervalSince(receivedAt) - 2
                && shift <= now.timeIntervalSince(first.fetchedAt) + 2
            return abs(shift) <= 1 || rolling
        }
    }
    private var earlyReset: EarlyReset?
    // Suspend an outstanding submission without changing saved ChatGPT preferences.
    var apiKeyMode = false {
        didSet {
            if apiKeyMode {
                earlyReset = nil
                hasApplicableWindow = false
            }
        }
    }

    init(settings: CodexWakeSettings) { self.settings = settings }

    /// The app supplies a verified rate-limit read, never the cached menu value.
    func tick(quota: Quota, offline: Bool, quotaFetchedAt: Date, now: Date = Date()) {
        guard !apiKeyMode, QuotaSnapshot.isFresh(requestStartedAt: quotaFetchedAt, now: now) else { return }
        if let inFlightRead {
            // A newer read during model lookup or chat preparation can only veto this send.
            // Do not re-arm it if another zero arrives before the worker checks again.
            guard quotaFetchedAt > inFlightRead.fetchedAt else { return }
            guard settings.accountIdentity == inFlightRead.account else {
                hasApplicableWindow = false
                return
            }
            self.inFlightRead?.fetchedAt = quotaFetchedAt
            let window = CodexWakePeriod(quota: quota).window(in: quota)
            hasApplicableWindow = hasApplicableWindow && !offline && window?.usedPercent == 0
                && window?.resetsAt.map { $0.isFinite && $0 > now.timeIntervalSince1970 } == true
                && quota.windows.allSatisfy { (0..<100).contains($0.usedPercent) }
            guard !offline, let window, (0...100).contains(window.usedPercent) else { return }
            if window.usedPercent > 0 {
                settings.hasObservedUsage = true
            } else if inFlightRead.veto != nil || !quota.windows.contains(where: { $0.usedPercent == 100 }) {
                return
            }
            // A manual start takes precedence over a blocked sibling, even if
            // a later poll rounds the usage back down to zero.
            let reset = window.resetsAt.flatMap { $0.isFinite && $0 > now.timeIntervalSince1970
                ? Date(timeIntervalSince1970: $0) : nil }
            if let end = reset ?? settings.observation?.resetAt {
                self.inFlightRead?.veto = .init(fetchedAt: quotaFetchedAt, resetAt: end, usedPercent: window.usedPercent)
            }
            return
        }
        guard settings.enabled, !offline else { return }
        guard let cycle = prepareAttempt(quota: quota, offline: offline,
                                         quotaFetchedAt: quotaFetchedAt, now: now),
              let windowEnd = settings.observation?.resetAt else { return }

        let modelID = settings.modelID
        let effort = settings.effort
        let message = settings.message
        let previousThreadID = settings.threadID
        let accountIdentity = settings.accountIdentity
        let authRevision = CodexAuthRevision.current()
        // Reserve the slot before launching a worker. If the app crashes while
        // the request is in flight, a relaunch must not submit a duplicate.
        settings.nextAttemptAt = now.addingTimeInterval(CodexWakePeriod(quota: quota).interval)
        inFlightRead = (quotaFetchedAt, accountIdentity, nil)
        NSLog("PlusCodex wake started: scheduled=%.0f observed=%.0f",
              cycle.timeIntervalSince1970, now.timeIntervalSince1970)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var submissionStarted = false
            var submitted = false
            var shouldRetry = false
            var failureMessage: String?
            do {
                try CodexWakeClient.sendHello(modelID: modelID, effort: effort, message: message,
                                              previousThreadID: previousThreadID,
                                              shouldProceed: {
                                                  guard CodexAuthRevision.current() == authRevision else { return false }
                                                  return DispatchQueue.main.sync {
                                                      self?.apiKeyMode == false && self?.settings.enabled == true
                                                          && self?.settings.accountIdentity == accountIdentity
                                                          && self?.hasApplicableWindow == true
                                                  }
                                              },
                                              onThreadPrepared: {
                                                  let id = $0
                                                  DispatchQueue.main.sync {
                                                      if CodexAuthRevision.current() == authRevision,
                                                         self?.settings.accountIdentity == accountIdentity {
                                                          self?.settings.recordThreadID(id)
                                                      }
                                                  }
                                              },
                                              onTurnCompletedSuccessfully: {
                                                  submitted = true
                                                  NSLog("PlusCodex wake completed: scheduled=%.0f", cycle.timeIntervalSince1970)
                                                  DispatchQueue.main.sync {
                                                      self?.settings.recordResult(account: accountIdentity,
                                                          completedAt: Date(), cycle: cycle, failure: nil,
                                                          retryAt: nil, windowEnd: windowEnd)
                                                  }
                                              },
                                              onTurnStartRequested: { submissionStarted = true },
                                              onModelResolved: {
                                                  let model = $0
                                                  DispatchQueue.main.sync {
                                                      if CodexAuthRevision.current() == authRevision,
                                                         self?.settings.accountIdentity == accountIdentity {
                                                          self?.settings.select(model)
                                                      }
                                                  }
                                              })
            } catch CodexWakeError.cancelled {
                // A newer usage report, account change or disabled feature can cancel preparation.
                shouldRetry = !submissionStarted
            } catch {
                failureMessage = error.localizedDescription
                NSLog("PlusCodex wake message failed: %@", error.localizedDescription)
                let definiteRejection = (error as? CodexWakeError)?.isDefiniteServerRejection == true
                // A timeout or disconnect after sending is ambiguous: retrying
                // could duplicate a turn the server already accepted.
                shouldRetry = !submitted && (!submissionStarted || definiteRejection)
            }
            DispatchQueue.main.async {
                defer { self?.inFlightRead = nil }
                if !submitted {
                    if self?.restoreVetoedSchedule(cycle: cycle, submissionStarted: submissionStarted,
                                                   failure: failureMessage) == true { return }
                    self?.settings.recordResult(account: accountIdentity, completedAt: nil,
                        cycle: cycle, failure: failureMessage,
                        retryAt: shouldRetry ? Date().addingTimeInterval(15 * 60) : nil)
                    if self?.settings.accountIdentity == accountIdentity, self?.hasApplicableWindow == false {
                        self?.settings.clearPendingSchedule()
                    }
                }
            }
        }
    }

    // Only a known pre-send cancellation can release the in-flight reservation.
    // Keep the confirmed cycle when another limit is full, but require two fresh
    // readings. A manual start instead retires that cycle until its new deadline.
    func restoreVetoedSchedule(cycle: Date, submissionStarted: Bool, failure: String?) -> Bool {
        guard !submissionStarted, !apiKeyMode, let inFlightRead,
              settings.accountIdentity == inFlightRead.account, let veto = inFlightRead.veto else { return false }
        let manual = veto.usedPercent > 0
        settings.scheduledResetAt = manual ? veto.resetAt : cycle
        settings.observation = manual ? veto : nil
        settings.recordResult(account: inFlightRead.account, completedAt: nil, cycle: cycle, failure: failure,
                              retryAt: failure == nil ? cycle : Date().addingTimeInterval(15 * 60))
        return true
    }

    func testHookBeginPreparation(at fetchedAt: Date) {
        inFlightRead = (fetchedAt, settings.accountIdentity, nil)
    }

    var testHookPreparationValid: Bool { hasApplicableWindow }

    /// Planning is synchronous and transport-free. The cycle deadline and the
    /// retry/reservation date are independent, persisted values.
    func prepareAttempt(quota: Quota?, offline: Bool, quotaFetchedAt: Date?, now: Date) -> Date? {
        guard !apiKeyMode, !offline else { return nil }
        let period = CodexWakePeriod(quota: quota)
        reconcileWindow(quota: quota, fetchedAt: quotaFetchedAt, now: now)
        guard settings.enabled, let window = period.window(in: quota) else { return nil }
        var previous = settings.observation
        let pending = earlyReset.flatMap { $0.account == settings.accountIdentity && $0.period == period ? $0 : nil }
        if let fetchedAt = quotaFetchedAt {
            guard QuotaSnapshot.isFresh(requestStartedAt: fetchedAt, now: now),
                  fetchedAt >= (settings.lastAttemptAt ?? .distantPast),
                  pending.map({ fetchedAt > $0.first.fetchedAt }) ?? true,
                  previous.map({ fetchedAt > $0.fetchedAt }) ?? true else { return nil }
        }
        guard window.usedPercent.isFinite, (0...100).contains(window.usedPercent),
              let seconds = window.resetsAt, seconds.isFinite else {
            // A fresh partial reply can already show manual use. Never bridge
            // two zeros across it, even when the new deadline is missing.
            if quotaFetchedAt != nil {
                if window.usedPercent > 0 {
                    settings.hasObservedUsage = true
                    if pending != nil { settings.clearPendingSchedule() }
                }
                earlyReset = nil
                settings.observation = nil
            }
            return nil
        }
        let currentReset = Date(timeIntervalSince1970: seconds)
        if let fetchedAt = quotaFetchedAt {
            let reading = CodexWakeSettings.Observation(fetchedAt: fetchedAt, resetAt: currentReset,
                                                        usedPercent: window.usedPercent)
            let supportsEarlyReset = period == .weekly || quota?.resolvedPlan(fallback: nil) == "plus"
            // Keep the last active sample until confirmation. A restart then
            // requires two new empty reads rather than trusting a single zero.
            if supportsEarlyReset, let pending,
               let active = previous, active.usedPercent > 0, active.fetchedAt < pending.first.fetchedAt {
                let elapsed = fetchedAt.timeIntervalSince(pending.first.fetchedAt)
                if pending.matches(reading, now: now), currentReset > now, window.usedPercent == 0, elapsed <= 120 {
                    guard elapsed >= 30 else { return nil }
                    settings.scheduledResetAt = pending.first.fetchedAt
                    // Keep this confirmed early deadline through a temporarily full
                    // sibling limit. Never shorten an existing reservation or retry.
                    if settings.lastAttemptAt != nil && settings.nextAttemptAt == nil {
                        settings.nextAttemptAt = pending.first.fetchedAt
                    }
                    previous = pending.first
                } else if window.usedPercent > 0, currentReset > now, currentReset > active.resetAt {
                    // Someone already started the new cycle. Retire the old alarm.
                    settings.scheduledResetAt = currentReset
                }
            }
            earlyReset = nil
            if supportsEarlyReset, let active = previous, active.usedPercent > 0, window.usedPercent == 0,
               active.resetAt > fetchedAt, currentReset > now,
               // A replay of the pre-wake balance cannot start another early cycle.
               active.resetAt.timeIntervalSince(settings.lastWokenWindowEnd ?? .distantPast) >= -1,
               currentReset.timeIntervalSince(active.resetAt) > now.timeIntervalSince(active.fetchedAt) + 2 {
                // The remaining time must actually increase. A deadline that
                // merely slides forward with each poll is not a surprise reset.
                earlyReset = EarlyReset(account: settings.accountIdentity, period: period,
                                        first: reading, receivedAt: now)
                return nil
            }
            if let previous, fetchedAt.timeIntervalSince(previous.fetchedAt) < 30,
               previous.usedPercent == 0, window.usedPercent == 0 { return nil }
            settings.observation = reading
            if window.usedPercent > 0, !settings.hasObservedUsage { settings.hasObservedUsage = true }
        }
        // Bootstrap a previously unused account without waiting for a moving
        // five-hour forecast. This is a one-time activation policy, not proof
        // of a reset. An existing success/reservation always takes precedence.
        if period == .fiveHours, !settings.hasObservedUsage, settings.lastAttemptAt == nil, settings.completedResetAt == nil,
           let fetchedAt = quotaFetchedAt, let previous,
           previous.fetchedAt >= (settings.nextAttemptAt ?? .distantPast),
           fetchedAt.timeIntervalSince(previous.fetchedAt) >= 30,
           fetchedAt.timeIntervalSince(previous.fetchedAt) <= 120,
           previous.usedPercent == 0, window.usedPercent == 0,
           previous.resetAt > previous.fetchedAt, currentReset > now,
           quota?.windows.allSatisfy({ $0.usedPercent.isFinite && $0.usedPercent >= 0 && $0.usedPercent < 100 }) == true {
            let cycle = min(settings.scheduledResetAt ?? previous.fetchedAt, previous.fetchedAt)
            settings.scheduledResetAt = cycle
            return cycle
        }
        // Recover the next deadline even if the Mac shut down immediately after
        // success, before another usage read could book it. A missed interval
        // results in one catch-up attempt, not a replay of every missed cycle.
        if settings.scheduledResetAt == nil, let lastAttempt = settings.lastAttemptAt {
            if settings.completedResetAt == nil, let legacyDue = settings.nextAttemptAt {
                settings.scheduledResetAt = legacyDue
            } else {
                // Prefer the observed active window after a successful send.
                // A local interval only preserves recovery when no
                // active window has yet been observed (e.g. immediate shutdown).
                settings.scheduledResetAt = quotaFetchedAt != nil && window.usedPercent > 0 && currentReset > now
                    ? currentReset : lastAttempt.addingTimeInterval(period.interval)
            }
        }
        if settings.scheduledResetAt == nil {
            guard currentReset > (settings.completedResetAt ?? .distantPast),
                  currentReset > (settings.lastAttemptAt ?? .distantPast),
                  currentReset.timeIntervalSince(now) > -period.interval else { return nil }
            settings.scheduledResetAt = currentReset
        } else if currentReset > (settings.completedResetAt ?? .distantPast),
                  currentReset > (settings.lastAttemptAt ?? .distantPast),
                  let revised = CodexWakeSchedule.revisedReset(
            now: now, targetReset: settings.scheduledResetAt, currentReset: currentReset) {
            settings.scheduledResetAt = revised
        }
        guard let cycle = settings.scheduledResetAt else { return nil }
        // The selected server cycle can reset early. A pending dispatch or
        // retry remains binding even when the normal interval is shortened.
        let cooldown = settings.lastAttemptAt?.addingTimeInterval(period.interval)
        let due = max(cycle, settings.nextAttemptAt ?? cooldown ?? .distantPast)
        // A newer, stable deadline with usage means another client may have
        // already started the next cycle. Do not spend quota waking it again.
        // Keep retry/in-flight reservations intact even when adopting that cycle.
        if quotaFetchedAt != nil, let previous, previous.fetchedAt >= cycle,
           previous.usedPercent > 0,
           currentReset > now, currentReset > cycle,
           abs(currentReset.timeIntervalSince(previous.resetAt)) <= 1 {
            settings.scheduledResetAt = currentReset
            return nil
        }
        // Zero can be rounded or temporarily stale. Require two separate fresh
        // reads after the deadline, with a future reset, rather than treating
        // any available balance as proof that the previous cycle ended.
        guard CodexWakeSchedule.shouldSubmit(now: now, due: due, targetReset: cycle,
                                             currentReset: currentReset, fetchedAt: quotaFetchedAt) else { return nil }
        guard let fetchedAt = quotaFetchedAt, let previous,
              previous.fetchedAt >= due,
              fetchedAt.timeIntervalSince(previous.fetchedAt) >= 30,
              fetchedAt.timeIntervalSince(previous.fetchedAt) <= 120,
              previous.usedPercent == 0, window.usedPercent == 0,
              previous.resetAt > previous.fetchedAt, currentReset > now else { return nil }
        guard quota?.windows.allSatisfy({
            $0.usedPercent.isFinite && $0.usedPercent >= 0 && $0.usedPercent < 100
        }) == true else { return nil }
        return cycle
    }

    private func reconcileWindow(quota: Quota?, fetchedAt: Date?, now: Date) {
        // A timeout/offline tick is not evidence that the account lost its limit.
        guard let quota, let fetchedAt, QuotaSnapshot.isFresh(requestStartedAt: fetchedAt, now: now) else { return }
        hasApplicableWindow = CodexWakePeriod(quota: quota).window(in: quota) != nil
        if !hasApplicableWindow { earlyReset = nil }
    }
}
