import AppKit
import ScribeKit

/// The menu bar item: shows whether a recording is running and offers starting, stopping and quitting.
@MainActor
final class StatusItem: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let controller: MeetingController
    /// Runs only while recording, to advance the elapsed time.
    private var clock: Timer?

    init(controller: MeetingController) {
        self.controller = controller
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        // Digits of one width, so the item does not shift its neighbours every second.
        item.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

        controller.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        guard case .recording(let recording) = controller.state else {
            clock?.invalidate()
            clock = nil
            item.button?.image = NSImage(systemSymbolName: "mic", accessibilityDescription: "Scribe")
            item.button?.title = ""
            return
        }

        let elapsed = Duration.seconds(Int(Date().timeIntervalSince(recording.startedAt)))
        item.button?.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Scribe 録音中")
        item.button?.title = elapsed.formatted(.time(pattern: .hourMinuteSecond))

        guard clock == nil else { return }
        let clock = Timer(timeInterval: 1, repeats: true) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // Common modes, so the time keeps running while the menu is open.
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        switch controller.state {
        case .recording(let recording):
            // No action, so it shows as a label.
            menu.addItem(withTitle: "録音中: \(recording.event.map(\.menuTitle) ?? "予定なし")", action: nil, keyEquivalent: "")
            menu.addItem(menuItem("停止して保存", #selector(stopAndSave)))
        case .idle:
            for event in controller.ongoingEvents() {
                let start = menuItem("「\(event.menuTitle)」を録音", #selector(startRecording(_:)))
                start.representedObject = event
                menu.addItem(start)
            }
            menu.addItem(menuItem("予定なしで録音", #selector(startRecording(_:))))
        }

        menu.addItem(.separator())
        menu.addItem(menuItem("Scribe を終了", #selector(quit)))
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    /// An item without an event starts a recording that is linked to none.
    @objc private func startRecording(_ sender: NSMenuItem) {
        controller.startRecording(event: sender.representedObject as? CalendarEvent)
    }

    @objc private func stopAndSave() {
        controller.stopAndSave()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

private extension CalendarEvent {
    var menuTitle: String { title.isEmpty ? "無題の予定" : title }
}
