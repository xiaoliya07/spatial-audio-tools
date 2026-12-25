import SwiftUI

import os
import simd


enum RoomFeed {
  struct Frame: Sendable {
    var config: BinauralSettingsConfig?
    var allowed = true
    var peaks = SIMD2<Float>.zero
    var samples: [SIMD4<Float>] = []
    var time = ContinuousClock.now
  }
  private static let buffer = OSAllocatedUnfairLock(initialState: Frame())
  static func publish(_ points: [BRPoint], _ levels: [Float], _ energy: BRRoomLevels, _ allowed: Bool, config: BinauralSettingsConfig) {
    buffer.withLockIfAvailable { frame in
      if frame.samples.count != points.count {
        frame.samples = Array(repeating: .zero, count: points.count)
      }
      for i in points.indices {
        let p = points[i]
        let peak = p.lfe == 0 ? max(levels[i], frame.samples[i].w * 0.91) : 0
        frame.samples[i] = SIMD4(p.x,p.y,p.z,peak)
      }
      frame.config = config
      frame.allowed = allowed
      frame.peaks = SIMD2(energy.early,energy.late)
      frame.time = .now
    }
  }
  static func read() -> Frame { buffer.withLock { $0 } }
}

import SceneKit

private struct OrbitRoomSurface: NSViewRepresentable {
    let model: VirtualListeningScene
    func makeNSView(context:Context) -> OrbitRoomHost {
        let view = OrbitRoomHost(frame:.zero,options:nil)
        view.model = model
        view.antialiasingMode = .multisampling4X
        view.setAccessibilityLabel("三维听音室，拖动旋转，滚轮或双指捏合缩放")
        return view
    }
    func updateNSView(_ view:OrbitRoomHost,context:Context) {}
}

struct ListeningRoomView: View {
    let active: Bool
    @StateObject private var model = VirtualListeningScene()
    @State private var demo = false
    @State private var grid = false
    @State private var reflections = true
    @State private var peaks = SIMD2<Float>.zero
    @State private var caption = ""
    private func meter(_ text:String,_ level:Float) -> some View {
        HStack(spacing:4) {
            Text(text)
            Capsule().fill(.white.opacity(0.2)).frame(width:54,height:4)
                .overlay(alignment:.leading) {
                    Capsule().fill(Color.cyan).frame(width:54*CGFloat(min(1,max(0,1+log10(max(0.0001,level))/4))),height:4)
                }
        }
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack(alignment:.topTrailing) {
                OrbitRoomSurface(model:model)
                    .onChange(of: scheme,initial:true) { model.applyTheme(isDarkMode:scheme == .dark) }
                    .onChange(of:grid,initial:true) {
                        model.showReference(grid:grid)
                    }
                    .task(id:[active,demo,reduced,reflections]) {
                        guard active else { return }
                        let start = ContinuousClock.now
                        var slots = [Int:Int]()
                        while !Task.isCancelled {
                            let frame = RoomFeed.read()
                            let live = frame.config != nil && frame.time.duration(to:.now) < .milliseconds(230)
                            let config = (live ? frame.config : nil) ?? BinauralDefaults.current
                            let room = config.space
                            let allowed = live ? frame.allowed : (BinauralAudioController.shared.info?.taps ?? 0) <= 4096
                            let enabled = room.enabled && allowed
                            model.configureRoom(area:enabled ? room.area : 0,distance:room.distance,venue:enabled ? config.venue : .home)
                            let label = enabled ? room.title + "  " + String(format:"%.2f m²   参考 %.2f m   RT60 %.2f s",room.area,model.referenceDistance,room.decay) : ""
                            if caption != label { caption = label }
                            let next = live && enabled && !demo ? simd_max(frame.peaks,peaks*0.79) : .zero
                            if next != peaks { peaks = next }
                            let primary: Int?
                            if demo {
                                let d = start.duration(to:.now).components
                                model.demoFrame(seconds:Double(d.seconds)+Double(d.attoseconds)*1e-18)
                                primary = 0
                            } else {
                                primary = render(frame,config:config,roomEnabled:enabled,slots:&slots)
                            }
                            model.showReflections(slot:reflections && enabled ? primary : nil,amount:room.early/100)
                            do { try await Task.sleep(for:.milliseconds(reduced && !demo ? 125 : 33)) }
                            catch { return }
                        }
                    }
            HStack(spacing:8) {
                if demo {
                    Button("退出演示") { demo = false }.controlSize(.small)
                }
                Menu {
                        Button(demo ? "恢复实时播放" : "演示 24 个对象") { demo.toggle() }
                        Divider()
                        Toggle("早期反射路径",isOn:$reflections)
                        Toggle("参考球网",isOn:$grid)
                        Button("复位视角") { model.orbit(reset:true) }
                } label: { Image(systemName:"cube.transparent") }
                .menuStyle(.borderlessButton).fixedSize().help("听音室场景选项")
            }.padding(8).background(.regularMaterial,in:Capsule()).padding(8)
        }.overlay(alignment:.bottomLeading) {
            if !caption.isEmpty {
                VStack(alignment:.leading,spacing:4) {
                    Text(caption).lineLimit(1).minimumScaleFactor(0.75)
                    if !demo {
                        HStack(spacing:12) { meter("早反射",peaks.x); meter("混响",peaks.y) }
                    }
                }.font(.caption2.monospacedDigit()).foregroundStyle(.white)
                    .padding(8).background(.black.opacity(0.52),in:RoundedRectangle(cornerRadius:9))
                    .padding(8).allowsHitTesting(false)
            }
        }.clipShape(RoundedRectangle(cornerRadius:12))
    }
    private func render(_ frame:RoomFeed.Frame,config:BinauralSettingsConfig,roomEnabled:Bool,slots:inout [Int:Int]) -> Int? {
        let live = frame.time.duration(to:.now) < .milliseconds(230)
        let samples = frame.samples
        let ids = samples.indices.filter { live && samples[$0].w > 0.0001 }
            .sorted { samples[$0].w > samples[$1].w }.prefix(24)
        let visible = Set(ids)
        slots = slots.filter { visible.contains($0.key) }
        var free = Array(Set(0..<24).subtracting(slots.values)).sorted(by:>)
        let pitch = config.pitch*Float.pi/180
        for id in ids {
            if slots[id] == nil { slots[id] = free.popLast() }
            guard let slot = slots[id] else { continue }
            let p = samples[id]
            let a = atan2(-p.x,p.y)-config.yaw*Float.pi/180
            let r = hypot(p.x,p.y)
            let front = r*cos(a), left = r*sin(a)
            let x = front*cos(pitch)+p.z*sin(pitch)
            let z = p.z*cos(pitch)-front*sin(pitch)
            let radius = roomEnabled ? hypot(r,p.z) : min(1.55,max(0.22,hypot(r,p.z)*1.2))
            model.updateObjectPosition(id:slot, azimuth:atan2(left,x)*180/Float.pi,
                elevation:atan2(z,hypot(x,left))*180/Float.pi,radius:radius,activeLevel:p.w)
        }
        for slot in free {
            model.updateObjectPosition(id:slot,azimuth:0,elevation:0,radius:0,activeLevel:0)
        }
        return ids.first.flatMap { slots[$0] }
    }
}
