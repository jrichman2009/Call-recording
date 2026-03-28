import SwiftUI
import Combine

// MARK: - App Entry Point

/// CallRecorder — a macOS menu bar app that records call audio locally,
/// transcribes it offline via whisper.cpp, and optionally summarizes via Claude API.
@main
struct CallRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            SettingsView()
                .environmentObject(appDelegate.menuBarController.sessionManager)
        }
    }
}

// MARK: - App Delegate

/// Manages app lifecycle and initializes the menu bar controller.
class AppDelegate: NSObject, NSApplicationDelegate {
    var menuBarController: MenuBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBarController = MenuBarController()
        requestPermissions()
        ensureDirectories()
    }

    /// Requests Screen Recording and Microphone permissions on first launch.
    private func requestPermissions() {
        PermissionManager.requestScreenRecordingPermission()
        PermissionManager.requestMicrophonePermission { granted in
            if !granted {
                DispatchQueue.main.async {
                    PermissionManager.showPermissionDeniedAlert(for: "Microphone")
                }
            }
        }
    }

    /// Creates default directories for recordings and models if they don't exist.
    private func ensureDirectories() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let dirs = [
            home.appendingPathComponent("CallRecorder/Recordings"),
            home.appendingPathComponent("CallRecorder/Models")
        ]
        for dir in dirs {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

// MARK: - Permission Manager

/// Handles macOS permission requests and user-facing alerts.
enum PermissionManager {
    /// Triggers the Screen Recording permission prompt via ScreenCaptureKit.
    static func requestScreenRecordingPermission() {
        if #available(macOS 13.0, *) {
            Task {
                do {
                    // Requesting shareable content triggers the system permission dialog
                    _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                } catch {
                    DispatchQueue.main.async {
                        showPermissionDeniedAlert(for: "Screen Recording")
                    }
                }
            }
        }
    }

    /// Requests microphone access and invokes the completion handler with the result.
    static func requestMicrophonePermission(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                completion(granted)
            }
        default:
            completion(false)
        }
    }

    /// Known permission types mapped to their System Settings URL fragment.
    private static let permissionURLFragments: [String: String] = [
        "Microphone": "Privacy_Microphone",
        "Screen Recording": "Privacy_ScreenCapture"
    ]

    /// Shows an alert directing the user to System Settings to enable a denied permission.
    static func showPermissionDeniedAlert(for permission: String) {
        let alert = NSAlert()
        alert.messageText = "\(permission) Permission Required"
        alert.informativeText = """
            CallRecorder needs \(permission) permission to function.
            Please enable it in System Settings > Privacy & Security > \(permission).
            """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            if let fragment = permissionURLFragments[permission],
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(fragment)") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

import ScreenCaptureKit
import AVFoundation
