import AppKit
import XCTest

extension NSColor {
    /// The WCAG contrast ratio between this color and `other`, both read in sRGB: 1 when they are
    /// the same, 21 for black on white. Throws (one failed assertion, not a crashed run) for a
    /// color with no sRGB form, such as a pattern.
    func contrastRatio(with other: NSColor) throws -> Double {
        let (first, second) = try (Self.relativeLuminance(self), Self.relativeLuminance(other))
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private static func relativeLuminance(_ color: NSColor) throws -> Double {
        let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB), "\(color) has no sRGB form")
        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }
}
