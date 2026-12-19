import AppKit

extension NSColor {
    /// The WCAG contrast ratio between this color and `other`, both read in sRGB: 1 when they are
    /// the same, 21 for black on white.
    func contrastRatio(with other: NSColor) -> Double {
        let (first, second) = (Self.relativeLuminance(self), Self.relativeLuminance(other))
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private static func relativeLuminance(_ color: NSColor) -> Double {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }
}
