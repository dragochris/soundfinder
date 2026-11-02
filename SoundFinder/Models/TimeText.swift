import Foundation

/// Time as it is shown in the player: "0:11.34", "1:02:03.5".
nonisolated enum TimeText {
    static func clock(_ seconds: Double, decimals: Int = 2) -> String {
        let scale = pow(10, Double(decimals))
        let total = (max(seconds, 0) * scale).rounded() / scale
        let hours = Int(total) / 3600
        let minutes = (Int(total) % 3600) / 60
        let rest = total - Double(hours * 3600 + minutes * 60)
        let width = decimals > 0 ? decimals + 3 : 2
        let secondsText = String(format: "%0\(width).\(decimals)f", rest)
        return hours > 0
            ? "\(hours):" + String(format: "%02d", minutes) + ":" + secondsText
            : "\(minutes):" + secondsText
    }

    /// "2.30 s" for short stretches, "1:05.0" for long ones.
    static func length(_ seconds: Double) -> String {
        seconds < 60 ? String(format: "%.2f s", seconds) : clock(seconds, decimals: 1)
    }
}
