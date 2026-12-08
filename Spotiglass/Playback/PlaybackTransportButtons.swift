import AppKit
import SwiftUI

/// SwiftUI's macOS 26 button bridge does not publish its accessibility label
/// for ordinary hosted buttons. Keep the visual SwiftUI content and put a
/// transparent native button beside it so AppKit gets a real AXButton (#334).
/// The pop-out lyrics window uses it too (#439).
struct PlaybackTransportButton<Content: View>: View {
    let accessibilityLabel: String
    let accessibilityHint: String
    let size: CGSize
    let isEnabled: Bool
    let action: () -> Void
    let content: Content

    init(
        accessibilityLabel: String,
        accessibilityHint: String,
        size: CGSize = SpotiglassDesign.Layout.iconButtonFrame,
        isEnabled: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityHint = accessibilityHint
        self.size = size
        self.isEnabled = isEnabled
        self.action = action
        self.content = content()
    }

    var body: some View {
        ZStack {
            content
                .accessibilityHidden(true)

            Button(action: {}) {
                EmptyView()
            }
            .frame(width: size.width, height: size.height)
            .hidden()
            .allowsHitTesting(false)
            .disabled(!isEnabled)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(accessibilityHint)
            .accessibilityHidden(true)

            // The native button is borderless and titleless, so it is already
            // visually transparent. A near-zero opacity here makes SwiftUI's
            // AppKit bridge swallow mouse events before they reach the button.
            PlaybackNativeButton(
                accessibilityLabel: accessibilityLabel,
                accessibilityHint: accessibilityHint,
                isEnabled: isEnabled,
                action: action
            )
            .frame(width: size.width, height: size.height)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
    }
}

private struct PlaybackNativeButton: NSViewRepresentable {
    let accessibilityLabel: String
    let accessibilityHint: String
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
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel(accessibilityLabel)
        button.setAccessibilityHelp(accessibilityHint)
        button.toolTip = accessibilityHint
    }
}
