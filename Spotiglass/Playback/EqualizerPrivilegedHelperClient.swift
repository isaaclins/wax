import Foundation
import ServiceManagement

/// What removing the old equalizer driver needs from its root helper (#1223).
protocol LegacyEqualizerHelper {
    /// The helper is registered with launchd (approved or not).
    var isRegistered: Bool { get }
    /// The user approved it in Login Items, so it runs without asking anything.
    var isApproved: Bool { get }
    /// Deletes the installed driver and makes Core Audio drop its device (#606).
    func removeDriver() throws
    func unregister() throws
}

@objc protocol EqualizerPrivilegedHelperProtocol {
    func removeDriver(
        at destinationPath: String,
        withReply reply: @escaping (NSDictionary) -> Void
    )
}

/// Talks to the root LaunchDaemon that releases before #1223 registered to install the equalizer
/// driver. The app keeps it only to remove that driver once, then unregisters it. It never
/// registers it: that would ask the user for Login Items again.
final class EqualizerPrivilegedHelperClient: @unchecked Sendable, LegacyEqualizerHelper {
    private let bundle: Bundle
    private let injectedService: SMAppService?

    /// A fresh `SMAppService` per use: an instance kept since launch went on
    /// reporting `.requiresApproval` after the user had allowed Spotiglass in
    /// Login Items, so the warning never went away (#587).
    private var service: SMAppService {
        injectedService
            ?? SMAppService.daemon(plistName: EqualizerPrivilegedHelperIdentity.plistName)
    }

    init(
        bundle: Bundle = .main,
        service: SMAppService? = nil
    ) {
        self.bundle = bundle
        self.injectedService = service
    }

    var isRegistered: Bool {
        switch service.status {
        case .enabled, .requiresApproval: true
        default: false
        }
    }

    var isApproved: Bool { service.status == .enabled }

    func removeDriver() throws {
        let destination = EqualizerPrivilegedHelperIdentity.systemHALDirectory
            .appendingPathComponent(EqualizerPrivilegedHelperIdentity.driverBundleName, isDirectory: true)
        try performWithHelper { proxy, reply in
            proxy.removeDriver(at: destination.path, withReply: reply)
        }
    }

    func unregister() throws {
        do {
            try service.unregister()
        } catch {
            throw EqualizerDriverInstallError.unregistrationFailed(status: (error as NSError).code)
        }
    }

    /// Sends one request to the approved helper and, when a helper from another build could not
    /// answer it, registers this build's helper and sends it once more.
    private func performWithHelper(
        _ send: (EqualizerPrivilegedHelperProtocol, @escaping (NSDictionary) -> Void) -> Void
    ) throws {
        guard isApproved else { throw EqualizerDriverInstallError.approvalRequired }
        do {
            try sendRequest(send)
        } catch let error as EqualizerDriverInstallError {
            // The helper answered badly or not at all. Re-registering is only
            // worth it when the running helper is a different build from the
            // one this app ships, and only while the registration is approved:
            // unregistering an unapproved service throws its approval away and
            // the next register needs the user again.
            guard
                Self.shouldReRegister(
                    after: error,
                    helperIsThisBuild: helperVersionMarkerMatches(),
                    isEnabled: isApproved
                )
            else { throw error }
            try unregister()
            do {
                try service.register()
            } catch {
                throw EqualizerDriverInstallError.registrationFailed(status: (error as NSError).code)
            }
            try awaitEnabledService()
            try sendRequest(send)
        }
    }

    /// `register()` returns before launchd has the daemon up.
    private func awaitEnabledService(timeout: TimeInterval = 5) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while service.status != .enabled, Date() < deadline {
            if service.status == .requiresApproval { throw EqualizerDriverInstallError.approvalRequired }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard service.status == .enabled else {
            throw EqualizerDriverInstallError.registrationFailed(status: service.status.rawValue)
        }
    }

    /// Whether a failed request is worth a fresh helper: only when the running helper is
    /// another build than the one this app ships, and only while the registration is approved.
    nonisolated static func shouldReRegister(
        after error: EqualizerDriverInstallError,
        helperIsThisBuild: Bool,
        isEnabled: Bool
    ) -> Bool {
        guard !helperIsThisBuild, isEnabled else { return false }
        switch error {
        // A helper from an older build may not be able to answer at all, or may answer with
        // a rejection: it keeps the app path it was started from until the Mac restarts, so
        // after the update from Spotiglass it refuses the driver inside Wax.app.
        case .helperUnavailable, .invalidReply, .helperRejected:
            return true
        // Retrying cannot clear a missing approval, and re-registering would
        // throw away an approval the user has already granted.
        case .approvalRequired,
            .registrationFailed,
            .unregistrationFailed,
            .helperOperationFailed:
            return false
        }
    }

    private struct ReplyTransportError: Error {
        let message: String
    }

    private final class ReplyBox: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<NSDictionary, ReplyTransportError>?

        func store(_ result: Result<NSDictionary, ReplyTransportError>) {
            lock.lock()
            if self.result == nil {
                self.result = result
            }
            lock.unlock()
        }

        func load() -> Result<NSDictionary, ReplyTransportError>? {
            lock.lock()
            let result = self.result
            lock.unlock()
            return result
        }
    }

    private func sendRequest(
        _ send: (EqualizerPrivilegedHelperProtocol, @escaping (NSDictionary) -> Void) -> Void
    ) throws {
        let connection = NSXPCConnection(
            machServiceName: EqualizerPrivilegedHelperIdentity.machServiceName,
            options: .privileged
        )
        connection.remoteObjectInterface = NSXPCInterface(
            with: EqualizerPrivilegedHelperProtocol.self
        )
        connection.setCodeSigningRequirement(
            EqualizerPrivilegedHelperIdentity.helperRequirement
        )

        let completion = DispatchSemaphore(value: 0)
        let replyBox = ReplyBox()
        connection.interruptionHandler = {
            replyBox.store(.failure(ReplyTransportError(message: "connection interrupted")))
            completion.signal()
        }
        connection.invalidationHandler = {
            replyBox.store(.failure(ReplyTransportError(message: "connection invalidated")))
            completion.signal()
        }
        connection.resume()

        guard
            let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                replyBox.store(.failure(ReplyTransportError(message: error.localizedDescription)))
                completion.signal()
            }) as? EqualizerPrivilegedHelperProtocol
        else {
            connection.invalidate()
            throw EqualizerDriverInstallError.helperUnavailable(
                message: "the helper proxy could not be created"
            )
        }

        send(proxy) { reply in
            replyBox.store(.success(reply))
            completion.signal()
        }

        let waitResult = completion.wait(timeout: .now() + 30)
        connection.invalidate()
        guard waitResult == .success else {
            throw EqualizerDriverInstallError.helperUnavailable(
                message: "the helper did not reply within 30 seconds"
            )
        }
        guard let result = replyBox.load() else {
            throw EqualizerDriverInstallError.invalidReply
        }
        switch result {
        case .failure(let error):
            throw EqualizerDriverInstallError.helperUnavailable(message: error.message)
        case .success(let reply):
            guard let status = reply["status"] as? NSNumber else {
                throw EqualizerDriverInstallError.invalidReply
            }
            guard status.intValue == 0 else {
                let message = reply["message"] as? String ?? "unknown helper failure"
                if status.intValue == 64 {
                    throw EqualizerDriverInstallError.helperRejected(
                        status: status.intValue,
                        message: message
                    )
                }
                throw EqualizerDriverInstallError.helperOperationFailed(
                    status: status.intValue,
                    message: message
                )
            }
        }
    }

    private func helperVersionMarkerMatches() -> Bool {
        guard let expectedVersion = helperVersion,
            let marker = try? String(
                contentsOf: EqualizerPrivilegedHelperIdentity.helperVersionURL,
                encoding: .utf8
            )
        else { return false }
        return marker.trimmingCharacters(in: .whitespacesAndNewlines) == expectedVersion
    }

    private var helperVersion: String? {
        bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }
}

enum EqualizerDriverInstallError: Error, Equatable {
    /// macOS is holding the helper until the user allows Wax to run in
    /// the background. No amount of retrying changes it.
    case approvalRequired
    case registrationFailed(status: Int)
    case unregistrationFailed(status: Int)
    case helperUnavailable(message: String)
    case helperRejected(status: Int, message: String)
    case helperOperationFailed(status: Int, message: String)
    case invalidReply
}
