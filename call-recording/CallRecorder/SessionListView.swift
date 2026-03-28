import SwiftUI

// MARK: - Session List View

/// A standalone view displaying all recorded sessions with their status,
/// along with options to open files, transcribe, and summarize.
struct SessionListView: View {
    @EnvironmentObject var sessionManager: SessionManager
    @ObservedObject var controller: MenuBarController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("All Recordings")
                    .font(.title2.bold())
                Spacer()
                Button(action: openRecordingsFolder) {
                    Image(systemName: "folder")
                }
                .buttonStyle(.plain)
                .help("Open recordings folder in Finder")
            }
            .padding()

            Divider()

            // Session list
            if sessionManager.sessions.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.slash")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text("No recordings yet")
                        .font(.headline)
                        .foregroundColor(.secondary)
                    Text("Click the mic icon in the menu bar to start recording.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(sessionManager.sessions) { session in
                    SessionDetailRow(session: session, controller: controller)
                }
            }
        }
    }

    /// Opens the recordings folder in Finder.
    private func openRecordingsFolder() {
        let url = sessionManager.outputDirectory
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Session Detail Row

/// A detailed row view for a single session in the full session list.
struct SessionDetailRow: View {
    let session: RecordingSession
    @ObservedObject var controller: MenuBarController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Date and duration
            HStack {
                Text(session.displayName)
                    .font(.body.bold())
                Spacer()
                Text(session.durationString)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }

            // Status
            HStack(spacing: 4) {
                statusIcon
                Text(session.statusLabel)
                    .font(.caption)
                    .foregroundColor(session.statusColor)
            }

            // Actions
            HStack(spacing: 8) {
                Button("Open Audio") {
                    NSWorkspace.shared.open(session.audioFileURL)
                }
                .font(.caption)
                .buttonStyle(.bordered)

                if let transcriptURL = session.transcriptFileURL {
                    Button("Open Transcript") {
                        NSWorkspace.shared.open(transcriptURL)
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }

                if let summaryURL = session.summaryFileURL {
                    Button("Open Summary") {
                        NSWorkspace.shared.open(summaryURL)
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }

                Spacer()

                // Transcribe button (if only recorded)
                if session.status == .recorded {
                    Button("Transcribe") {
                        Task {
                            var mutableSession = session
                            await controller.transcribeSession(&mutableSession)
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.borderedProminent)
                }

                // Summarize button (if transcribed)
                if session.status == .transcribed {
                    Button("Summarize") {
                        Task {
                            var mutableSession = session
                            await controller.summarizeSession(&mutableSession)
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// Returns the appropriate SF Symbol for the session status.
    @ViewBuilder
    private var statusIcon: some View {
        switch session.status {
        case .recorded:
            Image(systemName: "circle.fill")
                .font(.system(size: 6))
                .foregroundColor(.secondary)
        case .transcribing, .summarizing:
            ProgressView()
                .controlSize(.mini)
        case .transcribed:
            Image(systemName: "doc.text.fill")
                .font(.caption2)
                .foregroundColor(.blue)
        case .summarized:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption2)
                .foregroundColor(.green)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundColor(.red)
        }
    }
}
