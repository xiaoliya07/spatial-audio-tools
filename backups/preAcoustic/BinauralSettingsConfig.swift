import CoreAudio
import Foundation

enum VirtualRoomPreset: String, CaseIterable, Sendable {
  case near = "近场录音棚", mix = "混音棚", cinema = "私人影院", live = "Live House", hall = "音乐厅"

  var venue: VirtualListeningScene.Venue {
    switch self {
    case .near: return .near
    case .mix: return .mix
    case .cinema: return .cinema
    case .live: return .live
    case .hall: return .hall
    }
  }
  var settings: VirtualRoomSettings {
    switch self {
    case .near: return .init(enabled: true, area: 24, distance: 0.9, early: 14, late: 4, decay: 0.18)
    case .mix: return .init(enabled: true, area: 40, distance: 1.6, early: 22, late: 8, decay: 0.35)
    case .cinema: return .init(enabled: true, area: 65, distance: 2.8, early: 32, late: 12, decay: 0.55)
    case .live: return .init(enabled: true, area: 100, distance: 3.2, early: 40, late: 17, decay: 0.85)
    case .hall: return .init(enabled: true, area: 180, distance: 4.5, early: 48, late: 22, decay: 1.65)
    }
  }
}

struct VirtualRoomSettings: Codable, Sendable, Equatable {
  var preset: VirtualRoomPreset? { VirtualRoomPreset.allCases.first { $0.settings == self } }
  var title: String { enabled ? preset?.rawValue ?? "自定义" : "已关闭" }
  var enabled = false
  var area: Float = 40
  var distance: Float = 1.6
  var early: Float = 22
  var late: Float = 8
  var decay: Float = 0.35
}

struct BinauralSettingsConfig: Codable, Sendable {
  var sofa = "", history: [String] = []
  var gain: Float = -6, wet: Float = 1, yaw: Float = 0, pitch: Float = 0
  var low = true, distance = true, limit = true
  // Optional storage keeps previously saved configurations decodable.
  private var savedSpace: VirtualRoomSettings?
  private var savedVenue: VirtualListeningScene.Venue?
  var venue: VirtualListeningScene.Venue { space.preset?.venue ?? savedVenue ?? .home }
  var space: VirtualRoomSettings {
    get { savedSpace ?? VirtualRoomSettings() }
    set {
      savedVenue = newValue.preset?.venue ?? venue
      savedSpace = newValue
    }
  }
  private var savedPresence: Float?
  var presenceDB: Float {
    get { savedPresence ?? 0 }
    set { savedPresence = min(1.5, max(0, newValue)) }
  }
  private var savedDelay: Float?
  var lfeDelayMS: Float {
    get { savedDelay ?? 0 }
    set { savedDelay = min(10, max(0, newValue)) }
  }
  private var savedRoom: Float?
  var roomPercent: Float {
    get { savedRoom ?? 0 }
    set { savedRoom = newValue }
  }
  private var savedClarity: Bool?
  var clarity: Bool {
    get { savedClarity ?? true }
    set { savedClarity = newValue }
  }
  private var savedEQ: Bool?
  private var savedHeadroom: Float?
  var diffuseEQ: Bool {
    get { savedEQ ?? true }
    set { savedEQ = newValue }
  }
  var headroom: Float {
    get { savedHeadroom ?? 6 }
    set { savedHeadroom = newValue }
  }
  var buffer = 1024, order = 0
  var device: UInt32 = 0
  static let key = "BinauralSettings.v1"
  private var presetVersion: Int?
  private var roomRevision: Int? = 2
  static var musicPath: String { Bundle.main.path(forResource: "Probe-Music", ofType: "sofa") ?? "" }
  static var moviePath: String { Bundle.main.path(forResource: "Probe-Movie", ofType: "sofa") ?? "" }
  var profileName: String {
    if sofa.isEmpty { return "未加载" }
    if sofa == Self.musicPath { return "音乐 B+" }
    if sofa == Self.moviePath { return "电影" }
    if sofa == SystemHRTF.path { return "macOS HRTFHQ" }
    if sofa == BinauralDefaults.path { return "内置 KEMAR" }
    return URL(fileURLWithPath: sofa).lastPathComponent
  }
  mutating func selectProfile(_ path: String) {
    guard !path.isEmpty else { return }
    let music = path == Self.musicPath
    let measured = music || path == Self.moviePath
    if measured || path == BinauralDefaults.path || path == SystemHRTF.path {
      gain = music ? 4.8 : -6
      lfeDelayMS = music ? 4.2 : 0
      presenceDB = music ? 1 : 0
      diffuseEQ = path == BinauralDefaults.path
      clarity = diffuseEQ
      distance = diffuseEQ
      low = true
      roomPercent = 0
      space.enabled = false
      wet = 1
      headroom = 6
      limit = true
    }
    sofa = path
    presetVersion = 1
  }
  mutating func migrate() {
    if roomRevision == nil {
      for (preset, oldArea): (VirtualRoomPreset, Float) in [(.near,16),(.mix,32),(.live,90)] {
        var legacyRoom = preset.settings
        legacyRoom.enabled = space.enabled
        legacyRoom.area = oldArea
        if space == legacyRoom { space.area = preset.settings.area }
      }
      roomRevision = 2
    }
    let name = URL(fileURLWithPath: sofa).lastPathComponent
    let legacy = presetVersion == nil && name.lowercased() == "kemar.sofa"
      && savedPresence == nil && savedDelay == nil && savedEQ == nil && savedRoom == nil
      && gain == -6 && distance && low && limit && savedHeadroom == nil
    if !Self.musicPath.isEmpty && (legacy || sofa.isEmpty) {
      selectProfile(Self.musicPath)
    } else if name == "Probe-Music.sofa" && !Self.musicPath.isEmpty && sofa.contains(".app/Contents/Resources/") {
      sofa = Self.musicPath
    } else if name == "Probe-Movie.sofa" && !Self.moviePath.isEmpty && sofa.contains(".app/Contents/Resources/") {
      sofa = Self.moviePath
    }
    presetVersion = 1
  }
  static func restore() -> Self {
    guard let data = UserDefaults.standard.data(forKey: key),
      var c = try? JSONDecoder().decode(Self.self, from: data)
    else {
      var initial = Self()
      initial.migrate()
      return initial
    }
    let upgrading = c.roomRevision == nil
    c.migrate()
    if upgrading { c.save() }
    return c
  }
  func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
  var controls: BRControls {
    BRControls(
      gain: gain <= -80 ? 0 : powf(10, gain / 20), wet: wet, yaw: yaw, pitch: pitch,
      low: low ? 1 : 0, distance: distance ? 1 : 0, limit: limit ? 1 : 0,
      equalize: diffuseEQ && sofa != SystemHRTF.path ? 1 : 0, trimDB: -headroom, clarity: clarity ? 1 : 0, room: space.enabled ? 0 : roomPercent / 100,
      lfeDelayMS: lfeDelayMS, presenceDB: presenceDB,
      area: space.area, listeningDistance: space.distance,
      earlyMix: space.enabled ? space.early / 100 : 0,
      lateMix: space.enabled ? space.late / 100 : 0, rt60: space.decay, roomEnabled: space.enabled ? 1 : 0)
  }
}

struct BinauralDevice: Identifiable {
  let id: AudioDeviceID, name: String
  static func outputs() -> [Self] {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0
    )
    var bytes: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &bytes) == 0, bytes > 0 else {
      return []
    }
    var ids = [AudioDeviceID](repeating: 0, count: Int(bytes) / 4)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &bytes, &ids) == 0 else { return [] }
    return ids.compactMap { id in
      var streams = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput, mElement: 0
      )
      guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == 0, bytes > 0 else {
        return nil
      }
      var label = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
      var name: Unmanaged<CFString>?
      bytes = UInt32(MemoryLayout.size(ofValue: name))
      guard AudioObjectGetPropertyData(id, &label, 0, nil, &bytes, &name) == 0, let name else {
        return nil
      }
      return Self(id: id, name: name.takeRetainedValue() as String)
    }
  }
}

enum BinauralDefaults {
  static let path = Bundle.main.path(forResource: "KEMAR", ofType: "sofa") ?? ""
  private static let lock = NSLock()
  nonisolated(unsafe) private static var value = BinauralSettingsConfig.restore()
  static func update(_ config: BinauralSettingsConfig) { lock.withLock { value = config } }
  static var current: BinauralSettingsConfig { lock.withLock { value } }
}
