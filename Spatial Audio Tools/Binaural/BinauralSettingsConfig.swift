import CoreAudio
import Foundation

typealias VirtualRoomPreset = RoomPreset
extension RoomPreset {
  var settings: VirtualRoomSettings {
    switch self {
    case .near: return .init(enabled: true, area: area, distance: baseDistance, early: 14, late: 4, decay: 0.18)
    case .mix: return .init(enabled: true, area: area, distance: baseDistance, early: 22, late: 8, decay: 0.35)
    case .cinema: return .init(enabled: true, area: area, distance: baseDistance, early: 32, late: 12, decay: 0.55)
    case .live: return .init(enabled: true, area: area, distance: baseDistance, early: 40, late: 17, decay: 0.85)
    case .hall: return .init(enabled: true, area: area, distance: baseDistance, early: 48, late: 22, decay: 2.1)
    }
  }
}

struct VirtualRoomSettings: Codable, Sendable, Equatable {
  var preset: VirtualRoomPreset? { VirtualRoomPreset.allCases.first { $0.settings == self } }
  var title: String { enabled ? preset?.rawValue ?? "自定义" : "已关闭" }
  var enabled = false
  var area: Float = RoomPreset.mix.area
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
  private var savedLocalization: Float?
  var localization: Float {
    get { savedLocalization ?? 0 }
    set { savedLocalization = min(100, max(0, newValue)) }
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
  private var savedMonitor: MonitorMode?
  var monitor: MonitorMode {
    get { savedMonitor ?? .automatic }
    set { savedMonitor = newValue }
  }
  var device: UInt32 = 0
  static let key = "BinauralSettings.v1"
  private var presetVersion: Int?
  private var roomRevision: Int? = 4
  static var musicPath: String { Bundle.main.path(forResource: "Probe-Music", ofType: "sofa") ?? "" }
  static var volumePath: String { Bundle.main.path(forResource: "Probe-Volume75", ofType: "sofa") ?? "" }
  static var fieldPath: String { Bundle.main.path(forResource: "Probe-Music97", ofType: "sofa") ?? "" }
  static var moviePath: String { Bundle.main.path(forResource: "Probe-Movie", ofType: "sofa") ?? "" }
  var profileName: String {
    if sofa.isEmpty { return "未加载" }
    if sofa == Self.musicPath { return "音乐 B+" }
    if !sofa.isEmpty && sofa == Self.volumePath { return "音乐 B+ 空间" }
    if sofa == Self.fieldPath { return "音乐 B+ 97" }
    if sofa == Self.moviePath { return "电影" }
    if sofa == SystemHRTF.path { return "macOS HRTFHQ" }
    if sofa == BinauralDefaults.path { return "内置 KEMAR" }
    return URL(fileURLWithPath: sofa).lastPathComponent
  }
  mutating func selectProfile(_ path: String) {
    guard !path.isEmpty else { return }
    let music = path == Self.musicPath || path == Self.fieldPath || path == Self.volumePath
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
    if (roomRevision ?? 0) < 3 {
      for (preset, oldArea): (VirtualRoomPreset, Float) in [(.near,24),(.mix,40),(.cinema,65),(.live,100),(.hall,180),(.near,16),(.mix,32),(.live,90)] {
        if roomRevision == 2 && [16,32,90].contains(oldArea) { continue }
        var legacyRoom = preset.settings
        legacyRoom.enabled = space.enabled
        legacyRoom.area = oldArea
        if preset == .hall { legacyRoom.decay = 1.65 }
        if space == legacyRoom { space.area = preset.area; space.decay = preset.settings.decay; savedVenue = preset.venue; break }
      }
    }
    if (roomRevision ?? 0) < 4 {
      var oldHall = RoomPreset.hall.settings
      oldHall.enabled = space.enabled
      oldHall.area = 192
      oldHall.decay = 1.65
      if space == oldHall {
        var hall = RoomPreset.hall.settings
        hall.enabled = space.enabled
        space = hall
        savedVenue = .hall
      }
      roomRevision = 4
    }
    let name = URL(fileURLWithPath: sofa).lastPathComponent
    let legacy = presetVersion == nil && name.lowercased() == "kemar.sofa"
      && savedPresence == nil && savedDelay == nil && savedEQ == nil && savedRoom == nil
      && gain == -6 && distance && low && limit && savedHeadroom == nil
    if !Self.musicPath.isEmpty && (legacy || sofa.isEmpty) {
      let retainedSpace = space
      selectProfile(Self.musicPath)
      space = retainedSpace
    } else if name == "Probe-Volume75.sofa" && !Self.volumePath.isEmpty && sofa.contains(".app/Contents/Resources/") {
      sofa = Self.volumePath
    } else if name == "Probe-Music97.sofa" && !Self.fieldPath.isEmpty && sofa.contains(".app/Contents/Resources/") {
      sofa = Self.fieldPath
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
    let upgrading = (c.roomRevision ?? 0) < 4
    c.migrate()
    if upgrading { c.save() }
    return c
  }
  func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
  var controls: BRControls {
    let dimensions = venue.preset?.dimensions(space.area) ?? .zero
    return BRControls(
      gain: gain <= -80 ? 0 : powf(10, gain / 20), wet: wet, yaw: yaw, pitch: pitch,
      low: low ? 1 : 0, distance: distance ? 1 : 0, limit: limit ? 1 : 0,
      equalize: diffuseEQ && sofa != SystemHRTF.path ? 1 : 0, trimDB: -headroom, clarity: clarity ? 1 : 0, room: space.enabled ? 0 : roomPercent / 100,
      lfeDelayMS: lfeDelayMS, presenceDB: presenceDB,
      area: space.area, listeningDistance: space.distance,
      earlyMix: space.enabled ? space.early / 100 : 0,
      lateMix: space.enabled ? space.late / 100 : 0, rt60: space.decay, roomEnabled: space.enabled ? 1 : 0,
      roomWidth: dimensions.x, roomDepth: dimensions.z, roomHeight: dimensions.y, earHeight: venue.preset?.ear ?? 1.2, speakers: 0, localization: localization / 100)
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

enum MonitorMode: String, CaseIterable, Codable, Sendable {
  case automatic = "自动", headphones = "耳机", speakers = "内置扬声器"
}

struct MonitorRoute {
  private var checked = ContinuousClock.now
  private var lastDevice: UInt32?
  private var builtIn = false

  static func usesSpeakers(_ device: UInt32) -> Bool {
    func read(_ id: UInt32, _ selector: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> UInt32? {
      var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
      var value: UInt32 = 0, bytes: UInt32 = 4
      guard AudioObjectGetPropertyData(id, &address, 0, nil, &bytes, &value) == 0 else { return nil }
      return value
    }
    let id = device == 0 ? read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) : device
    guard let id, read(id,kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn else { return false }
    if let port = read(id,kAudioDevicePropertyDataSource,kAudioDevicePropertyScopeOutput) {
      return port == 0x6973706b // ispk, internal speakers
    }
    var key = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyDeviceUID,mScope:kAudioObjectPropertyScopeGlobal,mElement:0)
    var uid: Unmanaged<CFString>?
    var bytes = UInt32(MemoryLayout.size(ofValue:uid))
    guard AudioObjectGetPropertyData(id,&key,0,nil,&bytes,&uid) == 0, let uid else { return false }
    return (uid.takeRetainedValue() as String) == "BuiltInSpeakerDevice"
  }

  mutating func resolve(_ config:BinauralSettingsConfig) -> Bool {
    switch config.monitor {
    case .headphones: return false
    case .speakers: return true
    case .automatic:
      if lastDevice != config.device || checked.duration(to:.now) >= .milliseconds(250) {
        lastDevice = config.device
        checked = .now
        builtIn = Self.usesSpeakers(config.device)
      }
      return builtIn
    }
  }
}
