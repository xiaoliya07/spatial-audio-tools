import SwiftUI
import UniformTypeIdentifiers

enum SettingsCategory: String, CaseIterable {
  case general = "通用"
  case monitor = "监听"
  case binaural = "双耳渲染"
  case room = "虚拟房间"
  case tone = "音色与低频"
  case export = "录制与导出"
}

struct BinauralSettingsView: View {
  @ObservedObject var controller: BinauralAudioController
  let category: SettingsCategory
  @ObservedObject private var tracking = HeadphoneTracking.shared
  @ObservedObject private var capture = MonitorRecorder.shared
  @State private var devices: [BinauralDevice] = []
  private func choose(_ types: [String], _ action: (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
    panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url { action(url) }
  }
  private func slider(
    _ title: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, _ unit: String,
    precision: Int = 1
  ) -> some View {
    LabeledContent(title) {
      Slider(value: value, in: range).labelsHidden().accessibilityLabel(title)
      Text(
        value.wrappedValue <= -80 && unit == " dB"
          ? "−∞ dB" : String(format: "%.*f", precision, value.wrappedValue) + unit
      )
      .monospacedDigit().frame(width: 91, alignment: .trailing)
    }
  }
  private func roomValue(_ key: WritableKeyPath<VirtualRoomSettings, Float>, _ scale: Float = 10)
    -> Binding<Float>
  {
    Binding(
      get: { controller.config.space[keyPath: key] },
      set: {
        controller.config.space[keyPath: key] = ($0 * scale).rounded() / scale
      })
  }
  private func setBass(_ gain: Float, _ delay: Float) {
    var c = controller.config
    c.gain = gain
    c.low = true
    c.lfeDelayMS = delay
    controller.config = c
  }

  var body: some View {
    Group {
      if !controller.message.isEmpty {
        Text(controller.message).foregroundStyle(.orange)
      }
      switch category {
      case .general: EmptyView()
      case .monitor: monitoring
      case .binaural: response
      case .room: room
      case .tone: tone
      case .export: recording
      }
    }
  }

  @ViewBuilder private var monitoring: some View {
    Section("输出设备") {
      Text("杜比全景声直通由系统播放，以下设置用于双耳渲染。").font(.caption).foregroundStyle(.secondary)
      Picker("CoreAudio 设备", selection: $controller.config.device) {
        Text("系统默认").tag(UInt32(0))
        ForEach(devices) { Text($0.name).tag($0.id) }
      }
      Picker("监听模式", selection: $controller.config.monitor) {
        ForEach(MonitorMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented)
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        let mode = controller.config.monitor
        let speakers =
          mode == .speakers
          || (mode == .automatic && MonitorRoute.usesSpeakers(controller.config.device))
        Text(
          speakers ? "当前使用扬声器立体声，保留对象声像与虚拟房间。耳机响应仅用于双耳导出。" : "当前使用耳机双耳渲染。自动模式会在 Mac 内置扬声器上切换为立体声。"
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Picker("预缓冲帧数", selection: $controller.config.buffer) {
        ForEach([512, 1024, 2048], id: \.self) { Text(String($0)) }
      }.pickerStyle(.segmented)
    }
    .onAppear { devices = BinauralDevice.outputs() }
    Section("头部追踪") {
      Toggle("耳机头部追踪", isOn: Binding(get: { tracking.enabled }, set: { tracking.setEnabled($0) }))
      HStack {
        if tracking.enabled {
          TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let mode = controller.config.monitor
            let speakers =
              mode == .speakers
              || (mode == .automatic && MonitorRoute.usesSpeakers(controller.config.device))
            HStack {
              Text(HeadPose.live.sensorStatus(at: now, speakers: speakers))
                .monospacedDigit().foregroundStyle(.secondary)
              Spacer()
              Button("设为正前方") { HeadPose.live.reset() }
                .disabled(speakers || HeadPose.live.current(at: now) == nil)
            }
          }
        } else {
          Text(tracking.status).foregroundStyle(.secondary)
        }
      }
      Text("追踪仅用于 App 双耳监听。直通时请在系统控制中心设置头部跟踪。")
        .font(.caption).foregroundStyle(.secondary)
    }
    Section("输出保护") {
      slider("输出余量", $controller.config.headroom, 0...18, " dB")
      if !controller.config.sofa.isEmpty
        && controller.config.sofa == BinauralSettingsConfig.volumePath
      {
        HStack {
          Button("参考电平 · 0 dB 余量") {
            var settings = controller.config
            settings.limit = true
            settings.headroom = 0
            controller.config = settings
          }
          Button("恢复 6 dB 余量") { controller.config.headroom = 6 }
        }
        Text("参考电平会提高音量并开启限幅。请先调低设备音量。")
          .font(.caption).foregroundStyle(.secondary)
      }
      Toggle("双声道联动限幅", isOn: $controller.config.limit)
      Text("余量越大，输入限幅器的电平越低。")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    Section("信号监测") {
      DisclosureGroup("双耳相位表") {
        BinauralScope(active: true).frame(height: 210)
      }
    }
  }

  @ViewBuilder private var response: some View {
    Section("耳机响应") {
      LabeledContent("当前响应") {
        Menu(controller.config.profileName) {
          Button("音乐 B+") {
            controller.loadSOFA(BinauralSettingsConfig.musicPath, applyPreset: true)
          }
          Button("B+ 97") {
            controller.loadSOFA(BinauralSettingsConfig.fieldPath, applyPreset: true)
          }
          .help("97 个实测对象方向 · 耳机与双耳导出")
          Button("B+ 空间") {
            controller.loadSOFA(BinauralSettingsConfig.volumePath, applyPreset: true)
          }
          .help("75 个实测位置 · 根据对象的 XYZ 坐标进行三维插值")
          Divider()
          Button("电影") { controller.loadSOFA(BinauralSettingsConfig.moviePath, applyPreset: true) }
          Button("KEMAR") { controller.loadSOFA(BinauralDefaults.path, applyPreset: true) }
          Button("macOS HRTFHQ") { controller.loadSOFA(SystemHRTF.path, applyPreset: true) }
        }.lineLimit(1).frame(maxWidth: 245).help(controller.config.profileName)
      }
      Text("点选内置预设会重置音色和低频设置。音乐预设的 LFE 为 +4.8 dB，请先调低音量。")
        .font(.caption).foregroundStyle(.secondary)
    }
    Section("响应文件") {
      HStack {
        Button("选择 SOFA") { choose(["sofa"]) { controller.loadSOFA($0.path) } }
        Text(URL(fileURLWithPath: controller.config.sofa).lastPathComponent)
          .lineLimit(1).help(controller.config.sofa)
        Spacer()
        Menu("历史记录") {
          ForEach(controller.config.history, id: \.self) { path in
            Button(path == SystemHRTF.path ? "macOS HRTFHQ" : path) { controller.loadSOFA(path) }
          }
        }.fixedSize()
      }
      if controller.config.sofa == SystemHRTF.path {
        Text("由本机系统生成耳机响应，自动旁路扩散场均衡和清晰度补偿。")
          .font(.caption).foregroundStyle(.secondary)
      }
      if let info = controller.info {
        Text(
          "\(info.rate) Hz · \(info.points) 个测量点 · \(info.taps) 点 · \(info.taps>4096 ? "长脉冲，可能为 BRIR":"短脉冲，可能为 HRIR")"
        ).foregroundStyle(.secondary)
        if info.taps > 4096 { slider("后期混响比例", $controller.config.wet, 0...1, "") }
      }
    }
    Section("空间定位") {
      if !controller.config.sofa.isEmpty
        && controller.config.sofa == BinauralSettingsConfig.volumePath
      {
        slider("耳机定位增强", $controller.config.localization, 0...100, "%", precision: 0)
        HStack {
          Button("原版") { controller.config.localization = 0 }
          Button("清晰定位") { controller.config.localization = 65 }
        }
        Text("按对象位置调整耳间时差、前方早期反射和后方频谱，仅用于 B+ 空间耳机监听和双耳导出。")
          .font(.caption).foregroundStyle(.secondary)
      }
      slider("偏航角", $controller.config.yaw, -180...180, "°")
      slider("俯仰角", $controller.config.pitch, -45...45, "°")
      Toggle("近场低频补偿与远场高频衰减", isOn: $controller.config.distance)
    }
    Section("输入映射") {
      Picker("未标记的 16 声道顺序", selection: $controller.config.order) {
        Text("侧环绕 / 后环绕 / 宽声道").tag(0)
        Text("后环绕 / 侧环绕 / 宽声道").tag(1)
        Text("后环绕 / 宽声道 / 侧环绕").tag(2)
      }
    }
  }

  @ViewBuilder private var room: some View {
    Section("听音室预览") {
      ListeningRoomView(active: true).frame(height: 310)
    }
    Section("房间声学") {
      if let info = controller.info, info.taps > 4096 {
        Text("当前长脉冲使用文件自身的房间尾音，已自动停用额外反射。")
      } else {
        Toggle("启用虚拟房间", isOn: $controller.config.space.enabled)
        LabeledContent("空间预设") {
          Menu(controller.config.space.title) {
            ForEach(VirtualRoomPreset.allCases, id: \.self) { preset in
              Button(preset.rawValue) { controller.config.space = preset.settings }
            }
            Divider()
            Button("恢复原始 B+") {
              controller.loadSOFA(BinauralSettingsConfig.musicPath, applyPreset: true)
            }
          }.fixedSize()
        }
        if controller.config.space.enabled {
          let room = controller.config.space
          LabeledContent(
            room.title,
            value: String(
              format: "参考距离 %.2f m",
              VirtualListeningScene.scaledDistance(area: room.area, metres: room.distance)))
          slider(
            "房间面积", roomValue(\.area, 100), 10...(controller.config.venue == .hall ? 1500 : 200),
            " m²", precision: 2)
          slider("基准听音距离", roomValue(\.distance), 0.5...5, " m")
          slider("早期反射", roomValue(\.early), 0...100, "%")
          slider("后期混响", roomValue(\.late), 0...30, "%")
          slider("混响时间 RT60", roomValue(\.decay, 100), 0.1...3, " s", precision: 2)
          Text("以 32 m² 为基准，面积翻四倍时参考距离翻倍。对象越过听者到墙面的一半距离后，向外移动逐渐放缓，至少留出四分之一的空间。")
            .font(.caption).foregroundStyle(.secondary)
        } else if controller.info != nil {
          slider("短房间反射", $controller.config.roomPercent, 0...20, "%")
        }
      }
    }
  }

  @ViewBuilder private var tone: some View {
    Section("均衡与清晰度") {
      Toggle("扩散场均衡", isOn: $controller.config.diffuseEQ)
        .disabled(controller.config.sofa == SystemHRTF.path)
      Toggle("高频清晰度补偿", isOn: $controller.config.clarity)
        .disabled(!controller.config.diffuseEQ || controller.config.sofa == SystemHRTF.path)
      slider("中央明亮度 · 6.8 kHz", $controller.config.presenceDB, 0...1.5, " dB")
      Text("仅提升左右共有的声音。0 dB 保留原声，建议从 +1 dB 试听。")
        .font(.caption).foregroundStyle(.secondary)
    }
    Section("低频效果声道 · LFE") {
      slider("LFE 增益", $controller.config.gain, -80...6, " dB")
      slider("LFE 延时", $controller.config.lfeDelayMS, 0...10, " ms")
      HStack {
        Button("实测低频 · Spicy") { setBass(4.8, 4.2) }
        Button("恢复低频默认值") { setBass(-6, 0) }
      }
      Text("实测值针对 Probe-Music，增益提高 10.8 dB。试听前请调低音量。")
        .font(.caption).foregroundStyle(.secondary)
      Toggle("LFE 低通 · 120 Hz", isOn: $controller.config.low)
    }
  }

  @ViewBuilder private var recording: some View {
    Section("实时监听录制") {
      HStack {
        Button(capture.running ? "停止并保存" : "录制实时渲染…") {
          if capture.running {
            capture.stop()
          } else {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.wav]
            panel.nameFieldStringValue = "Spatial Monitor.wav"
            if panel.runModal() == .OK, let url = panel.url { capture.start(url) }
          }
        }.disabled(capture.finishing)
        Text(capture.status).monospacedDigit().foregroundStyle(.secondary)
      }
      Text("保存本 App 实际送出的监听信号，包含转头和房间变化。暂停时跳过空白，直通不录制。退出前请停止并保存。")
        .font(.caption).foregroundStyle(.secondary)
    }
    Section("离线导出") {
      Button("从 E-AC-3 JOC 导出双耳 WAV…") {
        choose(["ec3", "eac3", "mp4", "m4a", "mov"]) { input in
          let panel = NSSavePanel()
          panel.allowedContentTypes = [.wav]
          panel.nameFieldStringValue =
            input.deletingPathExtension().lastPathComponent + " - Binaural.wav"
          if panel.runModal() == .OK, let url = panel.url { controller.exportJOC(input, to: url) }
        }
      }.disabled(controller.exporting)
      Text("使用当前响应和固定头向重建。优先选择首条标记为 Atmos 的 E-AC-3 音轨，未标记时尝试首条 E-AC-3。需要临时磁盘空间。")
        .font(.caption).foregroundStyle(.secondary)
    }
  }
}
