@preconcurrency import BackgroundTasks
import Foundation
import UIKit

/// Keeps a user-initiated pairing session alive while the user switches to
/// Settings → Privacy & Security → Developer Mode using iOS 26/27's official
/// `BGContinuedProcessingTask` API, with `UIBackgroundTask` fallback.
@MainActor
final class PairingBackgroundTask {
    enum Phase: Int64 {
        case starting = 1
        case codeShown = 2
        case saving = 3
        case done = 4

        var subtitleKey: String {
            switch self {
            case .starting: "pair.bg.starting"
            case .codeShown: "pair.bg.open_settings"
            case .saving: "pair.bg.saving"
            case .done: "pair.bg.done"
            }
        }
    }

    private var identifier: String?
    private var task: BGContinuedProcessingTask?
    private var fallbackID: UIBackgroundTaskIdentifier = .invalid
    private var phase: Phase = .starting
    private var pendingSubmit: (() -> Void)?

    var isRunning: Bool { task != nil || fallbackID != .invalid }

    func begin(onExpired: @escaping @MainActor () -> Void) {
        finish(success: false)
        phase = .starting

        // Short-term fallback lease in case iOS defers or declines continued processing.
        fallbackID = UIApplication.shared.beginBackgroundTask(withName: "PhoneDivePairing") { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.task != nil {
                    self.releaseFallback()
                } else {
                    self.finish(success: false)
                    onExpired()
                }
            }
        }

        // Submit the continued processing task immediately while foregrounded (or when leaving for Settings).
        let submitNow: () -> Void = { [weak self] in
            self?.submitContinuedTask(onExpired: onExpired)
        }
        pendingSubmit = submitNow
        submitNow()
    }

    /// Re-triggers handoff when transitioning to Settings if the earlier submit hadn't launched yet.
    func prepareForSettings() {
        let work = pendingSubmit
        pendingSubmit = nil
        work?()
    }

    func update(_ next: Phase) {
        phase = next
        guard let task else { return }
        task.updateTitle(L10n.t("pair.bg.title"), subtitle: L10n.t(next.subtitleKey))
        task.progress.completedUnitCount = next.rawValue
    }

    func finish(success: Bool) {
        pendingSubmit = nil
        if let id = identifier {
            identifier = nil
            if let work = task {
                task = nil
                work.expirationHandler = nil
                work.setTaskCompleted(success: success)
            } else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
            }
        }
        releaseFallback()
    }

    private func releaseFallback() {
        guard fallbackID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(fallbackID)
        fallbackID = .invalid
    }

    private func submitContinuedTask(onExpired: @escaping @MainActor () -> Void) {
        guard identifier == nil,
              UIApplication.shared.applicationState != .background,
              let bundle = Bundle.main.bundleIdentifier else { return }

        let id = bundle + ".pair." + UUID().uuidString
        let allowed = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        guard allowed.contains(bundle + ".pair.*") else { return }

        identifier = id
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] received in
            MainActor.assumeIsolated {
                guard let self,
                      self.identifier == id,
                      self.task == nil,
                      let work = received as? BGContinuedProcessingTask else {
                    received.setTaskCompleted(success: false)
                    return
                }
                self.task = work
                work.progress.totalUnitCount = 4
                self.update(self.phase)
                work.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.identifier == id else { return }
                        self.finish(success: false)
                        onExpired()
                    }
                }
                self.releaseFallback()
            }
        }
        guard registered else {
            identifier = nil
            return
        }

        let request = BGContinuedProcessingTaskRequest(
            identifier: id,
            title: L10n.t("pair.bg.title"),
            subtitle: L10n.t(phase.subtitleKey)
        )
        request.strategy = .fail
        Task { [weak self] in
            guard self?.identifier == id else { return }
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
                if self?.identifier != id {
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
                }
            } catch {
                guard let self, self.identifier == id, self.task == nil else { return }
                self.identifier = nil
            }
        }
    }
}
