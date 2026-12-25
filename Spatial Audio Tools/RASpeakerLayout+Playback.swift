import Foundation

enum RASpeakerMatrix {
    static func objectRoomPosition(_ object: ADMObjectPosition) -> ADMObjectPosition {
        let scale = max(1, sqrt(object.x*object.x + object.y*object.y + object.z*object.z))
        return ADMObjectPosition(id: object.id, name: object.name,
            x: object.x/scale, y: object.y/scale, z: (1 + object.z/scale)/2,
            level: object.level, signalLevel: object.signalLevel, visibility: object.visibility,
            ordinal: object.ordinal, bedMuted: object.bedMuted, roomHeightIsAbsolute: true)
    }

    /// Preserve azimuth on the square perimeter and map the three CICP
    /// elevation bands to floor / listener / ceiling. This is display-only.
    static func position(_ speaker: ADMObjectPosition) -> ADMObjectPosition {
        let x = speaker.x / 0.92, y = speaker.y / 0.92
        let extent = max(abs(x), abs(y))
        let elevation = speaker.z - 0.2
        var result = ADMObjectPosition(id: speaker.id, name: speaker.name,
            x: extent > 0.0001 ? x / extent : 0,
            y: extent > 0.0001 ? y / extent : 0,
            z: elevation > 0.0001 ? 1 : elevation < -0.0001 ? 0 : 0.5,
            level: speaker.level, signalLevel: speaker.signalLevel,
            visibility: speaker.visibility, ordinal: speaker.ordinal, bedMuted: speaker.bedMuted)
        result.roomHeightIsAbsolute = true
        return result
    }
}

extension RASpeakerLayout {
    var vividPlaybackLayout: RenderLayout {
        let order = channelLabels.joined(separator: ", ")
        return RenderLayout.supported.first { $0.name == title && $0.channelOrder == order }
            ?? RenderLayout(name: title, channels: channelLabels.count, channelOrder: order, hasStandardWaveMask: false)
    }

    var playbackLayout: RenderLayout {
        RenderLayout(name: "CICP \(cicp) · \(title)", channels: channelLabels.count,
                     channelOrder: playbackNames.joined(separator: ", "), hasStandardWaveMask: false)
    }

    var playbackNames: [String] {
        channelLabels.map { label in
            if label.hasPrefix("LFE") { return label }
            if label.hasSuffix("L") || label.contains("FL") || label.contains("BL") || label.hasPrefix("SiL") { return "L_" + label }
            if label.hasSuffix("R") || label.contains("FR") || label.contains("BR") || label.hasPrefix("SiR") { return "R_" + label }
            return "C_" + label
        }
    }

    // Exact azimuth/elevation pairs from libmpegh's CICP geometry ROM, reordered
    // only for the existing user-facing 22.2 channel order. Not object metadata.
    var speakerPositions: [ADMObjectPosition] {
        let coordinates = Self.geometry[cicp] ?? []
        return channelLabels.enumerated().compactMap { index, name in
            guard !name.hasPrefix("LFE"), coordinates.indices.contains(index) else { return nil }
            let azimuth = coordinates[index].x * .pi / 180
            let elevation = coordinates[index].y * .pi / 180
            return ADMObjectPosition(id: "CICP\(cicp).\(index)", name: name,
                x: -sin(azimuth) * cos(elevation) * 0.92,
                y: cos(azimuth) * cos(elevation) * 0.92,
                z: 0.2 + sin(elevation) * 0.72, ordinal: index + 1)
        }
    }

    private static let geometry: [Int: [SIMD2<Double>]] = [
        1: [.init(0, 0)],
        2: [.init(30, 0), .init(-30, 0)],
        3: [.init(30, 0), .init(-30, 0), .init(0, 0)],
        4: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(180, 0)],
        5: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(110, 0), .init(-110, 0)],
        6: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0)],
        7: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(60, 0), .init(-60, 0)],
        9: [.init(30, 0), .init(-30, 0), .init(180, 0)],
        10: [.init(30, 0), .init(-30, 0), .init(110, 0), .init(-110, 0)],
        11: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(180, 0)],
        12: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(135, 0), .init(-135, 0)],
        13: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(45, -15), .init(135, 0), .init(-135, 0), .init(60, 0), .init(-60, 0), .init(180, 0), .init(-45, -15), .init(90, 0), .init(-90, 0), .init(45, 35), .init(-45, 35), .init(0, 35), .init(0, 90), .init(135, 35), .init(-135, 35), .init(90, 35), .init(-90, 35), .init(180, 35), .init(0, -15), .init(45, -15), .init(-45, -15)],
        14: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(30, 35), .init(-30, 35)],
        15: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(45, -15), .init(135, 0), .init(-135, 0), .init(-45, -15), .init(90, 0), .init(-90, 0), .init(45, 35), .init(-45, 35), .init(180, 35)],
        16: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(30, 35), .init(-30, 35), .init(110, 35), .init(-110, 35)],
        17: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(30, 35), .init(-30, 35), .init(0, 35), .init(110, 35), .init(-110, 35), .init(0, 90)],
        18: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(110, 0), .init(-110, 0), .init(150, 0), .init(-150, 0), .init(30, 35), .init(-30, 35), .init(0, 35), .init(110, 35), .init(-110, 35), .init(0, 90)],
        19: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(135, 0), .init(-135, 0), .init(90, 0), .init(-90, 0), .init(30, 35), .init(-30, 35), .init(135, 35), .init(-135, 35)],
        20: [.init(30, 0), .init(-30, 0), .init(0, 0), .init(0, 0), .init(135, 0), .init(-135, 0), .init(90, 0), .init(-90, 0), .init(45, 35), .init(-45, 35), .init(135, 35), .init(-135, 35), .init(60, 0), .init(-60, 0)],
    ]
}

// The coordinates match the admitted Audio Vivid output speakers.
extension RenderLayout {
    var vividSpeakerPositions: [ADMObjectPosition] {
        // AV3A geometry comes from the decoder's layout; its displayed labels
        // follow the render target without changing PCM indices or positions.
        speakerPositions(displayNames: exportChannelNames)
    }

    var sourceSpeakerPositions: [ADMObjectPosition] {
        speakerPositions(displayNames: nil)
    }

    private func speakerPositions(displayNames: [String]?) -> [ADMObjectPosition] {
        let angles: [String: SIMD2<Double>] = [
            "L": .init(-30, 0), "R": .init(30, 0), "C": .init(0, 0),
            "Ls": .init(-110, 0), "Rs": .init(110, 0), "Lrs": .init(-150, 0), "Rrs": .init(150, 0),
            "Lw": .init(-60, 0), "Rw": .init(60, 0), "Cs": .init(180, 0),
            "Ltf": .init(-30, 35), "Rtf": .init(30, 35), "Ltm": .init(-90, 45), "Rtm": .init(90, 45),
            "Ltr": .init(-135, 35), "Rtr": .init(135, 35), "Ts": .init(0, 90),
            "Lc": .init(-15, 0), "Rc": .init(15, 0), "Ctf": .init(0, 35), "Ctr": .init(180, 35),
            "Lbf": .init(-30, -30), "Rbf": .init(30, -30), "Cbf": .init(0, -30),
            "Lss": .init(-90, 0), "Rss": .init(90, 0), "Lsd": .init(-90, 0), "Rsd": .init(90, 0),
            "Lts": .init(-90, 60), "Rts": .init(90, 60), "Ldm": .init(-30, 0), "Rdm": .init(30, 0)
        ]
        return channelOrder.components(separatedBy: ", ").enumerated().compactMap { index, name in
            guard let angle = angles[name] else { return nil }
            let az = angle.x * .pi / 180, el = angle.y * .pi / 180
            return ADMObjectPosition(id: "Speaker.\(index)", name: displayNames?[index] ?? name, x: sin(az) * cos(el) * 0.92,
                y: cos(az) * cos(el) * 0.92, z: 0.2 + sin(el) * 0.72, ordinal: index + 1)
        }
    }
}
