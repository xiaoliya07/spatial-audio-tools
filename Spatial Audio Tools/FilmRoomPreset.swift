import AVFAudio

@_silgen_name("SATSetFilmRoom")
func setSystemFilmRoom(_ room: Int32)

@_silgen_name("SATFilmRoomResult")
func systemFilmRoomResult() -> Int32

enum FilmRoomResult: Int32 {
    case pending, speakerOutput, systemDefault, applied, failed

    var label: String {
        switch self {
        case .pending: "等待系统混音器确认"
        case .speakerOutput: "当前输出不适用 · 房间未应用"
        case .systemDefault: "使用系统默认设置"
        case .applied: "混音器已确认房间参数"
        case .failed: "房间参数应用失败"
        }
    }
}

enum FilmRoomPreset: String, CaseIterable {
    case systemDefault, smallRoom, mediumRoom, largeRoom, largeRoom2
    case mediumHall, mediumHall2, mediumHall3, largeHall, largeHall2
    case mediumChamber, largeChamber, cathedral, plate, outdoorGeneral

    static var available: [Self] {
        if #available(macOS 27, *) { return allCases }
        return allCases.filter { $0 != .outdoorGeneral }
    }

    var roomID: Int32 {
        let preset: AVAudioUnitReverbPreset
        switch self {
        case .systemDefault: return -1
        case .smallRoom: preset = .smallRoom
        case .mediumRoom: preset = .mediumRoom
        case .largeRoom: preset = .largeRoom
        case .largeRoom2: preset = .largeRoom2
        case .mediumHall: preset = .mediumHall
        case .mediumHall2: preset = .mediumHall2
        case .mediumHall3: preset = .mediumHall3
        case .largeHall: preset = .largeHall
        case .largeHall2: preset = .largeHall2
        case .mediumChamber: preset = .mediumChamber
        case .largeChamber: preset = .largeChamber
        case .cathedral: preset = .cathedral
        case .plate: preset = .plate
        case .outdoorGeneral:
            if #available(macOS 27, *) { preset = .outdoorGeneral } else { return -1 }
        }
        return Int32(preset.rawValue)
    }
}
