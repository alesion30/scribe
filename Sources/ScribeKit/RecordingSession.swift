import Foundation

/// A finished recording session and the wall-clock span it covered.
package struct RecordingResult {
    package let samples: [Float]
    /// nil when nothing was captured and no file was written.
    package let wavPath: String?
    package let startedAt: Date
    package let endedAt: Date
}

/// One recording, from creating its directory to the mixed WAV.
///
/// Deciding when to stop is left to the caller, so a terminal key and a menu item can both end it.
package final class RecordingSession {
    package let output: String
    package let startedAt: Date

    private let capture: AudioCapture
    private var captureTask: Task<Void, Never>?

    /// `startedAt` comes from the caller because the default output name is derived from it.
    ///
    /// - Parameter onActivity: called from the capture queues, about twice a second per source, so keep it cheap.
    package init(
        output: String,
        startedAt: Date,
        captureMic: Bool,
        captureSystem: Bool,
        onActivity: @escaping @Sendable (AudioActivity) -> Void = { _ in }
    ) throws {
        let paths = RecordingPaths(output: output)
        try paths.prepareDirectory()

        self.output = output
        self.startedAt = startedAt
        capture = AudioCapture(captureMic: captureMic, captureSystem: captureSystem, paths: paths, onActivity: onActivity)
    }

    /// Start capturing in the background.
    ///
    /// - Parameters:
    ///   - onStarted: called once every requested source is live.
    ///   - onFailure: called when capture could not be set up. Follow it with `abandon()`, not `finish()`.
    ///   - onInterrupted: called when capture ends on its own after `onStarted`, as when the system
    ///     audio stream stops with an error. What was recorded until then is still there for `finish()`.
    package func start(
        onStarted: @escaping @Sendable () -> Void,
        onFailure: @escaping @Sendable (any Error) -> Void,
        onInterrupted: @escaping @Sendable (any Error) -> Void
    ) {
        let capture = capture
        captureTask = Task {
            var isLive = false
            do {
                try await capture.startCapture(onStarted: {
                    isLive = true
                    onStarted()
                })
            } catch {
                if isLive { onInterrupted(error) } else { onFailure(error) }
            }
        }
    }

    /// Stop capturing and mix the per-source recordings into `output`.
    package func finish() throws -> RecordingResult {
        let result = capture.stopCapture()
        let endedAt = Date()
        captureTask?.cancel()

        let samples: [Float]
        do {
            samples = try RecordingFinalizer.finalize(result, to: output)
        } catch {
            Log.error("Failed to write \(output): \(error.localizedDescription)")
            Self.reportKeptSources(result.sources)
            throw error
        }

        return RecordingResult(
            samples: samples,
            wavPath: samples.isEmpty ? nil : output,
            startedAt: startedAt,
            endedAt: endedAt
        )
    }

    /// Stop after a failed start without mixing, leaving the per-source recordings on disk.
    package func abandon() {
        captureTask?.cancel()
        Self.reportKeptSources(capture.stopCapture().sources)
    }

    /// Report the per-source recordings left behind when the mixed WAV never happened.
    private static func reportKeptSources(_ sources: [CapturedSource]) {
        for source in sources {
            Log.status("  Source recording kept: \(source.path)")
        }
    }
}
