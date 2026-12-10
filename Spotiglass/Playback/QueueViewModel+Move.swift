import Foundation

/// Dragging songs to another place in Up next (#1059). Only services whose player can edit its
/// queue offer it (``MusicPlaybackProvider/queueEditing``): Spotify's Web API can't reorder the
/// queue (docs/limitations.md).
extension QueueViewModel {
    /// The rows take their new places right away, inside the drop, so the list never shows them
    /// back at the old place first; the returned work has the player move the songs, keeping the
    /// new order on screen meanwhile, and reads the queue again once it has. `nil` when nothing
    /// moves (a drop on the rows' own place, or a service that can't reorder its queue).
    func startMove(fromOffsets offsets: IndexSet, toOffset destination: Int) -> (() async -> QueueMoveReceipt?)? {
        guard let editing = provider.queueEditing,
            let plan = QueueMovePlan.drop(offsets, to: destination, count: upcomingItems.count)
        else { return nil }
        let seen = QueueSnapshot(current: nowPlayingItem?.uri, upcoming: upcomingItems.map(\.uri))
        let moving = plan.sources.map { QueueRemoval(position: $0, uri: upcomingItems[$0].uri) }
        beginMove(from: plan.sources, to: plan.targets)
        return {
            await self.finishMove(while: "moving songs in the queue") {
                try await editing.moveInQueue(moving, to: plan.targets, seen: seen)
            }
        }
    }

    /// Puts the songs of a move back where they were.
    func undoMove(_ receipt: QueueMoveReceipt, file: String = #fileID, line: Int = #line) async {
        guard let editing = provider.queueEditing else { return }
        PlaybackTrace.shared.request(
            "put \(receipt.moved.count) moved songs back", file: file, line: line, planned: receipt.moved.count)
        // Shown at once only while the list still holds the songs where the move put them.
        let shown = upcomingItems.map(\.uri)
        let inPlace = receipt.moved.allSatisfy {
            shown.indices.contains($0.position) && QueueRemovalPlan.same(shown[$0.position], $0.uri)
        }
        beginMove(from: inPlace ? receipt.moved.map(\.position) : [], to: inPlace ? receipt.origins : [])
        await finishMove(while: "putting moved songs back in the queue") {
            try await editing.moveInQueue(receipt.moved, to: receipt.origins, seen: receipt.after)
        }
    }

    /// `items` with the ones at `sources` (ascending) taken out and put in at `targets`
    /// (ascending, places after the move), in their order.
    static func moving<Item>(_ items: [Item], from sources: [Int], to targets: [Int]) -> [Item] {
        guard !sources.isEmpty, sources.count == targets.count, sources.allSatisfy(items.indices.contains)
        else { return items }
        let picked = Set(sources)
        var rest = items.enumerated().filter { !picked.contains($0.offset) }.map(\.element)
        for (target, source) in zip(targets, sources) {
            rest.insert(items[source], at: min(target, rest.count))
        }
        return rest
    }

    /// Shows the new order and holds reads back until ``finishMove(while:_:)``: the player has
    /// the songs out while it puts them back one by one, and a read meanwhile would show them
    /// missing.
    private func beginMove(from sources: [Int], to targets: [Int]) {
        if let fetched = lastFetchedQueue, !sources.isEmpty {
            lastFetchedQueue = MusicPlaybackQueue(
                queue: Self.moving(fetched.queue, from: sources, to: targets), origin: fetched.origin)
            publishMergedState()
        }
        queueMovesInFlight += 1
        queueEditSerial &+= 1
    }

    @discardableResult
    private func finishMove(
        while action: String,
        _ move: () async throws -> QueueMoveReceipt?
    ) async -> QueueMoveReceipt? {
        var receipt: QueueMoveReceipt?
        do {
            receipt = try await move()
            lastError = nil
        } catch is CancellationError {
            // The session ended, or a start replaced the queue: there is nothing to move in.
        } catch {
            lastError = Self.displayError(for: error, service: provider.service)
                .map { report(error, while: action, showing: $0) }
        }
        queueMovesInFlight -= 1
        queueEditSerial &+= 1
        await queueEdited()
        return receipt
    }
}
