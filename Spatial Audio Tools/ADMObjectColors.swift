import AppKit
import SwiftUI

enum ADMObjectColors {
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
