import Foundation

// MARK: - Transcription Engine

/// Handles offline audio transcription using whisper.cpp with CoreML/Metal backend.
/// The whisper model (ggml-base.en.bin) is expected in ~/CallRecorder/Models/.
class TranscriptionEngine {

    /// The default directory where whisper models are stored.
    private var modelsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("CallRecorder/Models")
    }

    /// The expected path for the whisper base.en model file.
    private var modelPath: URL {
        modelsDirectory.appendingPathComponent("ggml-base.en.bin")
    }

    /// The URL to download the whisper base.en model from Hugging Face.
    static let modelDownloadURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin")!

    /// The approximate size of the model file for display purposes.
    static let modelSizeDescription = "~150 MB"

    // MARK: - Public API

    /// Checks whether the whisper model file is available locally.
    /// - Returns: `true` if the model exists at the expected path.
    func isModelAvailable() -> Bool {
        FileManager.default.fileExists(atPath: modelPath.path)
    }

    /// Downloads the whisper base.en model to the models directory.
    /// Reports progress via the provided closure.
    /// - Parameter onProgress: Called with download progress (0.0 to 1.0).
    func downloadModel(onProgress: @escaping (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let delegate = DownloadDelegate(onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)

        let (tempURL, response) = try await session.download(from: Self.modelDownloadURL)

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            throw TranscriptionError.modelDownloadFailed
        }

        let destinationURL = modelPath
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destinationURL)
    }

    /// Transcribes an audio file using whisper.cpp and saves the result as a .txt file.
    /// - Parameter audioFileURL: The path to the .m4a audio file to transcribe.
    /// - Returns: The URL of the generated transcript .txt file.
    func transcribe(audioFileURL: URL) async throws -> URL {
        guard isModelAvailable() else {
            throw TranscriptionError.modelNotFound
        }

        // Convert .m4a to .wav for whisper.cpp compatibility
        let wavURL = try await convertToWav(audioFileURL: audioFileURL)

        // Run whisper.cpp transcription
        let transcriptText = try await runWhisperTranscription(wavFileURL: wavURL)

        // Save transcript
        let transcriptURL = audioFileURL
            .deletingPathExtension()
            .appendingPathExtension("txt")

        try transcriptText.write(to: transcriptURL, atomically: true, encoding: .utf8)

        // Clean up temporary wav file
        try? FileManager.default.removeItem(at: wavURL)

        return transcriptURL
    }

    // MARK: - Audio Conversion

    /// Converts an .m4a file to .wav format required by whisper.cpp.
    /// Uses 16kHz mono PCM format as expected by the whisper model.
    private func convertToWav(audioFileURL: URL) async throws -> URL {
        let wavURL = audioFileURL.deletingPathExtension().appendingPathExtension("wav")

        return try await withCheckedThrowingContinuation { continuation in
            let asset = AVURLAsset(url: audioFileURL)
            guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                continuation.resume(throwing: TranscriptionError.audioConversionFailed)
                return
            }

            // Use afconvert via Process for wav conversion (more reliable for PCM)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
            process.arguments = [
                audioFileURL.path,
                wavURL.path,
                "-d", "LEF32",      // 32-bit float little-endian
                "-f", "WAVE",        // WAV format
                "-r", "16000",       // 16kHz sample rate
                "-c", "1"            // Mono
            ]

            let errorPipe = Pipe()
            process.standardError = errorPipe

            process.terminationHandler = { process in
                if process.terminationStatus == 0 {
                    continuation.resume(returning: wavURL)
                } else {
                    let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                    let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
                    continuation.resume(throwing: TranscriptionError.audioConversionFailed)
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: TranscriptionError.audioConversionFailed)
            }
        }
    }

    // MARK: - Whisper Transcription

    /// Runs whisper.cpp on the given WAV file and returns the transcription text.
    /// This invokes the whisper CLI binary, which the user is expected to have installed.
    private func runWhisperTranscription(wavFileURL: URL) async throws -> String {
        // Look for whisper binary in common locations
        let whisperBinaryPath = findWhisperBinary()

        guard let binaryPath = whisperBinaryPath else {
            throw TranscriptionError.whisperBinaryNotFound
        }

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binaryPath)
            process.arguments = [
                "-m", modelPath.path,
                "-f", wavFileURL.path,
                "--output-txt",
                "--no-timestamps",
                "--language", "en",
                "--threads", "\(ProcessInfo.processInfo.activeProcessorCount)",
                "--print-progress", "false"
            ]

            let outputPipe = Pipe()
            let errorPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = errorPipe

            process.terminationHandler = { process in
                if process.terminationStatus == 0 {
                    let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
                    let text = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    continuation.resume(returning: text)
                } else {
                    let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                    let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
                    continuation.resume(throwing: TranscriptionError.transcriptionFailed(errorMessage))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: TranscriptionError.transcriptionFailed(error.localizedDescription))
            }
        }
    }

    /// Searches common locations for the whisper.cpp binary.
    private func findWhisperBinary() -> String? {
        let possiblePaths = [
            "/usr/local/bin/whisper",
            "/opt/homebrew/bin/whisper",
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/whisper").path,
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("whisper.cpp/main").path
        ]

        for path in possiblePaths {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }

        // Try which command as fallback
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["whisper"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let path = path, !path.isEmpty {
            return path
        }

        return nil
    }
}

// MARK: - Download Delegate

/// Tracks download progress for the model file download.
private class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let onProgress: (Double) -> Void

    init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        DispatchQueue.main.async {
            self.onProgress(progress)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // Handled in the async download method
    }
}

// MARK: - Errors

/// Errors that can occur during transcription.
enum TranscriptionError: LocalizedError {
    case modelNotFound
    case modelDownloadFailed
    case whisperBinaryNotFound
    case audioConversionFailed
    case transcriptionFailed(String)

    var errorDescription: String? {
        switch self {
        case .modelNotFound:
            return "Whisper model not found at ~/CallRecorder/Models/ggml-base.en.bin. Please download it from Settings."
        case .modelDownloadFailed:
            return "Failed to download the whisper model. Check your internet connection and try again."
        case .whisperBinaryNotFound:
            return "whisper.cpp binary not found. Please install whisper.cpp and ensure it is in your PATH."
        case .audioConversionFailed:
            return "Failed to convert audio file to WAV format for transcription."
        case .transcriptionFailed(let message):
            return "Transcription failed: \(message)"
        }
    }
}

import AVFoundation
