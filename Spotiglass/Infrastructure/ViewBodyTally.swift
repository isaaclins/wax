import SwiftUI

#if DEBUG
    /// Counts how often chosen view bodies run, so a test can tell what one change of the player
    /// re-renders (#422), and how often a list looks for its playing row. Debug builds only: release
    /// builds compile it and every call away.
    @MainActor
    enum ViewBodyTally {
        /// Runs per view name, or `nil` while nobody counts (the app itself never does).
        static var counts: [String: Int]?

        /// Views on screen per name, or `nil` while nobody counts. A row a list kept from an older
        /// list stays on screen under its old name (#499).
        static var onScreen: [String: Int]?

        static func record(_ name: String) {
            counts?[name, default: 0] += 1
        }

        static func appeared(_ name: String) {
            onScreen?[name, default: 0] += 1
        }

        /// A view that came on screen before anyone counted is ignored when it leaves: counting it
        /// down would leave -1 behind, and the next appearance would read 0 as still on screen
        /// (#1226).
        static func disappeared(_ name: String) {
            guard let count = onScreen?[name] else { return }
            onScreen?[name] = count > 1 ? count - 1 : nil
        }
    }
#endif

extension View {
    /// Counts this view in ``ViewBodyTally/onScreen`` from the moment SwiftUI puts it on screen
    /// until it takes it off, so a test can wait for a view to really come and go instead of for a
    /// number of run-loop turns (#1226). Nothing in release builds.
    func tallyWhileOnScreen(_ name: String) -> some View {
        #if DEBUG
            onAppear { ViewBodyTally.appeared(name) }
                .onDisappear { ViewBodyTally.disappeared(name) }
        #else
            self
        #endif
    }
}
