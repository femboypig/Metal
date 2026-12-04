import UIKit

package struct Palette {
    package let topColor: UIColor
    package let bottomColor: UIColor
    package let waveColor: UIColor

    package static func placeholder(seed: String?, isDark: Bool) -> Self {
        let colors = ArtworkPlaceholderPalette(seed: seed, isDark: isDark)
        return Self(topColor: colors.top, bottomColor: colors.bottom, waveColor: colors.accent)
    }
}

extension UIImage {

    package func extractPlayerPalette(isDark: Bool) -> Palette {
        let width = 36
        let height = 36
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return defaultMonochromePalette(isDark: isDark, avgLuminance: 0.5)
        }

        UIGraphicsPushContext(context)
        draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPopContext()

        guard let data = context.data else {
            return defaultMonochromePalette(isDark: isDark, avgLuminance: 0.5)
        }
        let ptr = data.bindMemory(to: UInt8.self, capacity: width * height * 4)

        var totalValidPixels = 0
        var sumLuminance: CGFloat = 0
        var sumR: CGFloat = 0
        var sumG: CGFloat = 0
        var sumB: CGFloat = 0
        var sumSat: CGFloat = 0

        var darkPixelsCount = 0
        var lightNeutralCount = 0
        var neutralCount = 0
        var chromaticCount = 0

        let numBins = 16
        var binCounts = [Int](repeating: 0, count: numBins)
        var binSumR = [CGFloat](repeating: 0, count: numBins)
        var binSumG = [CGFloat](repeating: 0, count: numBins)
        var binSumB = [CGFloat](repeating: 0, count: numBins)
        var binSumSat = [CGFloat](repeating: 0, count: numBins)
        var binSumBr = [CGFloat](repeating: 0, count: numBins)

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let alpha = CGFloat(ptr[offset + 3]) / 255.0
                if alpha < 0.5 { continue }

                let r = CGFloat(ptr[offset]) / 255.0
                let g = CGFloat(ptr[offset + 1]) / 255.0
                let b = CGFloat(ptr[offset + 2]) / 255.0

                let luminance = 0.299 * r + 0.587 * g + 0.114 * b
                let color = UIColor(red: r, green: g, blue: b, alpha: 1.0)
                var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
                color.getHue(&h, saturation: &s, brightness: &br, alpha: &a)

                totalValidPixels += 1
                sumLuminance += luminance
                sumR += r
                sumG += g
                sumB += b
                sumSat += s

                let isDarkPixel = br < 0.18 || luminance < 0.16
                let isLightPixel = br > 0.82 && s < 0.22
                let isNeutralPixel = s < 0.16

                if isDarkPixel { darkPixelsCount += 1 }
                if isLightPixel { lightNeutralCount += 1 }
                if isNeutralPixel || isDarkPixel || isLightPixel { neutralCount += 1 }

                if s >= 0.18 && br >= 0.14 && br <= 0.96 {
                    chromaticCount += 1
                    var bin = Int(h * CGFloat(numBins))
                    if bin >= numBins { bin = numBins - 1 }
                    binCounts[bin] += 1
                    binSumR[bin] += r
                    binSumG[bin] += g
                    binSumB[bin] += b
                    binSumSat[bin] += s
                    binSumBr[bin] += br
                }
            }
        }

        guard totalValidPixels > 0 else {
            return defaultMonochromePalette(isDark: isDark, avgLuminance: 0.5)
        }

        let totalF = CGFloat(totalValidPixels)
        let avgLuminance = sumLuminance / totalF
        let avgR = sumR / totalF
        let avgG = sumG / totalF
        let avgB = sumB / totalF
        let darkFraction = CGFloat(darkPixelsCount) / totalF
        let lightFraction = CGFloat(lightNeutralCount) / totalF
        let neutralFraction = CGFloat(neutralCount) / totalF
        let chromaticFraction = CGFloat(chromaticCount) / totalF

        struct ColorCluster {
            let hue: CGFloat
            let saturation: CGFloat
            let brightness: CGFloat
            let fraction: CGFloat
            let score: CGFloat
        }

        var clusters: [ColorCluster] = []
        for i in 0..<numBins {
            let count = binCounts[i]
            guard count > 0 else { continue }
            let frac = CGFloat(count) / totalF
            let meanS = binSumSat[i] / CGFloat(count)
            let meanBr = binSumBr[i] / CGFloat(count)
            let meanH = (CGFloat(i) + 0.5) / CGFloat(numBins)

            let score = frac * 2.5 + meanS * 1.2 + (1.0 - abs(meanBr - 0.55)) * 0.5
            clusters.append(ColorCluster(
                hue: meanH,
                saturation: meanS,
                brightness: meanBr,
                fraction: frac,
                score: score
            ))
        }

        clusters.sort { $0.score > $1.score }

        // --- CASE 1: Pure or near-monochrome artwork (White cover, Black cover, Grayscale) ---
        let primaryCluster = clusters.first
        let isMonochrome = chromaticFraction < 0.06 || (primaryCluster?.fraction ?? 0) < 0.04 || neutralFraction >= 0.88

        if isMonochrome {
            return makeMonochromePalette(isDark: isDark, avgLuminance: avgLuminance, avgR: avgR, avgG: avgG, avgB: avgB)
        }

        guard let primary = primaryCluster else {
            return makeMonochromePalette(isDark: isDark, avgLuminance: avgLuminance, avgR: avgR, avgG: avgG, avgB: avgB)
        }

        // --- CASE 2: Dark Artwork with Small Accent (e.g. 80% black with a bit of red/blue/yellow) ---
        if darkFraction >= 0.60 && primary.fraction < 0.35 {
            let accentWeight = min(max(primary.fraction / 0.35, 0.25), 0.75)
            let sDark = min(max(primary.saturation * accentWeight * 1.25, 0.48), 0.70)
            let bDark = min(max(primary.brightness * 0.48, 0.18), 0.28)

            if isDark {
                let top = UIColor(hue: primary.hue, saturation: sDark, brightness: bDark, alpha: 1.0)
                let bottom = UIColor(hue: primary.hue, saturation: sDark * 0.45, brightness: 0.065, alpha: 1.0)
                let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation * 1.1, 0.95), brightness: 0.85, alpha: 1.0)
                return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
            } else {
                let sLight = min(max(primary.saturation * 0.55, 0.38), 0.60)
                let top = UIColor(hue: primary.hue, saturation: sLight, brightness: 0.93, alpha: 1.0)
                let bottom = UIColor(hue: primary.hue, saturation: sLight * 0.38, brightness: 0.97, alpha: 1.0)
                let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation, 0.90), brightness: 0.75, alpha: 1.0)
                return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
            }
        }

        // --- CASE 3: Light/White Artwork with a Colored Accent (e.g. White cover with colored logo/art) ---
        if lightFraction >= 0.50 && primary.fraction < 0.35 {
            let accentWeight = min(max(primary.fraction / 0.35, 0.30), 0.80)
            let sDark = min(max(primary.saturation * accentWeight * 1.15, 0.48), 0.70)
            let bDark = min(max(primary.brightness * 0.55, 0.22), 0.35)

            if isDark {
                let top = UIColor(hue: primary.hue, saturation: sDark, brightness: bDark, alpha: 1.0)
                let bottom = UIColor(hue: primary.hue, saturation: sDark * 0.40, brightness: 0.07, alpha: 1.0)
                let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation * 1.05, 0.92), brightness: 0.85, alpha: 1.0)
                return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
            } else {
                let sLight = min(max(primary.saturation * 0.52, 0.38), 0.58)
                let top = UIColor(hue: primary.hue, saturation: sLight, brightness: 0.93, alpha: 1.0)
                let bottom = UIColor(hue: primary.hue, saturation: sLight * 0.35, brightness: 0.97, alpha: 1.0)
                let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation, 0.88), brightness: 0.75, alpha: 1.0)
                return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
            }
        }

        // --- CASE 4: Truly Colorful / Chromatic Artwork ---
        let secondary = clusters.dropFirst().first { other in
            let hueDiff = abs(other.hue - primary.hue)
            let circularDiff = min(hueDiff, 1.0 - hueDiff)
            return circularDiff >= 0.08 && other.fraction >= 0.08
        }

        if isDark {
            let s = min(max(primary.saturation * 1.05, 0.62), 0.92)
            let b = min(max(primary.brightness * 0.82, 0.34), 0.55)
            let top = UIColor(hue: primary.hue, saturation: s, brightness: b, alpha: 1.0)

            let bottom: UIColor
            if let sec = secondary {
                let s2 = min(max(sec.saturation * 0.60, 0.35), 0.55)
                let b2 = min(max(sec.brightness * 0.22, 0.07), 0.14)
                bottom = UIColor(hue: sec.hue, saturation: s2, brightness: b2, alpha: 1.0)
            } else {
                bottom = UIColor(hue: primary.hue, saturation: min(s * 0.60, 0.45), brightness: 0.085, alpha: 1.0)
            }

            let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation * 1.10, 0.96), brightness: 0.88, alpha: 1.0)
            return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
        } else {
            let s = min(max(primary.saturation * 0.68, 0.45), 0.72)
            let top = UIColor(hue: primary.hue, saturation: s, brightness: 0.92, alpha: 1.0)

            let bottom: UIColor
            if let sec = secondary {
                let s2 = min(max(sec.saturation * 0.40, 0.22), 0.42)
                bottom = UIColor(hue: sec.hue, saturation: s2, brightness: 0.96, alpha: 1.0)
            } else {
                bottom = UIColor(hue: primary.hue, saturation: min(s * 0.45, 0.30), brightness: 0.965, alpha: 1.0)
            }

            let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation, 0.90), brightness: 0.75, alpha: 1.0)
            return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
        }
    }

    private func makeMonochromePalette(isDark: Bool, avgLuminance: CGFloat, avgR: CGFloat, avgG: CGFloat, avgB: CGFloat) -> Palette {
        let isLightArtwork = avgLuminance > 0.60
        let isWarm = avgR > avgB + 0.03
        let isCool = avgB > avgR + 0.03

        if isDark {
            if isLightArtwork {
                let top: UIColor
                if isWarm {
                    top = UIColor(red: 0.20, green: 0.19, blue: 0.18, alpha: 1.0)
                } else if isCool {
                    top = UIColor(red: 0.17, green: 0.19, blue: 0.23, alpha: 1.0)
                } else {
                    top = UIColor(red: 0.18, green: 0.18, blue: 0.20, alpha: 1.0)
                }
                let bottom = UIColor(red: 0.065, green: 0.065, blue: 0.075, alpha: 1.0)
                let wave = UIColor(red: 0.85, green: 0.87, blue: 0.92, alpha: 1.0)
                return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
            } else {
                let top: UIColor
                if isWarm {
                    top = UIColor(red: 0.14, green: 0.12, blue: 0.12, alpha: 1.0)
                } else if isCool {
                    top = UIColor(red: 0.11, green: 0.13, blue: 0.16, alpha: 1.0)
                } else {
                    top = UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1.0)
                }
                let bottom = UIColor(red: 0.045, green: 0.045, blue: 0.05, alpha: 1.0)
                let wave = UIColor(red: 0.72, green: 0.74, blue: 0.80, alpha: 1.0)
                return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
            }
        } else {
            if isLightArtwork {
                let top: UIColor
                if isWarm {
                    top = UIColor(red: 0.94, green: 0.92, blue: 0.90, alpha: 1.0)
                } else if isCool {
                    top = UIColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1.0)
                } else {
                    top = UIColor(red: 0.92, green: 0.92, blue: 0.94, alpha: 1.0)
                }
                let bottom = UIColor(red: 0.96, green: 0.96, blue: 0.98, alpha: 1.0)
                let wave = UIColor(red: 0.50, green: 0.54, blue: 0.62, alpha: 1.0)
                return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
            } else {
                let top = UIColor(red: 0.86, green: 0.87, blue: 0.90, alpha: 1.0)
                let bottom = UIColor(red: 0.94, green: 0.94, blue: 0.96, alpha: 1.0)
                let wave = UIColor(red: 0.42, green: 0.45, blue: 0.50, alpha: 1.0)
                return Palette(topColor: top, bottomColor: bottom, waveColor: wave)
            }
        }
    }

    private func defaultMonochromePalette(isDark: Bool, avgLuminance: CGFloat) -> Palette {
        makeMonochromePalette(isDark: isDark, avgLuminance: avgLuminance, avgR: 0.5, avgG: 0.5, avgB: 0.5)
    }
}
