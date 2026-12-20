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
    private let injectedService: SMAppService?

    /// A fresh `SMAppService` per use: an instance kept since launch went on
    /// reporting `.requiresApproval` after the user had allowed Spotiglass in
    /// Login Items, so the warning never went away (#587).
    private var service: SMAppService {
        injectedService
            ?? SMAppService.daemon(plistName: EqualizerPrivilegedHelperIdentity.plistName)
    }

    init(service: SMAppService? = nil) {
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

    /// Sends one request to the approved helper. A helper that can't answer is left as it is:
    /// registering it again could bring back the Login Items question, so the next launch tries
    /// again instead (after a restart the helper runs from the updated app).
    private func performWithHelper(
        _ send: (EqualizerPrivilegedHelperProtocol, @escaping (NSDictionary) -> Void) -> Void
    ) throws {
        guard isApproved else { throw EqualizerDriverInstallError.approvalRequired }
        try sendRequest(send)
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
}

enum EqualizerDriverInstallError: Error, Equatable {
    /// macOS is holding the helper until the user allows Wax to run in
    /// the background. No amount of retrying changes it.
    case approvalRequired
    case unregistrationFailed(status: Int)
    case helperUnavailable(message: String)
    case helperRejected(status: Int, message: String)
    case helperOperationFailed(status: Int, message: String)
    case invalidReply
}
