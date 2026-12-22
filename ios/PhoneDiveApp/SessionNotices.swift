import Foundation
#if os(iOS)
import UIKit
@preconcurrency import UserNotifications
#endif

/// Debounces streaming answers into one notification per utterance, deduplicates
/// identical replies, and rate-limits transient session issue notices.
@MainActor
public final class SessionNotices {
    public enum Event: Equatable, Sendable {
        case answer(text: String, isQuestion: Bool)
        case issue(String)
    }

    private let post: (Event) -> Void
    private let delay: Duration
    private let retryDelay: Duration
    private let issueCooldownSeconds: TimeInterval
    private let nowProvider: () -> TimeInterval

    private var queued: Task<Void, Never>?
    private var trouble: Task<Void, Never>?
    private var pending: String?
    private var delivered: String?
    private var warned = false
    private var reportedOutage = false
    private var lastIssueAt: TimeInterval?

    public init(
        delay: Duration = .milliseconds(380),
        retryDelay: Duration = .seconds(20),
        issueCooldownSeconds: TimeInterval = 60,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        post: @escaping (Event) -> Void
    ) {
        self.delay = delay
        self.retryDelay = retryDelay
        self.issueCooldownSeconds = issueCooldownSeconds
        self.nowProvider = now
        self.post = post
    }

    /// Detects English, Arabic, and full-width clarifying questions.
    public static func isQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix("?") || trimmed.hasSuffix("？") || trimmed.hasSuffix("؟") {
            return true
        }
        return LiveQuestionDetector.isClarifyingQuestion(trimmed)
    }

    /// Queues an answer or clarifying question. Streaming Live fragments coalesce
    /// over `delay`; complete replies or explicit `ask` prompts can flush immediately.
    public func answer(_ raw: String, immediate: Bool = false) {
        let value = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(420))
        guard !value.isEmpty else { return }
        recovered()
        guard value != pending || immediate else { return }
        queued?.cancel()
        queued = nil
        pending = value
        if immediate {
            flush()
            return
        }
        queued = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.flush()
        }
    }

    public func flush() {
        queued?.cancel()
        queued = nil
        defer { pending = nil }
        guard let value = pending, delivered != value else { return }
        delivered = value
        post(.answer(text: value, isQuestion: Self.isQuestion(value)))
    }

    /// Clears a pending stall warning once control or a response recovers.
    public func recovered() {
        trouble?.cancel()
        trouble = nil
        warned = false
    }

    /// Schedules an outage notice if controls remain offline past `retryDelay`.
    public func stalled(message: String) {
        guard trouble == nil, !warned, !reportedOutage else { return }
        trouble = Task { [weak self, retryDelay] in
            do { try await Task.sleep(for: retryDelay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.reportedOutage = true
            self.issue(message)
        }
    }

    /// Posts a rate-limited issue notice.
    public func issue(_ raw: String) {
        let text = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(320))
        guard !text.isEmpty else { return }
        trouble?.cancel()
        trouble = nil
        let now = nowProvider()
        guard !warned, lastIssueAt.map({ now - $0 >= issueCooldownSeconds }) ?? true else { return }
        lastIssueAt = now
        warned = true
        post(.issue(text))
    }

    /// Flushes any pending answer, optionally posts a session-end reason, and resets state.
    public func finish(_ reason: String? = nil) {
        recovered()
        flush()
        if let reason {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                post(.issue(trimmed))
            }
        }
        delivered = nil
        lastIssueAt = nil
        reportedOutage = false
        warned = false
    }
}

#if os(iOS)
extension SessionNotices {
    static func requestIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    static func local(_ desk: NoticeDesk, onSpoken: ((String) -> Void)? = nil) -> SessionNotices {
        SessionNotices { [weak desk] event in
            if case .answer(let value, _) = event {
                onSpoken?(value)
            }
            guard let desk else { return }
            guard UIApplication.shared.applicationState != .active,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            switch event {
            case .answer(let value, let isQuestion):
                desk.postAnswer(value, isQuestion: isQuestion)
            case .issue(let message):
                desk.postIssue(message)
            }
        }
    }
}

/// Interactive notification delegate that lets the owner read PhoneDive replies,
/// answer clarifying questions via inline text reply, and approve/deny sensitive
/// steps right from a notification banner in any app — without opening PhoneDive.
@MainActor
final class NoticeDesk: NSObject, UNUserNotificationCenterDelegate {
    static let replyCategory = "phonedive.reply"
    static let consentCategory = "phonedive.consent"
    static let threadIdentifier = "phonedive.session"

    private static let answerNotificationID = "phonedive.notice.answer"
    private static let issueNotificationID = "phonedive.notice.issue"
    private static let confirmNotificationID = "phonedive.notice.confirm"

    private static let actionReply = "phonedive.action.reply"
    private static let actionAllow = "phonedive.action.allow"
    private static let actionDeny = "phonedive.action.deny"

    var onChoice: ((UUID, Bool) -> Void)?
    var onReply: ((String) -> Void)?
    /// Fired when PhoneDive asks a question while backgrounded but notifications are disabled.
    var onUnseenQuestion: (() -> Void)?

    private let center = UNUserNotificationCenter.current()
    private var appLanguage: String = "en"

    override init() {
        super.init()
        center.delegate = self
        registerCategories(lang: "en")
    }

    func registerCategories(lang: String) {
        appLanguage = lang
        let replyAction = UNTextInputNotificationAction(
            identifier: Self.actionReply,
            title: L10n.t("notif.action.reply", lang: lang),
            options: [.authenticationRequired],
            textInputButtonTitle: L10n.t("notif.action.send", lang: lang),
            textInputPlaceholder: L10n.t("notif.reply_placeholder", lang: lang)
        )
        let allowAction = UNNotificationAction(
            identifier: Self.actionAllow,
            title: L10n.t("notif.action.allow", lang: lang),
            options: [.authenticationRequired]
        )
        let denyAction = UNNotificationAction(
            identifier: Self.actionDeny,
            title: L10n.t("notif.action.deny", lang: lang),
            options: [.destructive]
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.replyCategory, actions: [replyAction], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.consentCategory, actions: [allowAction, denyAction], intentIdentifiers: []),
        ])
    }

    private func canDisplayBanner() async -> Bool {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus == .authorized && settings.alertSetting == .enabled
    }

    func postAnswer(_ value: String, isQuestion: Bool) {
        let content = UNMutableNotificationContent()
        content.title = isQuestion
            ? L10n.t("notif.title.asks", lang: appLanguage)
            : L10n.t("notif.title.reply", lang: appLanguage)
        content.body = value
        content.categoryIdentifier = Self.replyCategory
        content.threadIdentifier = Self.threadIdentifier
        if isQuestion {
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            Task { [weak self] in
                guard let self else { return }
                if await !self.canDisplayBanner() {
                    self.onUnseenQuestion?()
                }
            }
        }
        let req = UNNotificationRequest(identifier: Self.answerNotificationID, content: content, trigger: nil)
        center.add(req) { _ in }
    }

    func postIssue(_ message: String) {
        let content = UNMutableNotificationContent()
        content.title = L10n.t("notif.title.reply", lang: appLanguage)
        content.body = message
        content.threadIdentifier = Self.threadIdentifier
        let req = UNNotificationRequest(identifier: Self.issueNotificationID, content: content, trigger: nil)
        center.add(req) { _ in }
    }

    /// Shows an actionable Allow / Don't Allow banner when the app is not in front.
    @discardableResult
    func showConfirm(id: UUID, question: String, autoProceedSeconds: Int = 0) async -> Bool {
        guard UIApplication.shared.applicationState != .active,
              UIApplication.shared.isProtectedDataAvailable,
              await canDisplayBanner() else {
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = L10n.t("notif.title.confirm", lang: appLanguage)
        if autoProceedSeconds > 0 {
            content.subtitle = L10n.f("confirm.auto_proceed_hint", lang: appLanguage, autoProceedSeconds)
        }
        content.body = question
        content.categoryIdentifier = Self.consentCategory
        content.threadIdentifier = Self.threadIdentifier
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["ask": id.uuidString]
        let req = UNNotificationRequest(identifier: Self.confirmNotificationID, content: content, trigger: nil)
        return (try? await center.add(req)) != nil
    }

    func withdrawConfirm() {
        center.removeDeliveredNotifications(withIdentifiers: [Self.confirmNotificationID])
        center.removePendingNotificationRequests(withIdentifiers: [Self.confirmNotificationID])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show pairing code banners even while active; suppress redundant session banners in-app.
        let id = notification.request.identifier
        let options: UNNotificationPresentationOptions = (id == "phonedive.pair") ? [.banner, .sound] : []
        completionHandler(options)
    }

    private struct UncheckedCompletion: @unchecked Sendable {
        let run: () -> Void
    }

    /// iOS terminates the app if `done()` runs off the main thread; avoid the async delegate overload.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler done: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let id = (response.notification.request.content.userInfo["ask"] as? String).flatMap(UUID.init)
        let words = (response as? UNTextInputNotificationResponse)?.userText
        let finish = UncheckedCompletion(run: done)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                switch action {
                case Self.actionAllow:
                    if let id { self.onChoice?(id, true) }
                case Self.actionDeny:
                    if let id { self.onChoice?(id, false) }
                case Self.actionReply:
                    if let words {
                        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            self.onReply?(trimmed)
                        }
                    }
                default:
                    break
                }
            }
            finish.run()
        }
    }
}
#endif
