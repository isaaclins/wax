import Combine
import SwiftUI

// A view that observes `PinnedItemsStore` runs its body again on every pin and unpin. The
// window's root and the browser did, so ⌘↩ in the palette rendered the whole window and every
// visible page and row before its pin could show, 70-80 ms in a Release build (#797). They only
// act on the pins; the views that show pins observe the store themselves.

extension EnvironmentValues {
    /// The pins, for views that act on them without showing them. Reading it doesn't tie the
    /// view to the pins: use ``PinnedItemsReader`` or ``PinnedItemsChangeObserver`` for the
    /// parts that do depend on them.
    @Entry var pinnedItemsStoreReference: PinnedItemsStore? = nil
}

extension View {
    /// Hands `store` to the views below, both as the observed object of the views that show pins
    /// and as ``EnvironmentValues/pinnedItemsStoreReference`` for those that only act on them.
    func pinnedItemsStore(_ store: PinnedItemsStore) -> some View {
        environmentObject(store)
            .environmentObject(store.sidebarFollow)
            .environment(\.pinnedItemsStoreReference, store)
    }
}

/// Says that the pins changed once Core Animation has committed the frame that marks them.
@MainActor
final class PinnedItemsSidebarFollow: ObservableObject {
    /// The pins themselves, which own this.
    unowned let store: PinnedItemsStore
    private var changes: AnyCancellable?
    private var isScheduled = false

    init(_ store: PinnedItemsStore) {
        self.store = store
        changes = store.objectWillChange.sink { [weak self] in self?.pinsWillChange() }
    }

    private func pinsWillChange() {
        guard !isScheduled else { return }
        isScheduled = true
        MainRunLoop.afterThisFrame { [weak self] in
            self?.isScheduled = false
            self?.objectWillChange.send()
        }
    }
}

/// Builds the sidebar's `content` from the pins, and builds it again when they change, without the
/// view around it having to observe them. It follows right after the frame that marks the pinned
/// song, playlist or card: a new row makes the sidebar's list measure and set up every row on
/// screen again, about 15 ms of work that held the mark back (#1289).
struct PinnedItemsReader<Content: View>: View {
    @EnvironmentObject private var follow: PinnedItemsSidebarFollow
    private let content: (PinnedItemsStore) -> Content

    init(@ViewBuilder content: @escaping (PinnedItemsStore) -> Content) {
        self.content = content
    }

    var body: some View {
        content(follow.store)
    }
}

/// Runs actions when the pins or the account they belong to change, for a view that acts on
/// that but shows nothing of it. Draws nothing.
struct PinnedItemsChangeObserver: View {
    @EnvironmentObject private var store: PinnedItemsStore
    var onItemsChange: (() -> Void)? = nil
    var onBoundUserIDChange: ((String?) -> Void)? = nil

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: store.items) { _, _ in onItemsChange?() }
            .onChange(of: store.boundUserID) { _, userID in onBoundUserIDChange?(userID) }
    }
}

/// Shows `content` with one value read from the pins, and runs it again only when that value
/// changes. A song row reads whether it is pinned through this, so a pin elsewhere leaves every
/// row alone instead of rendering all the visible ones (#797). Without a store above it (a
/// preview) it shows `fallback`.
struct PinnedValueReader<Value: Equatable, Content: View>: View {
    @Environment(\.pinnedItemsStoreReference) private var store
    private let fallback: Value
    private let value: (PinnedItemsStore) -> Value
    private let content: (Value) -> Content

    init(
        fallback: Value,
        value: @escaping (PinnedItemsStore) -> Value,
        @ViewBuilder content: @escaping (Value) -> Content
    ) {
        self.fallback = fallback
        self.value = value
        self.content = content
    }

    var body: some View {
        if let store {
            PlaybackValueReader(
                value: { value(store) },
                changes: store.didChange.map { value(store) }.eraseToAnyPublisher(),
                content: content
            )
        } else {
            content(fallback)
        }
    }
}
