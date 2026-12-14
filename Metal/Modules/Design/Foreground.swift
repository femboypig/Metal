import Foundation

package struct Foreground {
    package struct RGB: Equatable {
        package let red: Double
        package let green: Double
        package let blue: Double

        package init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        static let white = RGB(1, 1, 1)
        static let black = RGB(0, 0, 0)
        static let ink = RGB(0.10, 0.10, 0.12)

        package var luminance: Double {
            func linear(_ channel: Double) -> Double {
                let value = min(1, max(0, channel))
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        func mixed(with color: RGB, fraction: Double) -> RGB {
            RGB(red + (color.red - red) * fraction,
                green + (color.green - green) * fraction,
                blue + (color.blue - blue) * fraction)
        }

        package func contrast(with other: RGB) -> Double {
            Self.contrast(luminance, other.luminance)
        }

        static func contrast(_ a: Double, _ b: Double) -> Double {
            (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
    }

    package struct Gradient: Equatable {
        package let top: RGB
        package let bottom: RGB

        package init(top: RGB, bottom: RGB) {
            self.top = top
            self.bottom = bottom
        }

        package func color(at position: Double) -> RGB {
            top.mixed(with: bottom, fraction: min(1, max(0, position)))
        }

        func surface(_ band: ClosedRange<Double>) -> Surface {
            let lower = min(1, max(0, band.lowerBound))
            let upper = min(1, max(0, band.upperBound))
            let first = color(at: lower).luminance
            let last = color(at: upper).luminance
            // Luminance is convex along an sRGB interpolation. Saturated
            // stops can have a darker point between two brighter endpoints.
            var left = lower
            var right = upper
            for _ in 0..<12 {
                let a = left + (right - left) / 3
                let b = right - (right - left) / 3
                if color(at: a).luminance < color(at: b).luminance { right = b }
                else { left = a }
            }
            let midpoint = color(at: (lower + upper) / 2)
            let darkest = min(first, last, color(at: (left + right) / 2).luminance)
            return Surface(midpoint: midpoint, luminance: darkest...max(first, last))
        }
    }

    package struct Bands: Equatable {
        package let header, title, artist, favorite, progress, time, controls, footer: ClosedRange<Double>

        package init(header: ClosedRange<Double>, title: ClosedRange<Double>, artist: ClosedRange<Double>,
                     favorite: ClosedRange<Double>, progress: ClosedRange<Double>, time: ClosedRange<Double>,
                     controls: ClosedRange<Double>, footer: ClosedRange<Double>) {
            self.header = header
            self.title = title
            self.artist = artist
            self.favorite = favorite
            self.progress = progress
            self.time = time
            self.controls = controls
            self.footer = footer
        }
    }

    package struct Toggle {
        package let active: RGB
        package let inactive: RGB
    }

    package let header, headerIcon, title, artist, track, progress, time, transport, playFill, playIcon, footer: RGB
    package let favorite, toggle: Toggle
    package let lightStatus: Bool
    package let headerShade: Double

    package init(gradient: Gradient, bands: Bands, accent: RGB) {
        let header = gradient.surface(bands.header)
        let track = gradient.surface(bands.progress)
        let controls = gradient.surface(bands.controls)
        let favorite = gradient.surface(bands.favorite)

        // The small artwork-backed heading needs extra contrast around middle luminance.
        let headerTarget = 5.5
        let needsShade = max(header.contrast(.black), header.contrast(.white)) < headerTarget
        let shade = needsShade ? max(0, 1 - (1.05 / headerTarget - 0.05) / header.luminance.upperBound) : 0
        headerShade = shade
        self.header = needsShade ? .white : header.pole
        headerIcon = needsShade ? .white : header.primary
        title = gradient.surface(bands.title).primary
        artist = gradient.surface(bands.artist).secondary(text: true)
        self.track = track.secondary(text: false, strength: 0.34)
        progress = track.primary
        time = gradient.surface(bands.time).secondary(text: true)
        transport = controls.primary
        playFill = controls.primary
        playIcon = Surface(midpoint: playFill, luminance: playFill.luminance...playFill.luminance).pole
        footer = gradient.surface(bands.footer).secondary(text: false, strength: 0.76)
        self.favorite = favorite.toggle(accent, strength: 0.59)
        toggle = controls.toggle(accent, strength: 0.43)
        let statusLuminance = gradient.top.luminance * (1 - shade)
        lightStatus = RGB.contrast(1, statusLuminance) >= RGB.contrast(0, statusLuminance)
    }

    struct Surface {
        let midpoint: RGB
        let luminance: ClosedRange<Double>

        var pole: RGB { contrast(.white) >= contrast(.black) ? .white : .black }
        var primary: RGB { fit(pole == .white ? .white : .ink, minimum: 4.65) }

        func contrast(_ color: RGB) -> Double {
            let value = color.luminance
            let closest = min(luminance.upperBound, max(luminance.lowerBound, value))
            return RGB.contrast(value, closest)
        }

        func secondary(text: Bool, strength: Double = 0.72) -> RGB {
            fit(midpoint.mixed(with: primary, fraction: strength), minimum: text ? 4.65 : 3.12)
        }

        func toggle(_ accent: RGB, strength: Double) -> Toggle {
            let inactive = secondary(text: false, strength: strength)
            let minimum = min(contrast(pole), max(4.65, contrast(inactive) + 0.35))
            return Toggle(active: fit(accent, minimum: minimum), inactive: inactive)
        }

        func fit(_ preferred: RGB, minimum: Double) -> RGB {
            if contrast(preferred) >= minimum { return preferred }
            let end = pole
            guard contrast(end) >= minimum else { return end }
            var lower = 0.0
            var upper = 1.0
            for _ in 0..<14 {
                let fraction = (lower + upper) / 2
                if contrast(preferred.mixed(with: end, fraction: fraction)) >= minimum { upper = fraction }
                else { lower = fraction }
            }
            return preferred.mixed(with: end, fraction: upper)
        }
    }
}
