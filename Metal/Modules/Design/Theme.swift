import UIKit

package enum Theme {
    package static var background -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.055, green: 0.055, blue: 0.063, alpha: 1.0)
                : UIColor(red: 0.965, green: 0.965, blue: 0.975, alpha: 1.0)
        }
    }

    package static var card -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.095, green: 0.095, blue: 0.108, alpha: 1.0)
                : .white
        }
    }

    package static var border -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.09)
                : UIColor.black.withAlphaComponent(0.10)
        }
    }

    package static var text -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.957, green: 0.945, blue: 0.914, alpha: 1.0)
                : UIColor(red: 0.08, green: 0.08, blue: 0.095, alpha: 1.0)
        }
    }

    package static var secondaryText -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.57, green: 0.57, blue: 0.59, alpha: 1.0)
                : UIColor(red: 0.38, green: 0.38, blue: 0.42, alpha: 1.0)
        }
    }


    package static var accent -> UIColor {
        UIColor(red: 0.85, green: 0.36, blue: 0.22, alpha: 1.0)
    }

    package static var onAccent -> UIColor {
        .white
    }


    package static var miniPlayer -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.105, green: 0.105, blue: 0.118, alpha: 0.98)
                : UIColor.white.withAlphaComponent(0.98)
        }
    }

    package static func interpolate(from: UIColor, to: UIColor, progress: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0

        from.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        to.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)

        let p = max(0.0, min(1.0, progress))
        return UIColor(
            red: r1 + (r2 - r1) * p,
            green: g1 + (g2 - g1) * p,
            blue: b1 + (b2 - b1) * p,
            alpha: a1 + (a2 - a1) * p
        )
    }
}
