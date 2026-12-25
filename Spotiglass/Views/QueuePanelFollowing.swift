import Combine
import SwiftUI

/// A model as the queue panel follows it (#673). The panel stays built while it is closed, so
/// opening it only slides it in; followed as usual, the closed panel would lay out its list again in
/// the very frame of every skip. Closed, it catches up once the model has been quiet for a moment
/// instead, and opening brings it up to date in the same frame, so it never shows an old queue.
@MainActor
final class QueuePanelFollowing<Model: ObservableObject>: ObservableObject {
    let model: Model
    let objectWillChange = ObservableObjectPublisher()
    /// Whether a change came while the panel was closed that it hasn't drawn yet.
    private(set) var isBehind = false
    /// `nil` for a panel that is always open.
    private let panel: StoredFlag?
    private let clock: any PlaybackClock
    private var catchUp: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []

    static var quiet: Duration { .seconds(1) }

    /// Whether the panel is open.
    var isOpen: Bool { panel?.isOn ?? true }
    /// Each opening and closing.
    var openChanges: AnyPublisher<Bool, Never> {
        panel?.didChange.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
    }

    init(_ model: Model, panel: StoredFlag?, clock: any PlaybackClock = ContinuousClock()) {
        self.model = model
        self.panel = panel
        self.clock = clock
        model.objectWillChange.sink { [weak self] _ in self?.modelWillChange() }.store(in: &subscriptions)
        panel?.didChange.sink { [weak self] open in
            if open { self?.catchUpNow() }
        }
        .store(in: &subscriptions)
    }

    deinit { catchUp?.cancel() }

    private func modelWillChange() {
        guard !isOpen else { return objectWillChange.send() }
        isBehind = true
        catchUp?.cancel()
        let deadline = clock.now.advanced(by: Self.quiet)
        catchUp = Task { [weak self, clock] in
            // try?: the wait only fails when it's cancelled, because another change came.
            try? await clock.sleep(until: deadline, tolerance: nil)
            if !Task.isCancelled { self?.catchUpNow() }
        }
    }

    private func catchUpNow() {
        catchUp?.cancel()
        catchUp = nil
        guard isBehind else { return }
        isBehind = false
        objectWillChange.send()
    }
}
