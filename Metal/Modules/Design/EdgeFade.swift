import UIKit

package final class EdgeFade: UIView {
    private let gradient = CAGradientLayer()
    private let fromTop: Bool
    private let color: UIColor

    package init(fromTop: Bool, color: UIColor) {
        self.fromTop = fromTop
        self.color = color
        super.init(frame: .zero)
        self.isUserInteractionEnabled = false
        self.backgroundColor = .clear

        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint   = CGPoint(x: 0.5, y: 1)
        self.layer.addSublayer(gradient)
    }

    package required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = self.bounds

        let bg = color.resolvedColor(with: self.traitCollection)
        let transparentBg = bg.withAlphaComponent(0.0)

        if fromTop {
            // Completely smooth continuous fade from solid to transparent, eliminating any hard line
            gradient.colors = [bg.cgColor, transparentBg.cgColor]
            gradient.locations = [0.0, 1.0]
        } else {
            // Completely smooth continuous fade from transparent to solid
            gradient.colors = [transparentBg.cgColor, bg.cgColor]
            gradient.locations = [0.0, 1.0]
        }
    }
}
