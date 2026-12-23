import Foundation

extension PlaylistBrowserViewModel {
    /// Spotify answers a 403 with the bare HTTP reason phrase "Forbidden": untranslated, and
    /// meaningless to a listener. It is folded into the details disclosure so the localized
    /// sentence is what reaches the screen. Other cases still prefer the server text, where it
    /// is genuinely descriptive ("Invalid limit") rather than a bare reason phrase.
    static func serverDiagnostics(_ serverMessage: String?, _ details: String?) -> String? {
        let parts = [serverMessage, details]
            .compactMap { $0 }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// Logs a browsing failure once and returns what the page, banner or toast shows (#608).
    static func reportedError(
        _ error: Error,
        while operation: String,
        context: [LogField] = []
    ) -> DisplayError {
        ErrorReporting.report(
            error, while: operation, in: .browsing, context: context, showing: displayError(for: error))
    }

    static func displayError(for error: Error) -> ErrorMessage {
        if let apiError = error as? SpotifyAPIError {
            switch apiError {
            case .unauthorized:
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.signInAgain.title"),
                    message: SpotiglassL10n.string("error.browsing.signInAgain.message"),
                    canRetry: false
                )
            case .insufficientScope:
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.reconnect.title"),
                    message: SpotiglassL10n.string("error.browsing.reconnect.message"),
                    canRetry: false,
                    diagnosticDetails: apiError.diagnosticDetails
                )
            case .forbidden(let message, let details):
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.accessDenied.title"),
                    message: SpotiglassL10n.string("error.browsing.accessDenied.message"),
                    canRetry: false,
                    diagnosticDetails: serverDiagnostics(message, details),
                    isItemGone: true
                )
            case .rateLimited(let retryAfter):
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.rateLimited.title"),
                    message: String(
                        format: SpotiglassL10n.string("error.browsing.rateLimited.message"),
                        SpotifyRateLimitDisplay.retryAfterClause(seconds: retryAfter)),
                    canRetry: true,
                    diagnosticDetails: SpotifyRateLimitDisplay.rawRetryDiagnostic(seconds: retryAfter)
                )
            case .notFound(let message):
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.notFound.title"),
                    message: message ?? SpotiglassL10n.string("error.browsing.notFound.message"),
                    canRetry: true,
                    isItemGone: true
                )
            case .network(let message):
                return ErrorMessage(
                    title: SpotiglassL10n.string(
                        SpotifyAPIError.isUnusableAnswerMessage(SpotiglassL10n.inAppLanguage(message))
                            ? "error.browsing.generic.title"
                            : "error.browsing.network.title"
                    ),
                    // Resolved when the request failed; shown in the language the app has now (#548).
                    message: SpotiglassL10n.inAppLanguage(message),
                    canRetry: true
                )
            case .decoding:
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.decoding.title"),
                    message: apiError.userMessage,
                    canRetry: true
                )
            case .badRequest(let message, _):
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.badRequest.title"),
                    message: message ?? SpotiglassL10n.string("error.browsing.badRequest.message"),
                    canRetry: false,
                    diagnosticDetails: apiError.diagnosticDetails
                )
            case .server(_, let message, _):
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.server.title"),
                    message: message ?? SpotiglassL10n.string("error.browsing.server.message"),
                    canRetry: true,
                    diagnosticDetails: apiError.diagnosticDetails
                )
            case .invalidRequest(let message):
                return ErrorMessage(
                    title: SpotiglassL10n.string("error.browsing.invalidRequest.title"),
                    message: message,
                    canRetry: false
                )
            }
        }

        if let unsupported = error as? MusicBrowsingError {
            return ErrorMessage(
                title: SpotiglassL10n.string("error.browsing.generic.title"),
                message: unsupported.localizedDescription,
                canRetry: false,
                diagnosticDetails: unsupported.unsupportedOperation
            )
        }

        if let appleMusicError = ErrorMessage.appleMusic(for: error) {
            return appleMusicError
        }

        // The service it failed on, not the one selected when the error is shown.
        let service = MusicServiceSelection.current
        return ErrorMessage(
            title: SpotiglassL10n.string("error.browsing.generic.title"),
            message: MusicServiceErrorText.userMessage(for: error, service: service),
            canRetry: true
        )
    }
}
