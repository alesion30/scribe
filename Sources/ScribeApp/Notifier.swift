import Foundation
import ScribeKit
import UserNotifications

/// What the user chose on a notification, as values that can cross to the main actor.
enum NotificationResponse: Sendable {
    case startRecording(EventOccurrence)
    /// The recording carries the meeting id the prompt was asked for, so a prompt left over from an
    /// earlier recording cannot stop or snooze the one running now.
    case stopAndSave(recording: String)
    case continueRecording(recording: String)
    case open(URL)
}

private enum Category {
    static let startPrompt = "start-prompt"
    static let endPrompt = "end-prompt"
}

private enum Action {
    static let start = "start"
    static let skip = "skip"
    static let stopAndSave = "stop-and-save"
    static let continueRecording = "continue"
}

private enum UserInfoKey {
    static let eventID = "eventID"
    static let eventStart = "eventStart"
    static let recording = "recording"
    static let open = "open"
}

/// Shows the prompts and messages as user notifications and reports what the user chose on them.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onResponse: (NotificationResponse) -> Void = { _ in }

    /// One identifier for every end prompt, so asking again replaces the prompt still on screen.
    private static let endPromptID = "end-prompt"

    private static func startPromptID(_ occurrence: EventOccurrence) -> String {
        "start-prompt.\(occurrence.id).\(occurrence.start.timeIntervalSinceReferenceDate)"
    }

    func register() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Category.startPrompt,
                actions: [
                    UNNotificationAction(identifier: Action.start, title: "開始"),
                    UNNotificationAction(identifier: Action.skip, title: "今回はしない")
                ],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: Category.endPrompt,
                actions: [
                    UNNotificationAction(identifier: Action.stopAndSave, title: "停止して保存"),
                    UNNotificationAction(identifier: Action.continueRecording, title: "続ける")
                ],
                intentIdentifiers: []
            )
        ])
    }

    /// Returns once the user has answered, or at once when they already have.
    func requestAuthorization() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // @Sendable, because UserNotifications answers off the main thread.
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable granted, error in
                if !granted {
                    Log.warning("Notifications are not allowed, so no prompt will show: \(error?.localizedDescription ?? "denied")")
                }
                continuation.resume()
            }
        }
    }

    func promptStart(_ event: CalendarEvent) {
        let content = UNMutableNotificationContent()
        content.title = "録音しますか？"
        content.body = event.title
        content.categoryIdentifier = Category.startPrompt
        // The start goes in as a Double: the coordinator matches the occurrence by an exact Date.
        content.userInfo = [
            UserInfoKey.eventID: event.id,
            UserInfoKey.eventStart: event.start.timeIntervalSinceReferenceDate
        ]
        post(content, identifier: Self.startPromptID(event.occurrence))
    }

    func withdrawStartPrompt(_ occurrence: EventOccurrence) {
        withdraw(Self.startPromptID(occurrence))
    }

    func promptEnd(meetingTitle: String?, recording: String) {
        let content = UNMutableNotificationContent()
        content.title = "会議は終わりましたか？"
        content.body = meetingTitle ?? ""
        content.categoryIdentifier = Category.endPrompt
        content.userInfo = [UserInfoKey.recording: recording]
        post(content, identifier: Self.endPromptID)
    }

    func withdrawEndPrompt() {
        withdraw(Self.endPromptID)
    }

    /// Show a message; clicking it opens `url` when there is one.
    func show(title: String, body: String, opening url: URL? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let url {
            content.userInfo = [UserInfoKey.open: url.absoluteString]
        }
        post(content, identifier: UUID().uuidString)
    }

    private func post(_ content: UNMutableNotificationContent, identifier: String) {
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error {
                Log.warning("Could not show a notification: \(error.localizedDescription)")
            }
        }
    }

    private func withdraw(_ identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    // MARK: - UNUserNotificationCenterDelegate

    // Both are nonisolated: the framework does not promise the main thread, and its objects are not Sendable.

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Without this nothing shows while the app is frontmost, which it is right after its menu was used.
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let chosen = NotificationResponse(response) {
            Task { @MainActor in self.onResponse(chosen) }
        }
        completionHandler()
    }
}

private extension NotificationResponse {
    /// nil for a choice that changes nothing: declining, or clicking the body of a prompt.
    init?(_ response: UNNotificationResponse) {
        let userInfo = response.notification.request.content.userInfo
        switch response.actionIdentifier {
        case Action.start:
            guard let id = userInfo[UserInfoKey.eventID] as? String,
                  let start = userInfo[UserInfoKey.eventStart] as? Double else { return nil }
            self = .startRecording(EventOccurrence(id: id, start: Date(timeIntervalSinceReferenceDate: start)))
        case Action.stopAndSave:
            guard let recording = userInfo[UserInfoKey.recording] as? String else { return nil }
            self = .stopAndSave(recording: recording)
        case Action.continueRecording:
            guard let recording = userInfo[UserInfoKey.recording] as? String else { return nil }
            self = .continueRecording(recording: recording)
        case UNNotificationDefaultActionIdentifier:
            guard let string = userInfo[UserInfoKey.open] as? String, let url = URL(string: string) else { return nil }
            self = .open(url)
        default:
            return nil
        }
    }
}
