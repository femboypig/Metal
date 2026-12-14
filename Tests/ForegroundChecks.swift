import Foundation

@main
enum ForegroundChecks {
    typealias RGB = Foreground.RGB
    typealias Gradient = Foreground.Gradient

    static func main() {
        let bands = Foreground.Bands(header: 0.08...0.13, title: 0.51...0.54, artist: 0.59...0.61,
            favorite: 0.53...0.59, progress: 0.72...0.74, time: 0.75...0.77,
            controls: 0.81...0.88, footer: 0.92...0.96)
        let accent = RGB(0.85, 0.36, 0.22)
        let gradients = [
            Gradient(top: RGB(0.22, 0.24, 0.29), bottom: RGB(0.03, 0.05, 0.09)),
            Gradient(top: RGB(0.91, 0.87, 0.85), bottom: RGB(0.97, 0.94, 0.90)),
            Gradient(top: RGB(0.99, 0.24, 0.10), bottom: RGB(0.32, 0.02, 0.59)),
            Gradient(top: RGB(0.07, 0.28, 0.57), bottom: RGB(0.94, 0.76, 0.51)),
            Gradient(top: RGB(1, 0, 0), bottom: RGB(0, 0.56, 1)),
            Gradient(top: RGB(141.0/255, 132.0/255, 13.0/255), bottom: RGB(22.0/255, 22.0/255, 12.0/255))
        ]
        for (index, gradient) in gradients.enumerated() {
            let foreground = Foreground(gradient: gradient, bands: bands, accent: accent)
            let text = [(foreground.title, bands.title),
                (foreground.artist, bands.artist), (foreground.time, bands.time)]
            let controls = [(foreground.favorite.active, bands.favorite),
                (foreground.favorite.inactive, bands.favorite), (foreground.track, bands.progress),
                (foreground.progress, bands.progress), (foreground.toggle.active, bands.controls),
                (foreground.toggle.inactive, bands.controls), (foreground.transport, bands.controls),
                (foreground.playFill, bands.controls), (foreground.footer, bands.footer)]
            check(text, minimum: 4.5, gradient: gradient, fixture: index)
            let header = gradient.surface(bands.header)
            let lower = header.luminance.lowerBound * (1 - foreground.headerShade)
            let upper = header.luminance.upperBound * (1 - foreground.headerShade)
            let shaded = lower...upper
            let headerSurface = Foreground.Surface(midpoint: header.midpoint, luminance: shaded)
            precondition(headerSurface.contrast(foreground.header) >= 5.5 - 0.0001)
            precondition(headerSurface.contrast(foreground.headerIcon) >= 3)
            check(controls, minimum: 3, gradient: gradient, fixture: index)
            precondition(foreground.playIcon.contrast(with: foreground.playFill) >= 4.5)
            precondition(foreground.track != foreground.progress, "Progress must distinguish the two portions")
            precondition(foreground.toggle.active != foreground.toggle.inactive, "Toggle states must be distinct")
            let surface = gradient.surface(bands.controls)
            precondition(surface.contrast(foreground.toggle.active) > surface.contrast(foreground.toggle.inactive))
        }

        let dark = Foreground(gradient: gradients[0], bands: bands, accent: accent)
        let light = Foreground(gradient: gradients[1], bands: bands, accent: accent)
        precondition(dark.lightStatus && !light.lightStatus)
        precondition(dark.title.luminance > dark.artist.luminance && light.title.luminance < light.artist.luminance)
        let mixed = Foreground(gradient: gradients[3], bands: bands, accent: accent)
        precondition(mixed.header.luminance > 0.5 && mixed.footer.luminance < 0.25,
            "The same gradient can require light header controls and dark footer controls")

        let olive = Foreground(gradient: gradients[5], bands: bands, accent: accent)
        precondition(olive.header.luminance == 1 && olive.headerShade > 0 && olive.lightStatus,
                     "The muted yellow artwork fixture should have a white, shaded header")
        precondition(light.headerShade == 0 && dark.headerShade == 0)

        // The middle of this band is darker than either stop.
        let saturated = gradients[4].surface(0...1)
        precondition(saturated.luminance.lowerBound < min(gradients[4].top.luminance, gradients[4].bottom.luminance))
        precondition(abs(RGB(0, 0, 0).contrast(with: RGB(1, 1, 1)) - 21) < 0.001)
        print("Player foreground contrast passed for dark, light, saturation and mixed bands")
    }

    private static func check(_ pairs: [(RGB, ClosedRange<Double>)], minimum: Double,
                              gradient: Gradient, fixture: Int) {
        for (role, pair) in pairs.enumerated() {
            let (foreground, band) = pair
            for index in 0...128 {
                let fraction = Double(index) / 128
                let position = band.lowerBound + (band.upperBound - band.lowerBound) * fraction
                let ratio = foreground.contrast(with: gradient.color(at: position))
                precondition(ratio >= minimum, "Fixture \(fixture) role \(role), y=\(position): \(ratio) < \(minimum)")
            }
        }
    }
}
