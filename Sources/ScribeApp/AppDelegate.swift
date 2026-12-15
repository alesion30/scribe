import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = MeetingController()
    private var statusItem: StatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = StatusItem(controller: controller)
        controller.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Quitting, logging out and shutting down all come through here, and none may cost a recording.
        Task {
            await controller.stopAndFinishSaving()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
