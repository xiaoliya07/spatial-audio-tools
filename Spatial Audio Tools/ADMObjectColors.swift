import AppKit
import SwiftUI

enum ADMObjectColors {
    /// Palette selection changes color only; visibility remains level-driven
    /// in the 3D renderer and independent of level in the XY projection.
    static func monitorColor(_ ordinal: Int, rendererRoom: Bool, rainbow: Bool,
                             level: Float, muted: Bool = false, dark: Bool) -> NSColor {
        if muted || (rendererRoom && ADMMonitorState.visibleSignal(level) == 0) {
            return NSColor(calibratedWhite: dark ? 0.55 : 0.48, alpha: 1)
        }
        if rainbow { return color(ordinal, dark: dark) }
        if rendererRoom {
            return level > pow(10, -12.0 / 20)
                ? NSColor(calibratedRed: 0.94, green: 0.79, blue: 0.10, alpha: 1)
                : NSColor(calibratedRed: 0.04, green: 0.66, blue: 0.30, alpha: 1)
        }
        return dark ? NSColor(calibratedRed: 0.025, green: 0.46, blue: 0.76, alpha: 1)
                    : NSColor(calibratedRed: 0.025, green: 0.49, blue: 0.79, alpha: 1)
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
