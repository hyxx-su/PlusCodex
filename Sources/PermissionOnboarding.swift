import AppKit
import UserNotifications

/// Routes notification setup through the native macOS controls.
final class PermissionOnboarding {
    private static let didOpenDeniedSettings = "notificationOnboarding.openedDeniedSettings"
    private static let notificationsSettings = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"

    private enum Phase {
        case idle, deferred, reading(afterRequest: Bool), requesting
    }

    private let defaults: UserDefaults
    private let notificationsNeeded: () -> Bool
    private let readAuthorization: (@escaping (UNAuthorizationStatus, UNAlertStyle) -> Void) -> Void
    private let requestAuthorization: (@escaping () -> Void) -> Void
    private let openSystemSettings: (URL) -> Bool
    private let isPresentationBlocked: () -> Bool
    private var phase = Phase.idle
    private var readGeneration = 0
    private var handledLaunch = false
    private var pendingLaunch = false
    private var permissionSelection: Bool?
    private var pendingEnablements: [() -> Bool] = []
    var onAuthorizationChange: ((UNAuthorizationStatus, UNAlertStyle) -> Void)?

    init(defaults: UserDefaults = .standard,
         notificationsNeeded: @escaping () -> Bool,
         readAuthorization: @escaping (@escaping (UNAuthorizationStatus, UNAlertStyle) -> Void) -> Void = { completion in
             UNUserNotificationCenter.current().getNotificationSettings { completion($0.authorizationStatus, $0.alertStyle) }
         },
         requestAuthorization: @escaping (@escaping () -> Void) -> Void = { completion in
             UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
                 if let error { NSLog("PlusCodex notification authorization: %@", error.localizedDescription) }
                 completion()
             }
         },
         openSystemSettings: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
         isPresentationBlocked: @escaping () -> Bool = {
             NSApp.modalWindow != nil || NSApp.windows.contains { $0.attachedSheet != nil }
         }) {
        self.defaults = defaults
        self.notificationsNeeded = notificationsNeeded
        self.readAuthorization = readAuthorization
        self.requestAuthorization = requestAuthorization
        self.openSystemSettings = openSystemSettings
        self.isPresentationBlocked = isPresentationBlocked
    }

    static func notificationSettingsURL(bundleID: String? = Bundle.main.bundleIdentifier) -> URL {
        var components = URLComponents(string: notificationsSettings)!
        if let bundleID { components.queryItems = [URLQueryItem(name: "id", value: bundleID)] }
        return components.url!
    }

    func checkIfNeeded() {
        guard !handledLaunch, notificationsNeeded() else { return }
        pendingLaunch = true
        startIfIdle()
    }

    func enableNotifications(ifStillEnabled: @escaping () -> Bool = { true }) {
        pendingEnablements.append(ifStillEnabled)
        startIfIdle()
    }

    func setNotificationPermission(_ enabled: Bool) {
        permissionSelection = enabled
        startIfIdle()
    }

    func refreshAuthorization() {
        // A return from System Settings can overtake an earlier read. Only the
        // newest result may update the switch or resolve a pending action.
        readGeneration += 1
        let generation = readGeneration
        readAuthorization { [weak self] status, style in
            DispatchQueue.main.async {
                guard let self, self.readGeneration == generation else { return }
                if status != .denied { self.defaults.removeObject(forKey: Self.didOpenDeniedSettings) }
                self.onAuthorizationChange?(status, style)
                if case .reading(let afterRequest) = self.phase {
                    self.route(status, afterRequest: afterRequest)
                }
            }
        }
    }

    private func startIfIdle() {
        guard case .idle = phase else { return }
        route(nil, afterRequest: false)
    }

    private func route(_ status: UNAuthorizationStatus?, afterRequest: Bool) {
        let manual = permissionSelection == true || pendingEnablements.contains { $0() }
        let disabling = permissionSelection == false
        guard disabling || manual || (pendingLaunch && notificationsNeeded()) else {
            finish()
            return
        }
        // A modal can also appear during the OS read. Keep one retry and
        // re-read the permission once presentation is safe again.
        if isPresentationBlocked() {
            phase = .deferred
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.route(nil, afterRequest: afterRequest)
            }
            return
        }
        guard let status else {
            phase = .reading(afterRequest: afterRequest)
            refreshAuthorization()
            return
        }

        handledLaunch = true
        switch status {
        case .notDetermined where !disabling && !afterRequest:
            phase = .requesting
            requestAuthorization { [weak self] in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.phase = .reading(afterRequest: true)
                    self.refreshAuthorization()
                }
            }
            return
        case .denied where !disabling:
            // Respect a fresh refusal. An explicit later action can retry.
            let key = Self.didOpenDeniedSettings
            if !afterRequest, (manual || !defaults.bool(forKey: key)),
               openSystemSettings(Self.notificationSettingsURL()) {
                defaults.set(true, forKey: key)
            }
        case .authorized, .provisional:
            if disabling { _ = openSystemSettings(Self.notificationSettingsURL()) }
        default:
            break
        }
        finish()
    }

    private func finish() {
        pendingLaunch = false
        pendingEnablements.removeAll()
        permissionSelection = nil
        phase = .idle
    }
}
