import Foundation

enum Policy {
    static func canAnalyze(permission: Bool, thermal: ProcessInfo.ThermalState, lowPower: Bool, memoryCooldown: Bool) -> Bool {
        permission && !lowPower && !memoryCooldown && thermal.rawValue < ProcessInfo.ThermalState.critical.rawValue
    }

    static func delay(after seconds: Double, thermal: ProcessInfo.ThermalState, playing: Bool) -> Double {
        if thermal == .serious {
            return max(3, min(45, seconds * (playing ? 17 : 9)))
        }
        let fair = thermal == .fair
        let costMultiplier: Double = playing ? (fair ? 6 : 3) : (fair ? 3 : 1)
        return max(fair ? 0.6 : 0.18, min(20, seconds * costMultiplier))
    }
}
