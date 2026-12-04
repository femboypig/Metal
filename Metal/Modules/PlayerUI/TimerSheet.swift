import Design
import UIKit

// MARK: - Sleep timer

package final class TimerSheet: UIViewController {
    package var endDate: Date?
    package var onStart: ((Double) -> Void)?
    package var onCancel: (() -> Void)?
    private let dial = CircularTimerDialView()
    private let finishLabel = UILabel()
    private let statusLabel = UILabel()
    private let startButton = UIButton(type: .system)
    private var statusTimer: Timer?

    deinit { statusTimer?.invalidate() }

    package override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let scroll = UIScrollView()
        scroll.delaysContentTouches = false
        scroll.canCancelContentTouches = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 8
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
        ])
        let header = UIStackView()
        header.alignment = .center
        let title = UILabel()
        title.text = "Sleep timer"
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        header.addArrangedSubview(title)
        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 27)), for: .normal)
        close.tintColor = .tertiaryLabel
        close.accessibilityLabel = "Close sleep timer"
        close.widthAnchor.constraint(equalToConstant: 44).isActive = true
        close.heightAnchor.constraint(equalToConstant: 44).isActive = true
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        header.addArrangedSubview(close)
        stack.addArrangedSubview(header)
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(statusLabel)

        let dialContainer = UIView()
        dial.translatesAutoresizingMaskIntoConstraints = false
        dialContainer.addSubview(dial)
        NSLayoutConstraint.activate([
            dial.centerXAnchor.constraint(equalTo: dialContainer.centerXAnchor),
            dial.topAnchor.constraint(equalTo: dialContainer.topAnchor),
            dial.bottomAnchor.constraint(equalTo: dialContainer.bottomAnchor),
            dial.widthAnchor.constraint(equalTo: dial.heightAnchor),
            dial.widthAnchor.constraint(lessThanOrEqualTo: dialContainer.widthAnchor),
            dial.heightAnchor.constraint(equalToConstant: 216)
        ])
        stack.addArrangedSubview(dialContainer)
        if let endDate, endDate > Date() {
            dial.setDuration(minutes: ceil(endDate.timeIntervalSinceNow / 60))
        }
        dial.onDurationChanged = { [weak self] _ in self?.updateFinishTime() }
        finishLabel.textAlignment = .center
        finishLabel.font = .preferredFont(forTextStyle: .subheadline)
        finishLabel.textColor = .secondaryLabel
        finishLabel.numberOfLines = 0
        finishLabel.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(finishLabel)

        let presets = UIStackView()
        presets.spacing = 8
        presets.distribution = .fillEqually
        for minutes in [15, 30, 45, 60] {
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.tinted()
            config.title = "\(minutes)m"
            config.baseForegroundColor = .label
            config.baseBackgroundColor = .secondarySystemFill
            config.cornerStyle = .capsule
            button.configuration = config
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.accessibilityLabel = "\(minutes) minutes"
            button.addAction(UIAction { [weak self] _ in
                self?.dial.setDuration(minutes: Double(minutes))
                self?.updateFinishTime()
                UISelectionFeedbackGenerator().selectionChanged()
            }, for: .touchUpInside)
            presets.addArrangedSubview(button)
        }
        stack.addArrangedSubview(presets)
        var config = UIButton.Configuration.filled()
        config.title = endDate.map { $0 > Date() } == true ? "Update timer" : "Set timer"
        config.image = PlaybackIcon.sleep.image(size: 17)
        config.imagePadding = 10
        config.baseBackgroundColor = UIColor(red: 0.78, green: 0.24, blue: 0.12, alpha: 1)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        startButton.configuration = config
        startButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        startButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let minutes = self.dial.durationMinutes
            self.dismiss(animated: true) { self.onStart?(minutes) }
        }, for: .touchUpInside)
        stack.addArrangedSubview(startButton)
        if endDate.map({ $0 > Date() }) == true {
            let cancel = UIButton(type: .system)
            cancel.setTitle("Cancel timer", for: .normal)
            cancel.tintColor = .systemRed
            cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            cancel.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.dismiss(animated: true) { self.onCancel?() }
            }, for: .touchUpInside)
            stack.addArrangedSubview(cancel)
        }
        updateStatus()
        updateFinishTime()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.updateStatus()
            self?.updateFinishTime()
        }
    }

    package override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        var ancestor = dial.superview
        while let container = ancestor {
            for case let pan as UIPanGestureRecognizer in container.gestureRecognizers ?? [] {
                pan.require(toFail: dial.rotationGesture)
            }
            ancestor = container.superview
        }
    }

    private func updateStatus() {
        if let endDate, endDate > Date() {
            let seconds = Int(ceil(endDate.timeIntervalSinceNow))
            statusLabel.text = String(format: "Timer active · %d:%02d remaining", seconds / 60, seconds % 60)
        } else {
            statusLabel.text = "Turn the dial to choose a duration."
        }
    }

    private func updateFinishTime() {
        let finish = Date().addingTimeInterval(dial.durationMinutes * 60)
        let time = DateFormatter.localizedString(from: finish, dateStyle: .none, timeStyle: .short)
        finishLabel.text = "Playback fades out at \(time)"
    }
}

final class CircularTimerDialView: UIControl, UIGestureRecognizerDelegate {
    private(set) var durationMinutes: Double = 30
    var onDurationChanged: ((Double) -> Void)?
    private(set) lazy var rotationGesture = UIPanGestureRecognizer(target: self, action: #selector(rotateDial(_:)))
    private let feedback = UISelectionFeedbackGenerator()
    private let valueLabel = UILabel()
    private let unitLabel = UILabel()
    private let startAngle: CGFloat = .pi * 0.75
    private let sweep: CGFloat = .pi * 1.5
    private var previousTouchAngle: CGFloat?
    private var fraction: CGFloat { CGFloat((durationMinutes - 5) / 115) }

    override init(frame: CGRect) { super.init(frame: frame); setup() }
    required init?(coder: NSCoder) { super.init(coder: coder); setup() }

    private func setup() {
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = "Sleep duration"
        accessibilityTraits = .adjustable
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 46, weight: .light)
        valueLabel.textAlignment = .center
        unitLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        unitLabel.textAlignment = .center
        unitLabel.textColor = .secondaryLabel
        unitLabel.text = "MINUTES"
        for label in [valueLabel, unitLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.isAccessibilityElement = false
            addSubview(label)
        }
        NSLayoutConstraint.activate([
            valueLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -8),
            unitLabel.topAnchor.constraint(equalTo: valueLabel.bottomAnchor, constant: 2),
            unitLabel.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
        rotationGesture.maximumNumberOfTouches = 1
        rotationGesture.delegate = self
        addGestureRecognizer(rotationGesture)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapDial(_:)))
        tap.delegate = self
        tap.require(toFail: rotationGesture)
        addGestureRecognizer(tap)
        setDuration(minutes: 30)
    }

    func setDuration(minutes: Double) {
        durationMinutes = min(120, max(5, minutes))
        valueLabel.text = "\(Int(durationMinutes))"
        accessibilityValue = "\(Int(durationMinutes)) minutes"
        setNeedsDisplay()
    }

    override func accessibilityIncrement() { adjust(to: durationMinutes + 5) }
    override func accessibilityDecrement() { adjust(to: durationMinutes - 5) }

    private func adjust(to minutes: Double) {
        let old = durationMinutes
        setDuration(minutes: minutes)
        if old != durationMinutes {
            feedback.selectionChanged()
            onDurationChanged?(durationMinutes)
            sendActions(for: .valueChanged)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: self)
        let radius = min(bounds.width, bounds.height) * 0.5 - 24
        return abs(hypot(point.x - bounds.midX, point.y - bounds.midY) - radius) < 32
    }

    @objc private func rotateDial(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            feedback.prepare()
            previousTouchAngle = nil
            let translation = gesture.translation(in: self)
            handlePoint(CGPoint(x: point.x - translation.x, y: point.y - translation.y))
            handlePoint(point)
        case .changed:
            handlePoint(point)
        case .ended:
            handlePoint(point)
            previousTouchAngle = nil
        default:
            previousTouchAngle = nil
        }
    }

    @objc private func tapDial(_ gesture: UITapGestureRecognizer) {
        previousTouchAngle = nil
        feedback.prepare()
        handlePoint(gesture.location(in: self))
        previousTouchAngle = nil
    }

    private func handlePoint(_ p: CGPoint) {
        let dx = p.x - bounds.midX, dy = p.y - bounds.midY
        guard hypot(dx, dy) > 35 else { return }
        let angle = atan2(dy, dx)
        if let previous = previousTouchAngle {
            var delta = angle - previous
            if delta > .pi { delta -= 2 * .pi }
            if delta < -.pi { delta += 2 * .pi }
            // Maintain a continuous angle, including between snapped increments.
            trackingFraction = min(1, max(0, trackingFraction + delta / sweep))
        } else {
            var relative = angle - startAngle
            if relative < 0 { relative += 2 * .pi }
            if relative <= sweep { trackingFraction = relative / sweep }
            else { trackingFraction = relative - sweep < (2 * .pi - sweep) / 2 ? 1 : 0 }
        }
        previousTouchAngle = angle
        adjust(to: (Double(trackingFraction) * 115 / 5).rounded() * 5 + 5)
    }
    private var trackingFraction: CGFloat = 0

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2 - 24
        guard radius > 0 else { return }
        let track = UIBezierPath(arcCenter: center, radius: radius,
            startAngle: startAngle, endAngle: startAngle + sweep, clockwise: true)
        UIColor.tertiarySystemFill.setStroke()
        track.lineWidth = 3
        track.lineCapStyle = .round
        track.stroke()
        for index in 0...46 {
            let progress = CGFloat(index) / 46
            let angle = startAngle + progress * sweep
            let major = index % 2 == 0
            let outer = radius - 12
            let inner = outer - (major ? 9.0 : 4.0)
            let path = UIBezierPath()
            path.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
            path.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
            (progress <= fraction ? UIColor.systemOrange.withAlphaComponent(0.85) : UIColor.quaternaryLabel).setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        if fraction > 0 {
            for index in 0..<100 {
                let a = CGFloat(index) / 100 * fraction
                let b = CGFloat(index + 1) / 100 * fraction
                let color = UIColor(hue: 0.075 - 0.045 * a, saturation: 0.82, brightness: 1, alpha: 1)
                let arc = UIBezierPath(arcCenter: center, radius: radius,
                    startAngle: startAngle + a * sweep, endAngle: startAngle + b * sweep, clockwise: true)
                color.setStroke()
                arc.lineWidth = 4
                arc.lineCapStyle = .round
                arc.stroke()
            }
        }
        let angle = startAngle + fraction * sweep
        let knob = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        context.saveGState()
        context.setShadow(offset: .zero, blur: 12, color: UIColor.systemOrange.withAlphaComponent(0.5).cgColor)
        UIColor.systemOrange.setFill()
        UIBezierPath(ovalIn: CGRect(x: knob.x - 7, y: knob.y - 7, width: 14, height: 14)).fill()
        context.restoreGState()
        UIColor.systemBackground.setFill()
        UIBezierPath(ovalIn: CGRect(x: knob.x - 2, y: knob.y - 2, width: 4, height: 4)).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: UIColor.tertiaryLabel]
        ("5m" as NSString).draw(at: CGPoint(x: center.x - radius * 0.72 - 8, y: center.y + radius * 0.72 + 15), withAttributes: attrs)
        ("2h" as NSString).draw(at: CGPoint(x: center.x + radius * 0.72 - 7, y: center.y + radius * 0.72 + 15), withAttributes: attrs)
    }
}
