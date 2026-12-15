/// Output format for a transcript.
package enum TranscriptFormat: String, CaseIterable, Codable, Sendable {
    /// One line per segment, no timestamps.
    case txt
    /// SubRip subtitles: numbered cues with `HH:MM:SS,mmm` ranges.
    case srt
    /// WebVTT subtitles: a `WEBVTT` header followed by `HH:MM:SS.mmm` ranges.
    case vtt
}
