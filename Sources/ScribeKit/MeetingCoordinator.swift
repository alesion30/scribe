import Foundation

/// A calendar event as the app shell hands it over, all-day and declined events already dropped.
package struct CalendarEvent: Sendable, Equatable {
    package let id: String
    package let title: String
    package let start: Date
    package let end: Date
    package let attendees: [String]

    package init(id: String, title: String, start: Date, end: Date, attendees: [String]) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.attendees = attendees
    }

    package var occurrence: EventOccurrence { EventOccurrence(id: id, start: start) }

    package func isOngoing(at now: Date) -> Bool { start <= now && now < end }
}

/// One occurrence of an event: a recurring event repeats its id, so the start tells them apart.
package struct EventOccurrence: Sendable, Hashable {
    package let id: String
    package let start: Date

    package init(id: String, start: Date) {
        self.id = id
        self.start = start
    }
}

/// What is known about a meeting when its recording starts, for its meta.json.
package struct MeetingInfo: Sendable, Equatable {
    /// nil for a meeting started by hand without an event.
    package let title: String?
    package let attendees: [String]

    init(event: CalendarEvent?) {
        title = event?.title
        attendees = event?.attendees ?? []
    }
}

package enum StopReason: Sendable, Equatable {
    case user
    case maxDuration
    /// Capture ended on its own partway through; what it got is saved like any other stop.
    case captureStopped
}

package enum MeetingEffect: Sendable, Equatable {
    case promptStart(CalendarEvent)
    /// The prompt for this occurrence can no longer be acted on, so the shell should take it down.
    case withdrawStartPrompt(EventOccurrence)
    case startRecording(MeetingInfo)
    /// Shown again while one is up, so the shell should replace rather than stack it.
    case promptEnd
    case withdrawEndPrompt
    case stopRecording(StopReason)
}

package enum EndPrompt: Sendable, Equatable {
    case notShown
    /// Up and unanswered since then.
    case shown(at: Date)
    /// Answered with continue; asking again waits until then.
    case snoozed(until: Date)
}

package struct Recording: Sendable, Equatable {
    /// The event whose end prompts the end of the recording; nil for a meeting started without one.
    package let event: CalendarEvent?
    package let startedAt: Date
    package var endPrompt: EndPrompt
}

package enum MeetingState: Sendable, Equatable {
    /// Start prompts stay answerable only while idle, so they live here and go when a recording starts.
    case idle(startPrompts: [CalendarEvent])
    case recording(Recording)
}

/// Decides when to offer starting and ending a meeting recording, driven by the app shell.
///
/// Pure and clock-injected, so the rules can be tested without calendar, notification or audio access.
/// Prompt answers arrive whenever the user gets to them, so every input is accepted in every state.
package struct MeetingCoordinator: Sendable {
    package static let silenceBeforeEndPrompt: TimeInterval = 3 * 60
    package static let endPromptInterval: TimeInterval = 10 * 60
    /// Caps the disk a forgotten recording can fill.
    package static let maxRecordingDuration: TimeInterval = 4 * 60 * 60

    package private(set) var state: MeetingState = .idle(startPrompts: [])

    /// Outside the state, so an occurrence is offered once even with a recording in between.
    private var offered: Set<EventOccurrence> = []

    package init() {}

    /// `silence` is the current recording's, from its SilenceTracker; it is ignored while idle.
    package mutating func tick(now: Date, events: [CalendarEvent], silence: TimeInterval) -> [MeetingEffect] {
        switch state {
        case .idle(let shown):
            let ongoing = events.filter { $0.isOngoing(at: now) }
            let ongoingOccurrences = Set(ongoing.map(\.occurrence))

            // An event that ended or left the calendar can no longer be started from its prompt.
            let startPrompts = shown.filter { ongoingOccurrences.contains($0.occurrence) }
            var effects = shown
                .filter { !ongoingOccurrences.contains($0.occurrence) }
                .map { MeetingEffect.withdrawStartPrompt($0.occurrence) }

            let new = ongoing.filter { !offered.contains($0.occurrence) }
            offered.formUnion(new.map(\.occurrence))
            effects += new.map(MeetingEffect.promptStart)

            state = .idle(startPrompts: startPrompts + new)
            return effects

        case .recording(var recording):
            // Checked first: past the cap the recording stops, whatever prompt it was due.
            if now.timeIntervalSince(recording.startedAt) >= Self.maxRecordingDuration {
                return stop(recording, reason: .maxDuration)
            }

            let eventEnded = recording.event.map { now >= $0.end } ?? false
            let silent = silence >= Self.silenceBeforeEndPrompt
            // Once asked, the owner's rule is to ask again on schedule whether or not a trigger still holds.
            let triggered = eventEnded || silent || recording.endPrompt != .notShown
            guard triggered, recording.endPrompt.allowsAsking(at: now) else { return [] }

            recording.endPrompt = .shown(at: now)
            state = .recording(recording)
            return [.promptEnd]
        }
    }

    /// The user chose to record from the start prompt for `occurrence`.
    package mutating func startFromPrompt(_ occurrence: EventOccurrence, now: Date) -> [MeetingEffect] {
        // A click on a stale prompt can beat the tick that would have withdrawn it, e.g. right after wake.
        guard case .idle(let startPrompts) = state,
              let event = startPrompts.first(where: { $0.occurrence == occurrence }),
              event.isOngoing(at: now) else { return [] }
        return start(event: event, now: now, startPrompts: startPrompts)
    }

    /// The user started recording by hand, linked to `event` when one is under way.
    package mutating func startManually(event: CalendarEvent?, now: Date) -> [MeetingEffect] {
        guard case .idle(let startPrompts) = state else { return [] }
        return start(event: event, now: now, startPrompts: startPrompts)
    }

    package mutating func stopAndSave() -> [MeetingEffect] {
        guard case .recording(let recording) = state else { return [] }
        return stop(recording, reason: .user)
    }

    package mutating func continueRecording(now: Date) -> [MeetingEffect] {
        guard case .recording(var recording) = state, case .shown = recording.endPrompt else { return [] }
        recording.endPrompt = .snoozed(until: now.addingTimeInterval(Self.endPromptInterval))
        state = .recording(recording)
        return []
    }

    /// Capture ended on its own after it went live, so the recording stops with what it has.
    package mutating func captureStopped() -> [MeetingEffect] {
        guard case .recording(let recording) = state else { return [] }
        return stop(recording, reason: .captureStopped)
    }

    /// Capture could not be set up, so nothing was recorded and there is nothing to stop.
    package mutating func recordingStartFailed() -> [MeetingEffect] {
        guard case .recording = state else { return [] }
        state = .idle(startPrompts: [])
        return []
    }

    // MARK: - Private

    private mutating func start(
        event: CalendarEvent?,
        now: Date,
        startPrompts: [CalendarEvent]
    ) -> [MeetingEffect] {
        if let event {
            offered.insert(event.occurrence)
        }
        state = .recording(Recording(event: event, startedAt: now, endPrompt: .notShown))

        let withdrawn = startPrompts.map { MeetingEffect.withdrawStartPrompt($0.occurrence) }
        return withdrawn + [.startRecording(MeetingInfo(event: event))]
    }

    private mutating func stop(_ recording: Recording, reason: StopReason) -> [MeetingEffect] {
        state = .idle(startPrompts: [])
        let withdrawn: [MeetingEffect] = if case .shown = recording.endPrompt { [.withdrawEndPrompt] } else { [] }
        return withdrawn + [.stopRecording(reason)]
    }
}

private extension EndPrompt {
    /// Asked again only once the interval has passed, counted from the unanswered prompt or from continue.
    func allowsAsking(at now: Date) -> Bool {
        switch self {
        case .notShown:
            return true
        case .shown(let at):
            return now >= at.addingTimeInterval(MeetingCoordinator.endPromptInterval)
        case .snoozed(let until):
            return now >= until
        }
    }
}
