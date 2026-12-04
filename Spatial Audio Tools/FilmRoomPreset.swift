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

    var displayName: String {
        switch self {
        case .systemDefault: "系统默认"
        case .smallRoom: "小房间"
        case .mediumRoom: "中型房间"
        case .largeRoom: "大房间"
        case .largeRoom2: "大房间二"
        case .mediumHall: "中型大厅"
        case .mediumHall2: "中型大厅二"
        case .mediumHall3: "中型大厅三"
        case .largeHall: "大型大厅"
        case .largeHall2: "大型大厅二"
        case .mediumChamber: "中型混响室"
        case .largeChamber: "大型混响室"
        case .cathedral: "大教堂"
        case .plate: "板式混响"
        case .outdoorGeneral: "户外通用"
        }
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
