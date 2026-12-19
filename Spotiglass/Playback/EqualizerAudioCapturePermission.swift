import AppKit
import Foundation

/// What macOS says about Wax filtering sound it plays (#1223). The equalizer takes Wax's own sound
/// from a Core Audio process tap, which macOS guards with one question ("System Audio Recording
/// Only" in Privacy & Security). It is never the microphone.
enum EqualizerAudioCaptureAccess: Equatable {
    case allowed
    case denied
    /// macOS hasn't asked yet.
    case notAsked
}

/// The question and its answer, behind a protocol so the equalizer's flow is testable without
/// macOS asking anything.
protocol EqualizerAudioCapturePermitting: Sendable {
    func access() -> EqualizerAudioCaptureAccess
    /// Shows macOS's question (only when it hasn't been answered) and reports the answer.
    func request(_ answered: @escaping @Sendable (Bool) -> Void)
    func openSystemSettings()
}

/// macOS's own answer, read through TCC. Apple has no public call for this permission yet; this is
/// the one Apple's tap sample code and AudioCap use, looked up at run time. Every macOS Wax runs on
/// has it; if one ever doesn't, Wax can't tell whether it may filter, so it reads as not allowed
/// and the pane points at System Settings instead of starting a tap that might play silence.
struct SystemAudioCapturePermission: EqualizerAudioCapturePermitting {
    static let service = "kTCCServiceAudioCapture" as CFString
    /// System Settings › Privacy & Security › Screen & System Audio Recording.
    static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

    typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let framework = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    /// Finds a TCC function by name; tests pass their own.
    private let lookUp: @Sendable (String) -> UnsafeMutableRawPointer?
    private let open: @Sendable (URL) -> Void

    init(
        lookUp: @escaping @Sendable (String) -> UnsafeMutableRawPointer? = {
            dlsym(SystemAudioCapturePermission.framework, $0)
        },
        open: @escaping @Sendable (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.lookUp = lookUp
        self.open = open
    }

    func access() -> EqualizerAudioCaptureAccess {
        guard let symbol = lookUp("TCCAccessPreflight") else { return .denied }
        let preflight = unsafeBitCast(symbol, to: Preflight.self)
        return Self.access(preflightResult: preflight(Self.service, nil))
    }

    /// TCC's preflight answers 0 for allowed, 1 for denied and anything else while unanswered.
    static func access(preflightResult: Int) -> EqualizerAudioCaptureAccess {
        switch preflightResult {
        case 0: .allowed
        case 1: .denied
        default: .notAsked
        }
    }

    func request(_ answered: @escaping @Sendable (Bool) -> Void) {
        guard let symbol = lookUp("TCCAccessRequest") else { return answered(false) }
        let request = unsafeBitCast(symbol, to: Request.self)
        request(Self.service, nil) { granted in answered(granted) }
    }

    func openSystemSettings() {
        open(Self.settingsURL)
    }
}
