import Foundation

extension QueueViewModel {
    /// Toggles Spotify shuffle for this device, then reloads the queue so **Up next** reorders with existing list animations.
    func toggleShuffle(file: String = #fileID, line: Int = #line) async {
        guard playbackSession.isTransportMutationReady else { return }
        let previousUpcoming = upcomingItems
        let previousSnapshot = preShuffleUpcomingSnapshot
        let previousShuffle = playbackSession.shuffleEnabled
        let targetShuffle = !previousShuffle

        if targetShuffle {
            preShuffleUpcomingSnapshot = previousUpcoming
            optimisticUpcomingItems = Self.shuffledDeterministically(previousUpcoming)
            optimisticReconcileTargetIDs = optimisticUpcomingItems?.map(\.id)
            optimisticReconcileDeadline = self.clock.now.advanced(by: optimisticReconcileTimeout)
        } else if let snapshot = preShuffleUpcomingSnapshot {
            optimisticUpcomingItems = snapshot
            preShuffleUpcomingSnapshot = nil
            optimisticReconcileTargetIDs = snapshot.map(\.id)
            optimisticReconcileDeadline = self.clock.now.advanced(by: optimisticReconcileTimeout)
        }
        // Up next's new order follows right after the frame that shows shuffle on or off: every
        // view with the queue in it runs again for it, the closed lyrics page too (#730).
        MainRunLoop.afterThisFrame { [weak self] in self?.publishMergedState() }

        await playbackSession.toggleShuffle(file: file, line: line)
        if playbackSession.shuffleEnabled != targetShuffle {
            optimisticUpcomingItems = previousUpcoming
            preShuffleUpcomingSnapshot = previousSnapshot
            optimisticReconcileTargetIDs = nil
            optimisticReconcileDeadline = nil
            publishMergedState()
        }
        // The refresh publishes the new order first thing. Apple Music's shuffle call returns at
        // once, and so does a press while the last one is still being sent: still in that frame.
        await MainRunLoop.thisFrameCommitted()
        await refreshQueue()
    }
}
