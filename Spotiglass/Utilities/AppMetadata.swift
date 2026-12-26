import Foundation

enum AppMetadata {
    static let displayName = "Wax"
    // Kept across the rename so offline libraries, pins and artwork stay available.
    static let storageDirectoryName = "Spotiglass"
    static let bundleIdentifier = "com.isaaclins.spotiglass"

    /// `SpotiglassTests` is injected into `Wax.app` (`TEST_HOST`); Xcode sets this env var so
    /// the hosted app can avoid touching the user Keychain during `restoreSessionIfAvailable()`.
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Where a store that isn't told otherwise keeps its values: the real preferences, and nowhere
    /// (`nil`, in memory only) under the unit-test host. The host has the app's bundle id, so
    /// `.standard` there is the preferences of the Wax you actually use (#1476).
    static var appDefaults: UserDefaults? { isRunningUnitTests ? nil : .standard }

    /// For outbound HTTP (e.g. LRCLIB); identifies the app per third-party API guidance.
    static var spotiglassHTTPUserAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return "\(displayName)/\(version) (\(bundleIdentifier))"
    }
}
