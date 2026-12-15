import AppKit
import UserNotifications

@main struct PermissionOnboardingChecks {
    static func main() {
        _ = NSApplication.shared
        let suite = "PlusCodex.PermissionOnboardingChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var reads = 0
        var requests = 0
        var opened: [URL] = []
        func launch(_ status: UNAuthorizationStatus, enabled: Bool = true, settingsOpens: Bool = true) {
            let before = reads
            let onboarding = PermissionOnboarding(defaults: defaults, notificationsNeeded: { enabled },
                readAuthorization: { completion in
                    reads += 1
                    completion(status, .banner)
                },
                requestAuthorization: { _ in requests += 1 },
                openSystemSettings: { url in opened.append(url); return settingsOpens })
            onboarding.checkIfNeeded()
            onboarding.checkIfNeeded()
            drainMainQueue()
            withExtendedLifetime(onboarding) {}
            precondition(reads == before + (enabled ? 1 : 0))
        }

        launch(.notDetermined, enabled: false)
        launch(.denied, enabled: false)
        precondition(requests == 0 && opened.isEmpty, "Disabled notifications do not prompt or open Settings")

        launch(.notDetermined)
        precondition(requests == 1 && opened.isEmpty, "First launch directly requests OS consent")

        launch(.denied, settingsOpens: false)
        launch(.denied)
        launch(.denied)
        let settingsURL = PermissionOnboarding.notificationSettingsURL()
        precondition(opened == [settingsURL, settingsURL] && requests == 1,
                     "If opening Settings fails, retry next launch and stop after opening once")
        let url = URLComponents(url: settingsURL, resolvingAgainstBaseURL: false)!
        precondition(url.scheme == "x-apple.systempreferences" &&
            url.path == "com.apple.Notifications-Settings.extension" &&
            url.queryItems == [URLQueryItem(name: "id", value: Bundle.main.bundleIdentifier!)])

        launch(.authorized)
        launch(.provisional)
        precondition(opened.count == 2 && requests == 1, "Granted users see no permission UI")

        launch(.denied)
        precondition(opened.count == 3 && requests == 1, "A new denial can open Settings again")
        launch(.notDetermined)
        precondition(requests == 2 && opened.count == 3, "Resetting permission permits a new native prompt")
        print("PASS: native consent for fresh installs, one Settings open per denial, disabled and authorized notifications, retry after failed open")

        verifyDeferredRequest(defaults)
        verifyCancelledAndOverlappingRequests(defaults)
        print("PASS: deferred permission checks, cancelled enablement, shared consent, stale replies and explicit retry")
    }

    private static func verifyDeferredRequest(_ defaults: UserDefaults) {
        var modal = true, sheet = false
        var reads: [(UNAuthorizationStatus, UNAlertStyle) -> Void] = []
        var requests: [() -> Void] = []
        var updates: [UNAuthorizationStatus] = []
        let onboarding = PermissionOnboarding(defaults: defaults, notificationsNeeded: { true },
            readAuthorization: { reads.append($0) }, requestAuthorization: { requests.append($0) },
            openSystemSettings: { _ in preconditionFailure("No settings while granting consent") },
            isPresentationBlocked: { modal || sheet })
        onboarding.onAuthorizationChange = { status, _ in updates.append(status) }
        onboarding.checkIfNeeded()
        onboarding.checkIfNeeded()
        precondition(reads.isEmpty && requests.isEmpty)
        modal = false
        waitUntil { reads.count == 1 }

        // The sheet appeared after the permission read began.
        sheet = true
        reads.removeFirst()(.notDetermined, .none)
        drainMainQueue()
        precondition(requests.isEmpty)
        sheet = false
        waitUntil { reads.count == 1 }
        onboarding.enableNotifications()
        reads.removeFirst()(.notDetermined, .none)
        drainMainQueue()
        onboarding.enableNotifications()
        onboarding.checkIfNeeded()
        precondition(requests.count == 1 && reads.isEmpty,
                     "Launch, deferred and manual actions share one outstanding prompt")
        requests.removeFirst()()
        waitUntil { reads.count == 1 }
        reads.removeFirst()(.authorized, .alert)
        drainMainQueue()
        onboarding.checkIfNeeded()
        precondition(updates.last == .authorized && reads.isEmpty && requests.isEmpty)

        onboarding.refreshAuthorization()
        onboarding.refreshAuthorization()
        let before = updates.count
        reads.removeLast()(.provisional, .banner)
        reads.removeLast()(.denied, .none)
        drainMainQueue()
        precondition(updates.count == before + 1 && updates.last == .provisional,
                     "An old reply cannot undo the refresh after returning from Settings")
    }

    private static func verifyCancelledAndOverlappingRequests(_ defaults: UserDefaults) {
        var needed = true
        var kindEnabled = true
        var status = UNAuthorizationStatus.notDetermined
        var requests: [() -> Void] = []
        var opens = 0
        let onboarding = PermissionOnboarding(defaults: defaults, notificationsNeeded: { needed },
            readAuthorization: { $0(status, .banner) }, requestAuthorization: { requests.append($0) },
            openSystemSettings: { _ in opens += 1; return true })
        onboarding.checkIfNeeded()
        onboarding.enableNotifications(ifStillEnabled: { kindEnabled })
        needed = false
        kindEnabled = false
        drainMainQueue()
        precondition(requests.isEmpty && opens == 0, "Do not prompt for an action cancelled during the read")

        needed = true
        onboarding.checkIfNeeded()
        drainMainQueue()
        precondition(requests.count == 1, "A cancelled read must not consume the launch check")
        status = .denied
        requests.removeFirst()()
        drainMainQueue()
        drainMainQueue()
        precondition(opens == 0, "Do not immediately redirect a launch-only denial")
        onboarding.enableNotifications()
        onboarding.enableNotifications()
        drainMainQueue()
        precondition(opens == 1, "Manual actions can retry a denial, coalescing concurrent clicks")

        status = .notDetermined
        needed = false
        onboarding.enableNotifications(ifStillEnabled: { kindEnabled })
        onboarding.enableNotifications()
        drainMainQueue()
        precondition(requests.count == 1, "An explicit action is independent of the launch policy")
        requests.removeFirst()()
        drainMainQueue()
        drainMainQueue()
        precondition(requests.isEmpty && opens == 1, "A failed native request must not loop or imply denial")
        onboarding.enableNotifications()
        drainMainQueue()
        precondition(requests.count == 1, "The user can retry after a failed native request")
        onboarding.enableNotifications(ifStillEnabled: { kindEnabled })
        status = .denied
        requests.removeFirst()()
        drainMainQueue()
        drainMainQueue()
        precondition(requests.isEmpty && opens == 1, "A new refusal must not open a second permission UI")
        onboarding.enableNotifications()
        waitUntil { opens == 2 }
    }

    private static func drainMainQueue() {
        var done = false
        DispatchQueue.main.async { done = true }
        waitUntil { done }
    }

    private static func waitUntil(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(condition(), "Timed out waiting for the permission coordinator")
    }
}
