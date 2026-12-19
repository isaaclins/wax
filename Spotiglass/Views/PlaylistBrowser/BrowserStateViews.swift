import SwiftUI

struct EmptyStateView<Accessory: View>: View {
    let title: String
    let message: String
    /// Under the message: an empty playlist's description (#1178).
    let accessory: Accessory

    init(title: String, message: String, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.message = message
        self.accessory = accessory()
    }

    var body: some View {
        VStack(spacing: SpotiglassDesign.spacingM) {
            Text(title)
                .waxFont(.title3.weight(.semibold))

            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: SpotiglassDesign.Layout.messageMaxWidth)

            accessory
        }
        .padding(SpotiglassDesign.spacingL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

extension EmptyStateView where Accessory == EmptyView {
    init(title: String, message: String) {
        self.init(title: title, message: message) { EmptyView() }
    }
}
