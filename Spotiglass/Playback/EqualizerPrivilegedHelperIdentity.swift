import Darwin
import Foundation

/// Shared identity and requirement builder for the app, helper, and driver.
/// Keeping the signer policy here prevents one side of the trust boundary from
/// silently accepting a broader certificate set than the other.
enum EqualizerPrivilegedHelperIdentity {
    static let machServiceName = "com.isaaclins.spotiglass.eqprivilegedhelper"
    static let plistName = "com.isaaclins.spotiglass.eqprivilegedhelper.plist"
    static let helperBundleIdentifier = "com.isaaclins.spotiglass.eqprivilegedhelper"
    static let driverBundleName = "SpotiglassEQDriver.driver"
    // Consumed by the helper target, which Periphery analyzes separately.
    // periphery:ignore
    static let driverRelativePath = "Contents/Library/Audio/Plug-Ins/HAL"
    // periphery:ignore
    static let resourceDriverRelativePath = "Contents/Resources"
    static let systemHALDirectory = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL", isDirectory: true)
    static let signingTeamIdentifier = "BHAF4L4726"
    static let localCertificateCommonName = "Spotiglass Local Dev"

    // Apple-signed builds are pinned to the distribution team's leaf OU and
    // Apple chain. The local self-signed identity is an explicit development
    // alternative because it has no Apple team identifier.
    private static let trustedSignerRequirement =
        "(anchor apple generic and certificate leaf[subject.OU] = \"\(signingTeamIdentifier)\") or certificate leaf[subject.CN] = \"\(localCertificateCommonName)\""

    static let helperRequirement = requirement(for: helperBundleIdentifier)

    // These are consumed by the helper target, which Periphery analyzes separately.
    // periphery:ignore
    static let clientRequirement = requirement(for: "com.isaaclins.spotiglass")
    // periphery:ignore
    static let driverRequirement = requirement(for: "com.isaaclins.spotiglass.eqdriver")

    static func requirement(for identifier: String) -> String {
        "(\(trustedSignerRequirement)) and identifier \"\(identifier)\""
    }

    static var helperVersionURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Spotiglass", isDirectory: true)
            .appendingPathComponent("eq-privileged-helper.version", isDirectory: false)
    }
}

/// Where a running helper is on disk, and which app it ships in.
// Used by the helper target, which Periphery analyzes separately, and by tests.
// periphery:ignore
enum EqualizerPrivilegedHelperLocation {
    /// The executable file a process runs from, as the kernel knows it.
    ///
    /// `argv[0]` is not that. launchd starts a `BundleProgram` job with the path
    /// as the plist spells it, relative to the app
    /// ("Contents/Library/PrivilegedHelperTools/..."), and with "/" as the working
    /// directory. A helper that read its own place from there looked for its app
    /// at the top of the disk, found none and refused every connection: first the
    /// equalizer could not be switched on, and since #1223 the old driver could
    /// never be removed after the update.
    static func executableURL(ofProcess pid: pid_t) -> URL? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)), as: UTF8.self))
    }

    /// The app a helper executable ships in:
    /// `<app>/Contents/Library/PrivilegedHelperTools/<helper>`.
    static func appBundleURL(containingHelperAt executableURL: URL) -> URL? {
        var bundleURL = executableURL.standardizedFileURL
        for _ in 0..<4 {
            bundleURL.deleteLastPathComponent()
        }
        guard bundleURL.pathExtension == "app" else { return nil }
        return bundleURL
    }
}
