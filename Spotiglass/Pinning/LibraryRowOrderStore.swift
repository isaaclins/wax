import Foundation

/// Persists the visible Library-section row order (the Home token plus
/// pinned-item tokens) per Spotify user so a user-arranged order, including
/// Home's slot between pins, survives relaunch.
///
/// The pinned items themselves are persisted by ``PinnedItemsStore``; this
/// store only remembers where the rows sit. Stale tokens (pins removed while
/// the order was on disk) are filtered out by
/// ``LibrarySidebarOrder/normalizedOrder(existing:pinnedItemIDs:)`` on load,
/// so a saved order can never resurrect or invent pins.
@MainActor
enum LibraryRowOrderStore {
    private static let keyPrefix = "library.rowOrder."

    /// The app's orders live in the real defaults, and in memory only (`nil`) under the unit-test
    /// host. It shares the app's defaults domain, and so does every other test run on the same Mac:
    /// one run's order replaced the one another run was checking (#1473).
    nonisolated static var appDefaults: UserDefaults? { AppMetadata.isRunningUnitTests ? nil : .standard }
    private static var ordersInMemory: [String: [String]] = [:]

    static func key(forUserID userID: String) -> String {
        keyPrefix + userID
    }

    static func load(userID: String, defaults: UserDefaults? = appDefaults) -> [String]? {
        guard let defaults else { return ordersInMemory[userID] }
        return defaults.stringArray(forKey: key(forUserID: userID))
    }

    static func save(_ order: [String], userID: String, defaults: UserDefaults? = appDefaults) {
        guard let defaults else {
            ordersInMemory[userID] = order
            return
        }
        defaults.set(order, forKey: key(forUserID: userID))
    }
}
