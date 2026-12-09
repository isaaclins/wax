import AppKit
import SwiftUI

/// SwiftUI's macOS 26 button bridge does not publish its accessibility label
/// for ordinary hosted buttons, and the element it makes for a hosted AppKit
/// button has the button's role and label but no press action (#1053). So the
/// visual SwiftUI content takes the clicks through a transparent native button
/// (#334), and the whole control is one accessibility element of its own, with
/// the label, the button role and a press action that runs the same action, which
/// VoiceOver and the accessibility interface can activate.
/// The pop-out lyrics window uses it too (#439).
struct PlaybackTransportButton<Content: View>: View {
    let accessibilityLabel: String
    let accessibilityHint: String
    /// What hovering shows; the hint when there is none. VoiceOver says the hint either way: a
    /// `.help` on the call site would replace it, since this is the element VoiceOver reads (#1053).
    let tooltip: String?
    let size: CGSize
    let isEnabled: Bool
    let action: () -> Void
    let content: Content

    init(
        accessibilityLabel: String,
        accessibilityHint: String,
        tooltip: String? = nil,
        size: CGSize = SpotiglassDesign.Layout.iconButtonFrame,
        isEnabled: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityHint = accessibilityHint
        self.tooltip = tooltip
        self.size = size
        self.isEnabled = isEnabled
        self.action = action
        self.content = content()
    }

    var body: some View {
        ZStack {
            content

            // The native button is borderless and titleless, so it is already
            // visually transparent. A near-zero opacity here makes SwiftUI's
            // AppKit bridge swallow mouse events before they reach the button.
            PlaybackNativeButton(
                accessibilityLabel: accessibilityLabel,
                tooltip: tooltip ?? accessibilityHint,
                isEnabled: isEnabled,
                action: action
            )
            .frame(width: size.width, height: size.height)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .help(tooltip ?? accessibilityHint)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if isEnabled { action() }
        }
        .disabled(!isEnabled)
    }
}

/// Only takes the clicks: the accessibility element is the SwiftUI one around it. It keeps the
/// label so code that looks for the button by its label (the latency probe, tests) finds it.
private struct PlaybackNativeButton: NSViewRepresentable {
    let accessibilityLabel: String
    let tooltip: String
    let isEnabled: Bool
    let action: () -> Void

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func performAction(_ sender: NSButton) {
            _ = sender
            action()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(frame: .zero)
        button.title = ""
        button.isBordered = false
        button.setAccessibilityElement(false)
        configure(button, coordinator: context.coordinator)
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.action = action
        configure(nsView, coordinator: context.coordinator)
    }

    private func configure(_ button: NSButton, coordinator: Coordinator) {
        button.target = coordinator
        button.action = #selector(Coordinator.performAction(_:))
        button.isEnabled = isEnabled
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = tooltip
    }
}
