import AppKit
import Foundation

/// A message for the user about a meeting run, shown by the menu bar app.
package struct Notice: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Sendable {
        case succeeded
        case failed
        case stale
    }

    package var kind: Kind
    package var title: String
    package var body: String
    package var url: String?
    package var meetingId: String?

    package init(kind: Kind, title: String, body: String, url: String? = nil, meetingId: String? = nil) {
        self.kind = kind
        self.title = title
        self.body = body
        self.url = url
        self.meetingId = meetingId
    }

    /// Distributed notification name the app listens on.
    package static let notificationName = Notification.Name("com.scribe.notice")
    package static let appBundleIdentifier = "com.scribe.app"
    static let payloadKey = "payload"

    /// userInfo carrying the notice as a JSON string, since distributed notifications only pass plist values.
    package func userInfo() throws -> [String: String] {
        let json = try JSONEncoder().encode(self)
        // JSONEncoder only emits UTF-8, so the conversion cannot fail.
        return [Self.payloadKey: String(bytes: json, encoding: .utf8) ?? ""]
    }

    package init?(userInfo: [AnyHashable: Any]?) {
        guard let payload = userInfo?[Self.payloadKey] as? String,
              let notice = try? JSONDecoder().decode(Notice.self, from: Data(payload.utf8))
        else { return nil }
        self = notice
    }

    /// Hand the notice to the app, or show it with osascript when the app is not running to relay it.
    package func post() {
        Log.status("\(title): \(body)" + (url.map { " \($0)" } ?? ""))

        if !NSRunningApplication.runningApplications(withBundleIdentifier: Self.appBundleIdentifier).isEmpty {
            do {
                DistributedNotificationCenter.default().postNotificationName(
                    Self.notificationName,
                    object: nil,
                    userInfo: try userInfo(),
                    deliverImmediately: true
                )
                return
            } catch {
                Log.warning("Could not encode the notice for the app: \(error.localizedDescription)")
            }
        }
        showWithOsascript()
    }

    private func showWithOsascript() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // Title and body arrive as argv, so a meeting title is never parsed as AppleScript.
        process.arguments = [
            "-e", "on run argv",
            "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
            "-e", "end run",
            title,
            url.map { "\(body)\n\($0)" } ?? body
        ]
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            Log.warning("Could not show a notification: \(error.localizedDescription)")
        }
    }
}
