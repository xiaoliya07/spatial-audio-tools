import AppKit
import SwiftUI

enum ADMObjectColors {
    /// Shared with the scene's material cache so crossing either threshold
    /// refreshes an existing object, including yellow-to-red transitions.
    static func rendererLevelBand(_ level: Float) -> Int {
        if ADMMonitorState.visibleSignal(level) == 0 { return 0 }
        if level > pow(10, -6.0 / 20) { return 3 }
        return level > pow(10, -12.0 / 20) ? 2 : 1
    }
    /// Palette selection changes color only; visibility remains level-driven
    /// in the 3D renderer and independent of level in the XY projection.
    static func monitorColor(_ ordinal: Int, rendererRoom: Bool, rainbow: Bool,
                             level: Float, muted: Bool = false, dark: Bool) -> NSColor {
        if muted || (rendererRoom && ADMMonitorState.visibleSignal(level) == 0) {
            // Renderer objects fade over a light room surface. A lighter gray
            // becomes nearly white while its node opacity is releasing, so use
            // a darker neutral that remains visibly gray until it disappears.
            if rendererRoom {
                return NSColor(calibratedWhite: dark ? 0.34 : 0.24, alpha: 1)
            }
            return NSColor(calibratedWhite: dark ? 0.55 : 0.48, alpha: 1)
        }
        if rainbow {
            let tint = color(ordinal, dark: dark)
            return !rendererRoom && !dark ? tint.blended(withFraction: 0.18, of: .white) ?? tint : tint
        }
        if rendererRoom {
            switch rendererLevelBand(level) {
            case 3: return NSColor(calibratedRed: 0.94, green: 0.10, blue: 0.08, alpha: 1)
            case 2: return NSColor(calibratedRed: 0.94, green: 0.79, blue: 0.10, alpha: 1)
            default: return NSColor(calibratedRed: 0.04, green: 0.66, blue: 0.30, alpha: 1)
            }
        }
        return dark ? NSColor(calibratedRed: 0.035, green: 0.52, blue: 1.0, alpha: 1)
                    : NSColor(calibratedRed: 0.36, green: 0.76, blue: 1.0, alpha: 1)
    }

    private static let rainbow: [CGFloat] = [
        0.00, 0.06, 0.10, 0.14, 0.19, 0.26, 0.33, 0.39,
        0.45, 0.50, 0.56, 0.62, 0.69, 0.77, 0.86
    ]

    static func color(_ ordinal: Int, dark: Bool) -> NSColor {
        guard ordinal > 0 else {
            return dark ? NSColor(calibratedRed: 0.08, green: 0.29, blue: 0.50, alpha: 1)
                        : NSColor(calibratedWhite: 0.32, alpha: 1)
        }
        let hue = rainbow[(ordinal - 1) % rainbow.count]
        return NSColor(calibratedHue: hue,
                       saturation: dark ? 0.76 : 0.68, brightness: dark ? 0.84 : 0.70, alpha: 1)
    }
}
