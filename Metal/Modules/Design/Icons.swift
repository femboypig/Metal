#if os(iOS)
import UIKit

package enum PlaybackIcon: String {
    case previous = "PlaybackPrevious"
    case next = "PlaybackNext"
    case play = "PlaybackPlay"
    case pause = "PlaybackPause"
    case heartOutline = "heart"
    case heartFilled = "heart.fill"
    case shuffle = "ControlShuffle"
    case repeatAll = "ControlRepeat"
    case repeatOne = "ControlRepeatOne"
    case plus = "ControlPlus"
    case queue = "ControlQueue"
    case share = "ControlShare"
    case broadcast = "ControlBroadcast"
    case trash = "ControlTrash"
    case plusCircle = "ControlPlusCircle"
    case sleep = "ControlSleep"

    private static let cache = NSCache<NSString, UIImage>()

    /// These two glyphs share a canvas and optical center. Their SVG alpha
    /// areas match at a 22 pt share height and a 26 pt queue width; centering
    /// their bounds alone leaves the queue looking too high beside the arrow.
    package func footerImage() -> UIImage? {
        guard self == .share || self == .queue else { return nil }
        let key = "\(rawValue)-footer" as NSString
        if let image = Self.cache.object(forKey: key) { return image }
        guard let source = UIImage(named: rawValue) else { return nil }
        let scale: CGFloat = self == .share ? 22 / 224 : 26 / 224
        let inkCenter = self == .share
            ? CGPoint(x: 128.13, y: 150.03)
            : CGPoint(x: 129.27, y: 127.20)
        // Preserve share's position and align the queue's center of visible ink.
        let center = CGPoint(x: 18, y: 20.16)
        let drawing = CGRect(x: center.x - inkCenter.x * scale,
            y: center.y - inkCenter.y * scale, width: 256 * scale, height: 256 * scale)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 36, height: 36)).image { _ in
            source.draw(in: drawing)
        }.withRenderingMode(.alwaysTemplate)
        Self.cache.setObject(image, forKey: key)
        return image
    }

    package func image(size: CGFloat) -> UIImage? {
        if self == .heartOutline || self == .heartFilled {
            return UIImage(systemName: rawValue,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
        }
        let key = "\(rawValue)-\(size)" as NSString
        if let image = Self.cache.object(forKey: key) { return image }
        guard let source = UIImage(named: rawValue) else { return nil }
        // SF Symbols point sizes are font metrics, not square image dimensions.
        // Keep the previous transport control footprint and fit the SVG's ink,
        // excluding its export padding, into that same space.
        let canvas: CGSize
        switch self {
        case .shuffle, .repeatAll, .repeatOne, .queue, .share, .broadcast, .trash, .plusCircle, .sleep:
            let symbol: String
            switch self {
            case .shuffle: symbol = "shuffle"
            case .queue: symbol = "list.bullet"
            case .share: symbol = "square.and.arrow.up"
            case .broadcast: symbol = "airplayaudio"
            case .trash: symbol = "trash"
            case .plusCircle: symbol = "plus.circle"
            case .sleep: symbol = "moon.zzz"
            default: symbol = "repeat"
            }
            canvas = UIImage(systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))?.size
                ?? CGSize(width: size * 1.3, height: size)
        default:
            canvas = CGSize(width: size, height: size)
        }
        let ink: CGRect
        switch self {
        case .shuffle: ink = CGRect(x: 16, y: 35.97, width: 224, height: 184.06)
        case .repeatAll: ink = CGRect(x: 16, y: 33.32, width: 224, height: 189.36)
        case .repeatOne: ink = CGRect(x: 16, y: 34.33, width: 224, height: 187.34)
        case .queue: ink = CGRect(x: 16.00, y: 58.69, width: 224.00, height: 138.62)
        case .share: ink = CGRect(x: 38.82, y: 16.00, width: 178.36, height: 224.00)
        case .broadcast: ink = CGRect(x: 16.00, y: 29.08, width: 224.00, height: 197.84)
        case .trash: ink = CGRect(x: 30.67, y: 16.00, width: 194.66, height: 224.00)
        case .plusCircle: ink = CGRect(x: 17.56, y: 16.52, width: 220.88, height: 223.48)
        case .sleep: ink = CGRect(x: 21.00, y: 16.00, width: 214.00, height: 224.00)
        default: ink = CGRect(x: 0, y: 0, width: 256, height: 256)
        }
        let scale = min(canvas.width / ink.width, canvas.height / ink.height)
        let drawing = CGRect(
            x: (canvas.width - ink.width * scale) / 2 - ink.minX * scale,
            y: (canvas.height - ink.height * scale) / 2 - ink.minY * scale,
            width: 256 * scale, height: 256 * scale)
        let image = UIGraphicsImageRenderer(size: canvas).image { _ in
            source.draw(in: drawing)
        }.withRenderingMode(.alwaysTemplate)
        Self.cache.setObject(image, forKey: key)
        return image
    }
}
#endif
