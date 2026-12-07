import UIKit

package struct PulsePalette {
    package let primary: SIMD3<Float>
    package let secondary: SIMD3<Float>
    package let accent: SIMD3<Float>

    package init(_ palette: Palette) {
        primary = Self.tone(palette.waveColor, shift: -0.035, saturation: 0.30)
        secondary = Self.tone(palette.bottomColor, shift: 0.07, saturation: 0.46)
        accent = Self.tone(palette.topColor, shift: -0.12, saturation: 0.34)
    }

    private init(primary: SIMD3<Float>, secondary: SIMD3<Float>, accent: SIMD3<Float>) {
        self.primary = primary
        self.secondary = secondary
        self.accent = accent
    }

    package static let neutral = Self(primary: SIMD3(0.88, 0.34, 0.60),
                                      secondary: SIMD3(0.25, 0.55, 0.73),
                                      accent: SIMD3(0.83, 0.50, 0.30))

    package func mix(with other: Self, fraction: Float) -> Self {
        Self(primary: primary + (other.primary - primary) * fraction,
             secondary: secondary + (other.secondary - secondary) * fraction,
             accent: accent + (other.accent - accent) * fraction)
    }

    private static func tone(_ color: UIColor, shift: CGFloat, saturation: CGFloat) -> SIMD3<Float> {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
        guard color.getHue(&h, saturation: &s, brightness: &v, alpha: nil) else { return SIMD3(0.6, 0.54, 0.62) }
        let hue = s < 0.08 ? 0.75 + shift * 2 : h + shift
        let rich = UIColor(hue: hue - floor(hue), saturation: min(0.9, max(s, saturation)),
                           brightness: 0.72 + v * 0.24, alpha: 1)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        rich.getRed(&r, green: &g, blue: &b, alpha: nil)
        return SIMD3(Float(r), Float(g), Float(b))
    }
}
