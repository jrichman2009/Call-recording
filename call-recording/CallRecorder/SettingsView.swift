import SwiftUI
import ServiceManagement

// MARK: - Settings View

/// The Settings panel for CallRecorder, accessible via the menu bar gear icon.
/// Provides controls for API key, output folder, auto-transcribe/summarize toggles,
/// launch at login, and whisper model management.
struct SettingsView: View {
    @EnvironmentObject var sessionManager: SessionManager

    @State private var apiKeyInput: String = ""
    @State private var hasAPIKey: Bool = false
    @State private var outputFolderPath: String = ""
    @State private var autoTranscribe: Bool = UserDefaults.standard.bool(forKey: "autoTranscribe")
    @State private var autoSummarize: Bool = UserDefaults.standard.bool(forKey: "autoSummarize")
    @State private var launchAtLogin: Bool = false
    @State private var modelAvailable: Bool = false
    @State private var isDownloadingModel: Bool = false
    @State private var downloadProgress: Double = 0
    @State private var showAlert: Bool = false
    @State private var alertMessage: String = ""

    private let summaryEngine = SummaryEngine()
    private let transcriptionEngine = TranscriptionEngine()

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("General", systemImage: "gear")
                }

            apiKeyTab
                .tabItem {
                    Label("API Key", systemImage: "key")
                }

            modelTab
                .tabItem {
                    Label("Model", systemImage: "brain")
                }
        }
        .frame(width: 480, height: 360)
        .onAppear(perform: loadSettings)
        .alert("CallRecorder", isPresented: $showAlert) {
            Button("OK") {}
        } message: {
            Text(alertMessage)
        }
    }

    // MARK: - General Tab

    private var generalTab: some View {
        Form {
            Section("Output Folder") {
                HStack {
                    TextField("Output folder", text: $outputFolderPath)
                        .textFieldStyle(.roundedBorder)
                        .disabled(true)

                    Button("Choose...") {
                        chooseOutputFolder()
                    }
                }
                Text("Recordings, transcripts, and summaries are saved here.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Automation") {
                Toggle("Auto-transcribe after recording", isOn: $autoTranscribe)
                    .onChange(of: autoTranscribe) { newValue in
                        UserDefaults.standard.set(newValue, forKey: "autoTranscribe")
                    }

                Toggle("Auto-summarize after transcription", isOn: $autoSummarize)
                    .onChange(of: autoSummarize) { newValue in
                        UserDefaults.standard.set(newValue, forKey: "autoSummarize")
                    }
            }

            Section("Startup") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { newValue in
                        setLaunchAtLogin(enabled: newValue)
                    }
            }
        }
        .padding()
    }

    // MARK: - API Key Tab

    private var apiKeyTab: some View {
        Form {
            Section("Claude API Key") {
                if hasAPIKey {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text("API key is configured")
                        Spacer()
                        Button("Remove") {
                            summaryEngine.deleteAPIKey()
                            hasAPIKey = false
                            apiKeyInput = ""
                        }
                        .foregroundColor(.red)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Enter your Anthropic API key to enable AI summarization.")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        SecureField("sk-ant-...", text: $apiKeyInput)
                            .textFieldStyle(.roundedBorder)

                        Button("Save API Key") {
                            saveAPIKey()
                        }
                        .disabled(apiKeyInput.isEmpty)
                    }
                }

                Text("Your API key is stored securely in the macOS Keychain. It is never stored in plaintext or transmitted anywhere except to the Anthropic API.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.top, 4)
            }
        }
        .padding()
    }

    // MARK: - Model Tab

    private var modelTab: some View {
        Form {
            Section("Whisper Model (base.en)") {
                HStack {
                    if modelAvailable {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text("Model installed")
                    } else {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.red)
                        Text("Model not found")
                    }
                    Spacer()
                }

                if !modelAvailable {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The whisper base.en model (\(TranscriptionEngine.modelSizeDescription)) is required for offline transcription.")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        if isDownloadingModel {
                            ProgressView(value: downloadProgress) {
                                Text("Downloading... \(Int(downloadProgress * 100))%")
                                    .font(.caption)
                            }
                        } else {
                            Button("Download Model") {
                                downloadModel()
                            }
                        }
                    }
                }

                Text("Model location: ~/CallRecorder/Models/ggml-base.en.bin")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.top, 4)
            }

            Section("whisper.cpp") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CallRecorder requires whisper.cpp to be installed separately.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("Install via Homebrew: brew install whisper-cpp")
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                    Text("Or build from source: github.com/ggerganov/whisper.cpp")
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding()
    }

    // MARK: - Actions

    /// Loads current settings from UserDefaults and checks model/API key status.
    private func loadSettings() {
        hasAPIKey = summaryEngine.hasAPIKey()
        modelAvailable = transcriptionEngine.isModelAvailable()

        let defaultPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("CallRecorder/Recordings").path
        outputFolderPath = UserDefaults.standard.string(forKey: "outputDirectory") ?? defaultPath
    }

    /// Presents a folder picker for choosing the output directory.
    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Select Output Folder"

        if panel.runModal() == .OK, let url = panel.url {
            outputFolderPath = url.path
            UserDefaults.standard.set(url.path, forKey: "outputDirectory")
        }
    }

    /// Saves the entered API key to the Keychain.
    private func saveAPIKey() {
        do {
            try summaryEngine.saveAPIKey(apiKeyInput)
            hasAPIKey = true
            apiKeyInput = ""
            alertMessage = "API key saved securely to Keychain."
            showAlert = true
        } catch {
            alertMessage = "Failed to save API key: \(error.localizedDescription)"
            showAlert = true
        }
    }

    /// Downloads the whisper model in the background.
    private func downloadModel() {
        isDownloadingModel = true
        downloadProgress = 0

        Task {
            do {
                try await transcriptionEngine.downloadModel { progress in
                    downloadProgress = progress
                }
                await MainActor.run {
                    isDownloadingModel = false
                    modelAvailable = true
                    alertMessage = "Whisper model downloaded successfully."
                    showAlert = true
                }
            } catch {
                await MainActor.run {
                    isDownloadingModel = false
                    alertMessage = "Failed to download model: \(error.localizedDescription)"
                    showAlert = true
                }
            }
        }
    }

    /// Configures launch at login using ServiceManagement.
    private func setLaunchAtLogin(enabled: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                alertMessage = "Failed to \(enabled ? "enable" : "disable") launch at login: \(error.localizedDescription)"
                showAlert = true
            }
        }
    }
}
