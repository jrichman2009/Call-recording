import SwiftUI
import Combine

// MARK: - Session Manager

/// Manages the list of recording sessions and persists metadata.
class SessionManager: ObservableObject {
    @Published var sessions: [RecordingSession] = []
    @Published var isRecording = false
    @Published var elapsedTime: TimeInterval = 0

    private var timer: AnyCancellable?
    private var recordingStartTime: Date?

    /// Returns the output directory for recordings, defaulting to ~/CallRecorder/Recordings/.
    var outputDirectory: URL {
        let saved = UserDefaults.standard.string(forKey: "outputDirectory")
        if let saved = saved {
            return URL(fileURLWithPath: saved)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("CallRecorder/Recordings")
    }

    init() {
        loadSessions()
    }

    /// Starts the elapsed time timer for the current recording.
    func startTimer() {
        recordingStartTime = Date()
        elapsedTime = 0
        timer = Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self, let start = self.recordingStartTime else { return }
                self.elapsedTime = Date().timeIntervalSince(start)
            }
    }

    /// Stops the elapsed time timer.
    func stopTimer() {
        timer?.cancel()
        timer = nil
        recordingStartTime = nil
    }

    /// Adds a completed session and persists the list.
    func addSession(_ session: RecordingSession) {
        sessions.insert(session, at: 0)
        saveSessions()
    }

    /// Updates an existing session by ID and persists.
    func updateSession(_ session: RecordingSession) {
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
            saveSessions()
        }
    }

    /// Returns the most recent sessions, up to the specified count.
    func recentSessions(count: Int = 5) -> [RecordingSession] {
        Array(sessions.prefix(count))
    }

    /// Formatted elapsed time string (MM:SS).
    var elapsedTimeString: String {
        let minutes = Int(elapsedTime) / 60
        let seconds = Int(elapsedTime) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    // MARK: - Persistence

    private var sessionsFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("CallRecorder/sessions.json")
    }

    private func saveSessions() {
        do {
            let data = try JSONEncoder().encode(sessions)
            try data.write(to: sessionsFileURL)
        } catch {
            print("Failed to save sessions: \(error)")
        }
    }

    private func loadSessions() {
        guard let data = try? Data(contentsOf: sessionsFileURL) else { return }
        sessions = (try? JSONDecoder().decode([RecordingSession].self, from: data)) ?? []
    }
}

// MARK: - Menu Bar Controller

/// Controls the menu bar status item, popover, and recording lifecycle.
class MenuBarController: ObservableObject {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    let sessionManager = SessionManager()
    private var audioCaptureEngine: AudioCaptureEngine?
    private var silenceTimer: Timer?
    private var pulseTimer: Timer?
    private var isPulseOn = false

    init() {
        setupStatusItem()
        setupPopover()
    }

    /// Creates the NSStatusItem with a microphone icon in the menu bar.
    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "CallRecorder")
            button.action = #selector(togglePopover)
            button.target = self
        }
    }

    /// Configures the popover that appears when clicking the menu bar icon.
    private func setupPopover() {
        popover = NSPopover()
        popover.contentSize = NSSize(width: 320, height: 400)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(controller: self)
                .environmentObject(sessionManager)
        )
    }

    /// Toggles the popover visibility when the menu bar icon is clicked.
    @objc func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    /// Starts recording system audio and microphone input.
    func startRecording() {
        Task { @MainActor in
            sessionManager.isRecording = true
            sessionManager.startTimer()
            updateMenuBarIcon(recording: true)
            startPulseAnimation()

            audioCaptureEngine = AudioCaptureEngine()
            do {
                try await audioCaptureEngine?.startCapture(outputDirectory: sessionManager.outputDirectory)
                startSilenceDetection()
            } catch {
                sessionManager.isRecording = false
                sessionManager.stopTimer()
                updateMenuBarIcon(recording: false)
                stopPulseAnimation()
                showError("Failed to start recording: \(error.localizedDescription)")
            }
        }
    }

    /// Stops the current recording, saves the session, and triggers transcription if enabled.
    func stopRecording() {
        Task { @MainActor in
            sessionManager.isRecording = false
            sessionManager.stopTimer()
            updateMenuBarIcon(recording: false)
            stopPulseAnimation()
            stopSilenceDetection()

            guard let engine = audioCaptureEngine,
                  let fileURL = engine.outputFileURL else { return }

            await engine.stopCapture()

            var session = RecordingSession(
                audioFileURL: fileURL,
                date: Date(),
                duration: sessionManager.elapsedTime
            )
            sessionManager.addSession(session)

            // Auto-transcribe if enabled
            if UserDefaults.standard.bool(forKey: "autoTranscribe") {
                await transcribeSession(&session)
            }
        }
    }

    /// Transcribes a recorded session using whisper.cpp.
    func transcribeSession(_ session: inout RecordingSession) async {
        let transcriptionEngine = TranscriptionEngine()

        guard transcriptionEngine.isModelAvailable() else {
            showError("Whisper model not found. Please download it from Settings.")
            return
        }

        session.status = .transcribing
        sessionManager.updateSession(session)

        do {
            let transcriptURL = try await transcriptionEngine.transcribe(audioFileURL: session.audioFileURL)
            session.transcriptFileURL = transcriptURL
            session.status = .transcribed
            sessionManager.updateSession(session)

            // Auto-summarize if enabled
            if UserDefaults.standard.bool(forKey: "autoSummarize") {
                await summarizeSession(&session)
            }
        } catch {
            session.status = .error(error.localizedDescription)
            sessionManager.updateSession(session)
            showError("Transcription failed: \(error.localizedDescription)")
        }
    }

    /// Summarizes a transcribed session using the Claude API.
    func summarizeSession(_ session: inout RecordingSession) async {
        guard let transcriptURL = session.transcriptFileURL else {
            showError("No transcript available for summarization.")
            return
        }

        let summaryEngine = SummaryEngine()

        guard summaryEngine.hasAPIKey() else {
            showError("Claude API key not configured. Please add it in Settings.")
            return
        }

        session.status = .summarizing
        sessionManager.updateSession(session)

        do {
            let transcript = try String(contentsOf: transcriptURL, encoding: .utf8)
            let summaryURL = try await summaryEngine.summarize(
                transcript: transcript,
                outputDirectory: transcriptURL.deletingLastPathComponent(),
                baseFilename: transcriptURL.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "_transcript", with: "")
            )
            session.summaryFileURL = summaryURL
            session.status = .summarized
            sessionManager.updateSession(session)
        } catch {
            session.status = .error(error.localizedDescription)
            sessionManager.updateSession(session)
            showError("Summarization failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Menu Bar Icon

    private func updateMenuBarIcon(recording: Bool) {
        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: recording ? "record.circle.fill" : "mic.fill",
                accessibilityDescription: recording ? "Recording" : "CallRecorder"
            )
            button.contentTintColor = recording ? .red : nil
        }
    }

    private func startPulseAnimation() {
        pulseTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            guard let self = self, let button = self.statusItem.button else { return }
            self.isPulseOn.toggle()
            button.contentTintColor = self.isPulseOn ? .red : .red.withAlphaComponent(0.3)
        }
    }

    private func stopPulseAnimation() {
        pulseTimer?.invalidate()
        pulseTimer = nil
    }

    // MARK: - Silence Detection

    /// Starts a timer that auto-stops recording after 5 minutes of silence.
    private func startSilenceDetection() {
        resetSilenceTimer()
    }

    private func resetSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
            self?.stopRecording()
        }
    }

    private func stopSilenceDetection() {
        silenceTimer?.invalidate()
        silenceTimer = nil
    }

    // MARK: - Error Handling

    /// Displays an error alert to the user. Errors are never silenced.
    private func showError(_ message: String) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "CallRecorder Error"
            alert.informativeText = message
            alert.alertStyle = .critical
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}

// MARK: - Menu Bar Popover View

/// The SwiftUI view displayed in the menu bar popover.
struct MenuBarPopoverView: View {
    @ObservedObject var controller: MenuBarController
    @EnvironmentObject var sessionManager: SessionManager

    var body: some View {
        VStack(spacing: 12) {
            // Header
            HStack {
                Text("CallRecorder")
                    .font(.headline)
                Spacer()
                Button(action: openSettings) {
                    Image(systemName: "gear")
                        .font(.title3)
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 4)

            Divider()

            // Recording controls
            if sessionManager.isRecording {
                VStack(spacing: 8) {
                    HStack {
                        Circle()
                            .fill(.red)
                            .frame(width: 10, height: 10)
                        Text("Recording")
                            .foregroundColor(.red)
                            .font(.subheadline.bold())
                        Spacer()
                        Text(sessionManager.elapsedTimeString)
                            .font(.system(.body, design: .monospaced))
                    }

                    Button(action: { controller.stopRecording() }) {
                        HStack {
                            Image(systemName: "stop.circle.fill")
                            Text("Stop Recording")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            } else {
                Button(action: { controller.startRecording() }) {
                    HStack {
                        Image(systemName: "record.circle")
                        Text("Start Recording")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            Divider()

            // Recent sessions
            Text("Recent Sessions")
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity, alignment: .leading)

            if sessionManager.recentSessions().isEmpty {
                Text("No recordings yet")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                ForEach(sessionManager.recentSessions()) { session in
                    SessionRowView(session: session, controller: controller)
                }
            }

            Spacer()

            // Footer
            Button("Quit CallRecorder") {
                NSApplication.shared.terminate(nil)
            }
            .font(.caption)
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
        }
        .padding()
        .frame(width: 320, height: 400)
    }

    private func openSettings() {
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
}

// MARK: - Session Row View

/// Displays a single recording session in the popover list.
struct SessionRowView: View {
    let session: RecordingSession
    @ObservedObject var controller: MenuBarController

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayName)
                    .font(.caption.bold())
                    .lineLimit(1)
                Text(session.statusLabel)
                    .font(.caption2)
                    .foregroundColor(session.statusColor)
            }

            Spacer()

            if session.status == .transcribed {
                Button("Summarize") {
                    Task {
                        var mutableSession = session
                        await controller.summarizeSession(&mutableSession)
                    }
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 2)
    }
}
