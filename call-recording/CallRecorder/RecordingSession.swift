import Foundation
import SwiftUI

// MARK: - Recording Session

/// Represents a single recording session with its metadata and processing status.
struct RecordingSession: Identifiable, Codable {
    let id: UUID
    let audioFileURL: URL
    let date: Date
    let duration: TimeInterval
    var transcriptFileURL: URL?
    var summaryFileURL: URL?
    var status: SessionStatus

    init(
        id: UUID = UUID(),
        audioFileURL: URL,
        date: Date,
        duration: TimeInterval,
        transcriptFileURL: URL? = nil,
        summaryFileURL: URL? = nil,
        status: SessionStatus = .recorded
    ) {
        self.id = id
        self.audioFileURL = audioFileURL
        self.date = date
        self.duration = duration
        self.transcriptFileURL = transcriptFileURL
        self.summaryFileURL = summaryFileURL
        self.status = status
    }

    /// A human-readable display name derived from the audio filename and date.
    var displayName: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// A formatted string representing the recording duration.
    var durationString: String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// A user-facing label describing the current session status.
    var statusLabel: String {
        switch status {
        case .recorded:
            return "Recorded (\(durationString))"
        case .transcribing:
            return "Transcribing..."
        case .transcribed:
            return "Transcribed"
        case .summarizing:
            return "Summarizing..."
        case .summarized:
            return "Summarized"
        case .error(let message):
            return "Error: \(message)"
        }
    }

    /// The color associated with the current session status.
    var statusColor: Color {
        switch status {
        case .recorded:
            return .secondary
        case .transcribing, .summarizing:
            return .orange
        case .transcribed:
            return .blue
        case .summarized:
            return .green
        case .error:
            return .red
        }
    }
}

// MARK: - Session Status

/// The processing status of a recording session.
enum SessionStatus: Codable, Equatable {
    case recorded
    case transcribing
    case transcribed
    case summarizing
    case summarized
    case error(String)

    // Custom Codable conformance for associated value
    enum CodingKeys: String, CodingKey {
        case type, message
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .recorded:
            try container.encode("recorded", forKey: .type)
        case .transcribing:
            try container.encode("transcribing", forKey: .type)
        case .transcribed:
            try container.encode("transcribed", forKey: .type)
        case .summarizing:
            try container.encode("summarizing", forKey: .type)
        case .summarized:
            try container.encode("summarized", forKey: .type)
        case .error(let message):
            try container.encode("error", forKey: .type)
            try container.encode(message, forKey: .message)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "recorded": self = .recorded
        case "transcribing": self = .transcribing
        case "transcribed": self = .transcribed
        case "summarizing": self = .summarizing
        case "summarized": self = .summarized
        case "error":
            let message = try container.decode(String.self, forKey: .message)
            self = .error(message)
        default: self = .recorded
        }
    }
}
