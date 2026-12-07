import AppKit
import Sparkle

/// Sparkle owns download, signature verification, installation and restart.
/// Only the short checking phase is reflected in the menu's existing loader.
final class AppUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let supportsUpdates = Bundle.main.object(forInfoDictionaryKey: "PlusCodexBeta") as? Bool != true

    var onCheckingChanged: ((Bool) -> Void)?
    var onUpdateAvailable: ((String, String) -> Void)?
    var onWillPresentUpdate: (() -> Void)?
    private(set) var updateAwaitingChoice = false
    private(set) var isChecking = false
    private var timeout: Timer?
    private var started = false
    private(set) var userCheckPending = false
    private var updateAvailability: NSKeyValueObservation?
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)

    func start() {
        // Beta builds stay on the tester's version until a separate beta feed exists.
        guard Self.supportsUpdates else { return }
        do {
            // SUAllowsAutomaticUpdates=false also overrides old persisted silent-install
            // preferences. Checks remain automatic; installation requires a choice.
            try controller.updater.start()
            started = true
            // Sparkle may become busy again immediately after finishing a check.
            // Retry a queued user action when the updater is ready to accept it.
            updateAvailability = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
                guard change.newValue == true else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.userCheckPending else { return }
                    self.checkForUpdates()
                }
            }
            if userCheckPending {
                checkForUpdates()
            } else {
                // Run immediately on launch, independent of Sparkle's periodic schedule.
                controller.updater.checkForUpdatesInBackground()
            }
        } catch {
            finishChecking()
            NSLog("PlusCodex updater configuration: %@", error.localizedDescription)
        }
    }

    func checkOnMenuOpen() {
        if updateAwaitingChoice {
            presentUpdateInFocus()
            return
        }
        guard started, !isChecking, !controller.updater.sessionInProgress,
              controller.updater.canCheckForUpdates else { return }
        beginChecking()
        controller.updater.checkForUpdatesInBackground()
    }

    func checkForUpdates() {
        guard Self.supportsUpdates else { return }
        // A menu or notification click can arrive during a background check.
        // Present as soon as Sparkle can accept a user-initiated check.
        userCheckPending = true
        guard started, updateAwaitingChoice || controller.updater.canCheckForUpdates else { return }
        userCheckPending = false
        onWillPresentUpdate?()
        // The interactive check can also find a version skipped in the background.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.started else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.controller.checkForUpdates(nil)
        }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        // The standard dialog is retained, but explicitly focused for this dockless app.
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                   forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        updateAwaitingChoice = true
        let focusRequested = userCheckPending
        userCheckPending = false
        if !handleShowingUpdate || focusRequested { presentUpdateInFocus() }
    }

    private func presentUpdateInFocus() {
        guard updateAwaitingChoice else { return }
        checkForUpdates()
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        updateAwaitingChoice = false
    }

    func standardUserDriverWillFinishUpdateSession() {
        updateAwaitingChoice = false
        finishChecking()
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        beginChecking()
    }

    private func beginChecking() {
        timeout?.invalidate()
        if !isChecking {
            isChecking = true
            onCheckingChanged?(true)
        }
        // A slow/offline update server must never block access to usage or quit.
        let timer = Timer(timeInterval: 15, repeats: false) { [weak self] _ in self?.finishChecking() }
        timeout = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        finishChecking()
        onUpdateAvailable?(item.displayVersionString, item.versionString)
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { finishChecking() }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        finishChecking()
        NSLog("PlusCodex update check: %@", error.localizedDescription)
    }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        finishChecking()
    }

    private func finishChecking() {
        timeout?.invalidate()
        timeout = nil
        guard isChecking else { return }
        isChecking = false
        onCheckingChanged?(false)
    }
}
