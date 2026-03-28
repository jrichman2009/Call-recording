import Foundation
import ScreenCaptureKit
import AVFoundation
import Combine

// MARK: - Audio Capture Engine

/// Captures system audio and microphone input using ScreenCaptureKit and AVAudioEngine,
/// mixing them into a single stereo .m4a file.
@available(macOS 13.0, *)
class AudioCaptureEngine: NSObject {
    private var stream: SCStream?
    private var audioEngine: AVAudioEngine?
    private var audioFile: AVAudioFile?

    /// The URL of the output .m4a file being written.
    private(set) var outputFileURL: URL?

    private let sampleRate: Double = 48000.0
    private let channelCount: AVAudioChannelCount = 2
    private let silenceThreshold: Float = 0.001
    var onSilenceDetected: (() -> Void)?

    /// Serial queue protecting all audioFile writes and silenceStartTime access.
    private let writeQueue = DispatchQueue(label: "com.callrecorder.audiowrite")
    private var silenceStartTime: Date?

    // MARK: - Public API

    /// Starts capturing system audio and microphone input simultaneously.
    /// Audio is mixed and written to a .m4a file in the specified output directory.
    /// - Parameter outputDirectory: The directory where the recording file will be saved.
    func startCapture(outputDirectory: URL) async throws {
        let filename = Self.generateFilename()
        let fileURL = outputDirectory.appendingPathComponent(filename)
        outputFileURL = fileURL

        try setupAudioFile(at: fileURL)
        try await setupScreenCapture()
        try setupMicrophoneCapture()
    }

    /// Stops all audio capture and finalizes the output file.
    func stopCapture() async {
        try? await stream?.stopCapture()
        stream = nil

        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine = nil

        audioFile = nil
    }

    /// Returns whether audio is currently being captured.
    var isCapturing: Bool {
        return stream != nil || audioEngine?.isRunning == true
    }

    // MARK: - File Setup

    /// Creates the output AVAudioFile in AAC/M4A format.
    private func setupAudioFile(at url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        audioFile = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
    }

    // MARK: - System Audio Capture via ScreenCaptureKit

    /// Sets up ScreenCaptureKit to capture system audio output.
    private func setupScreenCapture() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = false
        config.sampleRate = Int(sampleRate)
        config.channelCount = Int(channelCount)

        // We only need audio, so minimize video capture
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        // Use the entire display as the capture source
        guard let display = content.displays.first else {
            throw AudioCaptureError.noDisplayAvailable
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        stream = SCStream(filter: filter, configuration: config, delegate: nil)

        try stream?.addStreamOutput(self, type: .audio, sampleHandlerQueue: .global(qos: .userInitiated))
        try await stream?.startCapture()
    }

    // MARK: - Microphone Capture via AVAudioEngine

    /// Sets up AVAudioEngine to capture microphone input.
    private func setupMicrophoneCapture() throws {
        audioEngine = AVAudioEngine()
        guard let audioEngine = audioEngine else {
            throw AudioCaptureError.audioEngineSetupFailed
        }

        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        // Install a tap on the microphone input to receive audio buffers
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.writeMicrophoneBuffer(buffer, inputFormat: inputFormat)
        }

        audioEngine.prepare()
        try audioEngine.start()
    }

    // MARK: - Audio Writing

    /// Writes a microphone audio buffer to the output file, converting format if necessary.
    private func writeMicrophoneBuffer(_ buffer: AVAudioPCMBuffer, inputFormat: AVAudioFormat) {
        guard let audioFile = audioFile else { return }

        let outputFormat = audioFile.processingFormat

        // Convert format if the microphone format differs from the output format
        if inputFormat.sampleRate != outputFormat.sampleRate ||
            inputFormat.channelCount != outputFormat.channelCount {
            guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else { return }
            let frameCapacity = AVAudioFrameCount(
                Double(buffer.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate
            )
            guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: frameCapacity) else { return }

            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }

            var error: NSError?
            converter.convert(to: convertedBuffer, error: &error, withInputFrom: inputBlock)
            if error == nil {
                writeBuffer(convertedBuffer)
            }
        } else {
            writeBuffer(buffer)
        }
    }

    /// Writes a system audio buffer to the output file.
    private func writeSystemAudioBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard audioFile != nil else { return }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        let length = CMBlockBufferGetDataLength(blockBuffer)
        guard length > 0 else { return }
        let sampleCount = length / MemoryLayout<Float>.size
        let framesPerChannel = sampleCount / Int(channelCount)
        guard framesPerChannel > 0 else { return }

        guard let format = audioFile?.processingFormat,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(framesPerChannel)) else { return }

        pcmBuffer.frameLength = pcmBuffer.frameCapacity

        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &dataPointer)
        guard status == kCMBlockBufferNoErr else { return }

        if let dataPointer = dataPointer, let channelData = pcmBuffer.floatChannelData {
            let floatPointer = UnsafeRawPointer(dataPointer).assumingMemoryBound(to: Float.self)
            let frameCount = Int(pcmBuffer.frameLength)
            for channel in 0..<Int(channelCount) {
                for frame in 0..<frameCount {
                    let index = frame * Int(channelCount) + channel
                    guard index < sampleCount else { break }
                    channelData[channel][frame] = floatPointer[index]
                }
            }
        }

        detectSilence(buffer: pcmBuffer)
        writeBuffer(pcmBuffer)
    }

    /// Writes a PCM buffer to the audio file, synchronized via serial queue.
    private func writeBuffer(_ buffer: AVAudioPCMBuffer) {
        writeQueue.sync {
            guard let audioFile = audioFile else { return }
            do {
                try audioFile.write(from: buffer)
            } catch {
                print("Error writing audio buffer: \(error)")
            }
        }
    }

    // MARK: - Silence Detection

    /// Detects silence in an audio buffer and tracks cumulative silence duration.
    /// Access to silenceStartTime is synchronized via writeQueue.
    private func detectSilence(buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData else { return }

        let frameCount = Int(buffer.frameLength)
        var maxAmplitude: Float = 0

        for channel in 0..<Int(buffer.format.channelCount) {
            for frame in 0..<frameCount {
                let amplitude = abs(channelData[channel][frame])
                maxAmplitude = max(maxAmplitude, amplitude)
            }
        }

        writeQueue.sync {
            if maxAmplitude < silenceThreshold {
                if silenceStartTime == nil {
                    silenceStartTime = Date()
                } else if let start = silenceStartTime,
                          Date().timeIntervalSince(start) >= 300 {
                    DispatchQueue.main.async { [weak self] in
                        self?.onSilenceDetected?()
                    }
                }
            } else {
                silenceStartTime = nil
            }
        }
    }

    // MARK: - Helpers

    /// Generates a filename for the recording based on the current date and time.
    static func generateFilename() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        return "\(formatter.string(from: Date()))_recording.m4a"
    }
}

// MARK: - SCStreamOutput

@available(macOS 13.0, *)
extension AudioCaptureEngine: SCStreamOutput {
    /// Receives audio sample buffers from ScreenCaptureKit.
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        writeSystemAudioBuffer(sampleBuffer)
    }
}

// MARK: - Errors

/// Errors that can occur during audio capture.
enum AudioCaptureError: LocalizedError {
    case noDisplayAvailable
    case audioEngineSetupFailed
    case fileCreationFailed

    var errorDescription: String? {
        switch self {
        case .noDisplayAvailable:
            return "No display available for screen capture. Ensure Screen Recording permission is granted."
        case .audioEngineSetupFailed:
            return "Failed to initialize the audio engine for microphone capture."
        case .fileCreationFailed:
            return "Failed to create the output audio file."
        }
    }
}
