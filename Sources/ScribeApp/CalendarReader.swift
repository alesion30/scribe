import EventKit
import ScribeKit

/// Reads the user's calendar as the events the coordinator decides on.
@MainActor
final class CalendarReader {
    private let store = EKEventStore()

    /// Returns once the user has answered, or at once when they already have.
    func requestAccess() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // @Sendable, because EventKit answers off the main thread.
            store.requestFullAccessToEvents { @Sendable granted, error in
                if !granted {
                    Log.warning("No access to the calendar, so meetings are not detected: \(error?.localizedDescription ?? "denied")")
                }
                continuation.resume()
            }
        }
    }

    /// Events under way at `now`, without all-day events and the ones the user declined.
    func events(at now: Date) -> [CalendarEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(1), calendars: nil)
        return store.events(matching: predicate).compactMap(CalendarEvent.init(event:))
    }
}

private extension CalendarEvent {
    init?(event: EKEvent) {
        let participants = event.attendees ?? []
        let declined = participants.contains { $0.isCurrentUser && $0.participantStatus == .declined }
        guard !event.isAllDay, !declined else { return nil }

        self.init(
            // Unsaved events have no eventIdentifier; none come out of a fetch, but the type allows it.
            id: event.eventIdentifier ?? event.calendarItemIdentifier,
            title: event.title ?? "",
            start: event.startDate,
            end: event.endDate,
            attendees: participants.compactMap(\.displayName)
        )
    }
}

private extension EKParticipant {
    /// The name, or the address of its `mailto:` URL for a participant the calendar knows only by email.
    var displayName: String? {
        if let name, !name.isEmpty { return name }
        // Read through KVC, which tolerates a nil that the nonnull `url` would turn into a trap.
        guard let url = value(forKey: "URL") as? NSURL else { return nil }
        return url.resourceSpecifier ?? url.absoluteString
    }
}
