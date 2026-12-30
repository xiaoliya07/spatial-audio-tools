import SwiftUI
import UniformTypeIdentifiers

struct ADMOptimizationView: View {
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ADMOperationModule(target: .organize)
            ADMOperationModule(target: .separate)
        }.padding(24)
    }
}

private struct ADMOperationModule: View {
    let target: ProcessingTarget
    @StateObject private var session = RecoverySession()
    @State private var pending = false
    @State private var dropTargeted = false
    private var title: String { target == .organize ? "整理 ADM" : "拆分 ADM" }
    private var accent: Color { target == .organize ? .blue : .purple }
    private var symbol: String { target == .organize ? "square.3.layers.3d" : "waveform.path" }
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Image(systemName: symbol)
                        .font(.system(size: 26, weight: .medium)).foregroundStyle(accent)
                        .frame(width: 56, height: 56)
                        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(LocalizedStringKey(title)).font(.system(size: 25, weight: .semibold))
                        Text(LocalizedStringKey(target == .organize ? "归整固定声源，梳理对象轨道" : "展开声音片段，保留空间轨迹"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }.padding(.bottom, 8)
                VStack(spacing: 14) {
                    Image(systemName: session.selectedInput == nil ? "arrow.down.doc" : "doc.waveform")
                        .font(.system(size: 34, weight: .light)).foregroundStyle(accent)
                    Group {
                        if let file = session.selectedInput?.url { Text(verbatim: file.lastPathComponent) }
                        else { Text("将音频文件拖到这里") }
                    }
                        .font(.headline).lineLimit(2).multilineTextAlignment(.center)
                    Text(LocalizedStringKey(session.selectedInput == nil ? "支持 ADM BWF、E-AC-3 JOC 与 AC-4" : "已添加素材，点击下方按钮开始处理"))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedStringKey(session.selectedInput == nil ? "浏览文件…" : "更换文件…"), action: session.chooseSource)
                        .disabled(session.working)
                }.padding(24).frame(maxWidth: .infinity, minHeight: 230)
                .background(accent.opacity(dropTargeted ? 0.12 : 0.035), in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(accent.opacity(dropTargeted ? 0.8 : 0.25), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                }
                .contentShape(Rectangle())
                .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTargeted) { providers in
                    guard !session.working else { return false }
                    Task { session.addInputs(await FileImportDrop.urls(from: providers)) }
                    return true
                }
                VStack(alignment: .leading, spacing: 13) {
                    Label(LocalizedStringKey(target == .organize ? "合并同位置且互不重叠的片段" : "拆分独立音频片段与对象自动化"), systemImage: target == .organize ? "arrow.triangle.merge" : "arrow.triangle.branch")
                    Label(LocalizedStringKey(target == .organize ? "清理空白 Object，识别声床位置" : "保留播放时间与空间运动信息"), systemImage: target == .organize ? "slider.horizontal.3" : "point.topleft.down.to.point.bottomright.curvepath")
                    Label(LocalizedStringKey(target == .organize ? "保留动态对象的空间轨迹" : "按精细模式输出独立对象"), systemImage: "waveform")
                }
                .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                if let stage = session.stage {
                    Text(stage).font(.callout)
                    if let progress = session.progress { ProgressView(value: progress) }
                    else { ProgressView().controlSize(.small) }
                    if let activityDetail = session.activityDetail {
                        Text(activityDetail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if let file = session.selectedInput?.url {
                    Button("打开输出文件夹") {
                        NSWorkspace.shared.open(file.deletingLastPathComponent())
                    }
                }
                if let message = session.completionMessage {
                    Label(LocalizedStringKey(message), systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(.green)
                }
                if let info = session.inspection {
                    HStack(spacing: 20) {
                        Metric("\(info.elements)", "Object 音轨")
                        Metric("\(info.beds)", "声床声道")
                        Metric(String(format: "%.1f s", Double(info.frames) / Double(info.rate)), "音频时长")
                    }
                }
                if let error = session.error { Text(LocalizedStringKey(error)).foregroundStyle(.orange).textSelection(.enabled) }
                if let result = session.organization {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("整理完成", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        HStack(spacing: 20) {
                            Metric("\(result.inputObjectCount) → \(result.outputObjectCount)", "整理前后对象数")
                            Metric("\(result.mergedPositionGroups.count)", "固定位置组")
                            Metric("\(result.pairedPositionCount)", "左右配对")
                        }
                        Text("保留动态对象 \(result.dynamicObjectsPreserved.count) 个")
                            .font(.caption).foregroundStyle(.secondary)
                        if let skipped = result.skippedPositionCount, skipped > 0 {
                            Text("达到整理容量，\(skipped) 组保留在原轨道").font(.caption).foregroundStyle(.orange)
                        }
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    Button("显示整理结果") { session.reveal(URL(fileURLWithPath: result.output)) }
                }
                if let result = session.review {
                    Button("显示拆分结果") { session.reveal(URL(fileURLWithPath: result.audio)) }
                }
                Spacer(minLength: 0)
                Divider()
                Label("结果自动保存到原文件所在目录", systemImage: "folder")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    if session.working { Button("停止") { pending = false; session.cancel() } }
                    Spacer()
                    Button(LocalizedStringKey(target == .organize ? "开始整理" : "开始拆分")) {
                        pending = true
                        if session.inspection?.hasADM == true { begin() }
                        else { session.prepareInputs(advance: false) }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(session.working || session.selectedInput == nil)
                }
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .tint(accent)
        .onChange(of: session.inspection?.hasADM) { _, hasADM in
            if hasADM == true && pending && !session.working { begin() }
        }
        .onChange(of: session.working) { _, working in
            if !working && pending {
                if session.inspection?.hasADM == true { begin() }
                else if session.error != nil { pending = false }
            }
        }
    }
    private func begin() {
        pending = false
        session.chooseTarget(target)
        if target == .organize { session.organizeADM(deleteOriginal: false) }
        else { session.recover() }
    }
}
private struct LegacyADMOptimizationView: View {
    @State private var showingSettings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var session: RecoverySession

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("处理方式", selection: Binding(
                    get: { session.selectedTarget ?? .organize },
                    set: { session.chooseTarget($0) }
                )) {
                    Text("整理 ADM").tag(ProcessingTarget.organize)
                    Text("拆分 ADM").tag(ProcessingTarget.separate)
                }
                .pickerStyle(.segmented).frame(maxWidth: 300).disabled(session.working)
                Spacer()
                workspaceActions
            }
            VStack(spacing: 0) {
                if let error = session.error {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Label(error, systemImage: "exclamationmark.circle")
                                .fontWeight(.medium)
                                .textSelection(.enabled)
                            Spacer()
                            Button { session.error = nil } label: {
                                Image(systemName: "xmark")
                            }.buttonStyle(.plain).accessibilityLabel("关闭错误提示")
                        }
                        if !session.details.isEmpty {
                            DisclosureGroup("技术详情") {
                                ScrollView { Text(session.details).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                                    .frame(maxHeight: 120)
                            }
                        }
                    }
                    .padding(14).background(.orange.opacity(0.13))
                    .transition(.opacity)
                }
                if let stage = session.stage {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(stage).fontWeight(.medium)
                            Spacer()
                            Button("停止", action: session.cancel).disabled(!session.canCancel)
                        }
                        if let progress = session.progress {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .accessibilityLabel("ADM 整理进度")
                        }
                    }
                    .padding(12).background(.quaternary.opacity(0.35))
                    .transition(.opacity)
                }
                Group {
                    if session.page == .export {
                        RecoveryExport()
                    } else {
                        VStack(spacing: 0) {
                            RecoveryInput()
                            if session.inspection?.hasADM == true {
                                Divider()
                                if session.selectedTarget == .separate {
                                    RecoveryRun()
                                } else {
                                    ADMOrganizer()
                                }
                            }
                        }
                    }
                }
                .id(session.page)
                .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: session.page)
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: session.error != nil)
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: session.stage != nil)
        .sheet(isPresented: $showingSettings) {
            VStack(alignment: .trailing, spacing: 0) {
                RecoverySettings().environmentObject(session)
                Button("完成") { showingSettings = false }
                    .keyboardShortcut(.defaultAction).padding()
            }
        }
        .onChange(of: session.page) { _, page in
            if page != .recovery { session.stopAudio() }
        }
    }

    private var workflowSteps: some View {
        HStack(spacing: 0) {
            ForEach(Array(guidedStages.enumerated()), id: \.element.id) { index, step in
                GuidedStageButton(step: step) { session.page = step.page }
                if index < guidedStages.count - 1 {
                    Capsule().fill(.quaternary).frame(width: 20, height: 2).padding(.horizontal, 5)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var guidedStages: [GuidedWorkflowStage] {
        let page = session.page ?? .input
        let inputComplete = session.source != nil && session.inspection?.hasADM == true
        let input = GuidedWorkflowStage(id: 1, title: "文件", page: .input,
                                        current: page == .input, complete: inputComplete,
                                        available: true)
        let target = GuidedWorkflowStage(id: 2, title: "任务", page: .target,
                                         current: page == .target,
                                         complete: session.selectedTarget != nil,
                                         available: session.canVisit(.target))
        let separate = session.selectedTarget == .separate
        let workPage: RecoveryPage = separate ? .recovery : .organize
        let workTitle = "处理"
        let workComplete = separate ? session.review != nil : session.organization != nil
        let work = GuidedWorkflowStage(id: 3, title: workTitle, page: workPage,
                                       current: page == workPage || (separate && page == .export),
                                       complete: workComplete,
                                       available: session.canVisit(workPage))
        return [input, target, work]
    }

    private var workspaceActions: some View {
        HStack(spacing: 8) {
            Button { session.openRun() } label: {
                Label("打开已有结果…", systemImage: "folder")
            }.disabled(session.working)
            Button { showingSettings = true } label: {
                Image(systemName: "gearshape")
            }.help("引擎与工作文件夹设置").accessibilityLabel("ADM 优化设置")
        }
    }

}

private struct GuidedWorkflowStage: Identifiable {
    let id: Int
    let title: String
    let page: RecoveryPage
    let current: Bool
    let complete: Bool
    let available: Bool
}

private struct GuidedStageButton: View {
    let step: GuidedWorkflowStage
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                ZStack {
                    Circle().fill(step.current ? Color.accentColor : .clear)
                    Circle().strokeBorder(step.available ? Color.accentColor.opacity(0.55) : .secondary.opacity(0.35), lineWidth: 1)
                    if step.complete && !step.current {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("\(step.id)").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(step.current ? Color.white : .secondary)
                    }
                }
                .frame(width: 23, height: 23)
                Text(step.title)
                    .font(.callout.weight(step.current ? .semibold : .regular))
                    .foregroundStyle(step.available ? Color.primary : Color.secondary)
                    .fixedSize()
            }
            .padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!step.available)
        .accessibilityLabel("第 \(step.id) 步：\(step.title)")
        .accessibilityAddTraits(step.current ? .isSelected : [])
    }
}

private struct RecoveryTarget: View {
    @EnvironmentObject private var session: RecoverySession

    var body: some View {
        RecoverySheet {
            RecoveryHeading("选择任务", subtitle: "选择一种处理方式。")
            if let source = session.source {
                GroupBox {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform").font(.title3).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前素材").font(.headline)
                            Text(session.inputTitle).foregroundStyle(.secondary)
                                .lineLimit(2).help(source.path).textSelection(.enabled)
                        }
                        Spacer()
                        Button("更换") { session.page = .input }.disabled(session.working)
                    }.padding(10)
                }
            }
            DecodePanelLayout(minimum: 270, maximumColumns: 2, spacing: 16) {
                WorkflowCard(title: "整理 ADM",
                             subtitle: "提取固定位置片段，保留原始时间和移动轨迹。",
                             icon: "scope", actionTitle: "整理 ADM",
                             disabled: !session.canOrganize) {
                    session.chooseTarget(.organize)
                }
                WorkflowCard(title: "拆分 ADM",
                             subtitle: "从已解码音轨恢复动态、固定和未分类对象。",
                             icon: "point.3.connected.trianglepath.dotted", actionTitle: "拆分 ADM",
                             disabled: !session.ready) {
                    session.chooseTarget(.separate)
                }
            }
            if let inspection = session.inspection, !inspection.hasADM {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("未检测到嵌入 ADM", systemImage: "exclamationmark.triangle")
                            .font(.headline).foregroundStyle(.orange)
                        Text("当前文件还没有可用的 ADM 空间对象。请返回上一步，选择 ADM BWF 或 Dolby Atmos 音频。")
                            .foregroundStyle(.secondary)
                    }.padding(10)
                }
            } else if let inspection = session.inspection, !inspection.blockers.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("当前文件可以整理，但不能拆分 ADM", systemImage: "exclamationmark.triangle")
                            .font(.headline).foregroundStyle(.orange)
                        Text("右侧功能需要 ADM 中包含 1–15 条已解码对象音轨和有效位置。左侧“整理 ADM”仍可继续。")
                            .foregroundStyle(.secondary)
                        DisclosureGroup("查看限制详情") {
                            ForEach(inspection.blockers, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                        }
                    }.padding(10)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct WorkflowCard: View {
    let title, subtitle, icon, actionTitle: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: icon).font(.system(size: 28, weight: .medium)).foregroundStyle(Color.accentColor)
                Text(title).font(.title2.weight(.semibold))
                Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(actionTitle, action: action).buttonStyle(.borderedProminent).disabled(disabled)
                }.frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading).padding(8)
        }.frame(maxWidth: .infinity)
    }
}

private struct ADMOrganizer: View {
    @EnvironmentObject private var session: RecoverySession
    @State private var deleteOriginal = false

    var body: some View {
        if let source = session.source {
            RecoverySheet {
                RecoveryHeading("整理 ADM", subtitle: "整理固定位置片段并另存新文件。")
                GroupBox {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform").font(.title3).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("正在处理").font(.headline)
                            Text(session.inputTitle).foregroundStyle(.secondary)
                                .lineLimit(2).help(source.path).textSelection(.enabled)
                        }
                        Spacer()
                        Button("更换素材") { session.page = .input }.disabled(session.working)
                    }.padding(10)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 13) {
                        Label("处理后会发生什么", systemImage: "checklist")
                            .font(.headline)
                        workflowNote("1", "找出确实停在固定位置的声音片段。")
                        workflowNote("2", "在每个原始对象内按位置整理片段，保留原播放时间。")
                        workflowNote("3", "移动中的声音继续留在原对象，坐标动画不会被改写。")
                        Divider()
                        Label("原文件不会被覆盖", systemImage: "lock.doc")
                            .foregroundStyle(.secondary)
                        Text("点“开始整理”后，选择新 ADM 文件的名称和保存位置。默认位置：\(session.outputPath)")
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }.padding(10)
                }
                DisclosureGroup("整理规则与高级选项") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("持续运动的对象保留原轨迹，同一位置连续停留至少 2 秒的片段可以提取。在固定位置间瞬跳的对象可按位置整理。结果最多保留 108 个对象。")
                            .foregroundStyle(.secondary)
                        if session.selectedInput?.kind == .adm || session.selectedInput == nil {
                            Toggle("成功后将原文件移到废纸篓", isOn: $deleteOriginal)
                                .help("默认保留原文件；勾选后仅在整理成功时移到废纸篓。")
                        }
                    }.padding(.vertical, 8)
                    .disabled(session.working)
                }
                if let result = session.organization {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("整理完成 · ADM 文件已校验", systemImage: "checkmark.circle.fill")
                                .font(.headline).foregroundStyle(.green)
                            Text(URL(fileURLWithPath: result.output).lastPathComponent)
                                .textSelection(.enabled)
                            HStack(spacing: 24) {
                                Metric("\(result.mergedPositionGroups.count)", "提取的固定对象")
                                Metric("\(result.dynamicObjectsPreserved.count)", "保留运动的原对象")
                                Metric("\(result.outputObjectCount)", "整理后对象")
                            }.padding(.vertical, 4)
                            if let count = result.skippedPositionCount, count > 0 {
                                Text("达到导出容量上限，\(count) 组固定位置的声音留在原轨道。")
                                    .foregroundStyle(.secondary)
                            }
                            if !result.unclassifiedObjects.isEmpty {
                                Text("部分对象没有可用位置，因此原样保留：\(result.unclassifiedObjects.joined(separator: "、"))")
                                    .foregroundStyle(.orange)
                            }
                            Button("在访达中显示整理后的文件") {
                                session.reveal(URL(fileURLWithPath: result.output))
                            }.buttonStyle(.borderedProminent)
                        }.padding(10)
                    }
                }
                Spacer(minLength: 0)
                HStack {

                    Spacer()
                    Button(session.working ? "正在整理文件…" : session.organization == nil ? "开始整理并另存为…" : "再次整理并另存为…") {
                        session.organizeADM(deleteOriginal: deleteOriginal && (session.selectedInput?.kind == .adm || session.selectedInput == nil))
                    }.buttonStyle(.borderedProminent).disabled(session.working)
                }
            }
        } else {
            NoRun(title: "先导入 ADM 素材", description: "整理工作流使用导入页的当前文件。")
        }
    }

    private func workflowNote(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                .frame(width: 20, height: 20).background(Color.accentColor.opacity(0.12), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct RecoveryRun: View {
    @EnvironmentObject private var session: RecoverySession

    var body: some View {
        if session.review != nil {
            ObjectReview()
        } else {
            RecoverySheet {
            RecoveryHeading("拆分 ADM", subtitle: "从已解码音轨拆分 ADM并检查结果。")
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Label("原始 ADM 不会被覆盖；处理完成后，可检查对象、试听并另存新文件。",
                          systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(10)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 16) {
                    runStep("移动的声音", "按原来的空间轨迹整理，并保留播放时间。", "point.3.connected.trianglepath.dotted")
                    Divider()
                    runStep("固定位置的声音", "按原始 ADM 对象整理同位置的片段。", "scope")
                    Divider()
                    runStep("无法确定来源的声音", "单独保留，不会静音或丢弃。", "waveform.path")
                }.padding(10)
            }
            GroupBox {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("结果保存位置").font(.headline)
                        Text(session.outputPath).foregroundStyle(.secondary).textSelection(.enabled)
                        Text("每次运行都会新建文件夹，保存检查用音轨和记录；原始 ADM 保留不动。最后一步再另存 ADM 文件。")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("更改位置…", action: session.chooseOutputFolder).disabled(session.working)
                }.padding(10)
            }
            HStack {
                Button("返回导入") { session.page = .input }
                Spacer()
                Button(session.working ? "正在分析音轨…" : "开始拆分并检查", action: session.recover)
                    .buttonStyle(.borderedProminent).disabled(!session.ready)
            }
            }
        }
    }

    private func runStep(_ title: String, _ description: String, _ icon: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor)
                .frame(width: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(description).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ObjectReview: View {
    @EnvironmentObject private var session: RecoverySession
    @State private var filter = "all"
    @State private var search = ""

    var body: some View {
        if let review = session.review {
            GeometryReader { geometry in
                let compact = geometry.size.width < 640
                let header = compact
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 14))
                VStack(alignment: .leading, spacing: 12) {
                    header {
                        RecoveryHeading("检查结果", subtitle: "查看对象、位置和音频片段。")
                        if !compact { Spacer(minLength: 0) }
                        Button("下一步：保存 ADM") { session.page = .export }
                    }
                    .padding(.horizontal, 20).padding(.top, 17)
                    header {
                        Picker("对象类型", selection: $filter) {
                            Text("全部 \(review.objects.count)").tag("all")
                            Text("移动 \(count(review, "dynamic"))").tag("dynamic")
                            Text("固定 \(count(review, "static"))").tag("static")
                            Text("未分类 \(count(review, "residual"))").tag("residual")
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        TextField("查找声音对象…", text: $search)
                            .textFieldStyle(.roundedBorder).frame(maxWidth: compact ? .infinity : 200)
                            .accessibilityLabel("查找声音对象")
                    }
                    .padding(.horizontal, 20)
                    if compact {
                        VSplitView {
                            objectList(review)
                                .frame(minHeight: 80, idealHeight: 140, maxHeight: 180)
                            objectDetails(duration: review.duration)
                                .frame(minHeight: 160)
                        }
                    } else {
                        HSplitView {
                            objectList(review)
                                .frame(minWidth: 190, idealWidth: 244)
                            objectDetails(duration: review.duration)
                                .frame(minWidth: 405)
                        }
                    }
                }
            }
            .onChange(of: filter) { selectVisible(review) }
            .onChange(of: search) { selectVisible(review) }
            .onChange(of: review.folder) { filter = "all"; search = "" }
        } else {
            NoRun(title: "等待恢复结果", description: "完成恢复后可查看对象轨迹、片段归属与坐标状态。")
        }
    }

    private func objectList(_ review: RecoveryReview) -> some View {
        let objects = filtered(review)
        return List(objects, selection: Binding(get: { session.selection }, set: session.select)) { object in
            HStack(spacing: 9) {
                Image(systemName: object.kind == "dynamic" ? "point.3.connected.trianglepath.dotted"
                      : object.kind == "static" ? "scope" : "waveform")
                    .foregroundStyle(object.tint).frame(width: 17).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(object.title).font(.system(.body, design: .monospaced))
                    Text("\(object.type) · 声道 \(object.channel) · \(object.carriers.count) 路来源")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3).tag(object.id)
        }
        .overlay { if objects.isEmpty { Text("找不到匹配的对象").foregroundStyle(.secondary) } }
    }

    @ViewBuilder private func objectDetails(duration: Double) -> some View {
        if let object = session.currentObject {
            ObjectInspector(object: object, duration: duration).id(object.id)
        } else {
            Text("选择对象查看轨迹").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func count(_ review: RecoveryReview, _ kind: String) -> Int {
        review.objects.filter { $0.kind == kind }.count
    }

    private func filtered(_ review: RecoveryReview) -> [RecoveryObject] {
        review.objects.filter { object in
            (filter == "all" || filter == object.kind) && (search.isEmpty ||
                 ([object.id, object.title, object.admID] + object.carriers).contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    private func selectVisible(_ review: RecoveryReview) {
        let visible = filtered(review)
        if !visible.contains(where: { $0.id == session.selection }) { session.select(visible.first?.id) }
    }
}

private struct ObjectInspector: View {
    @EnvironmentObject private var session: RecoverySession
    let object: RecoveryObject
    let duration: Double

    private var activeCarriers: [String] {
        let active = object.spanTimes.indices.compactMap { index -> String? in
            let span = object.spanTimes[index]
            return span[0] <= session.time && session.time < span[1] ? object.spanCarriers[index] : nil
        }
        return Array(Set(active)).sorted()
    }

    private var positionStatus: String {
        if object.coordinate(at: session.time) == nil { return "坐标未知" }
        if object.held.contains(where: { $0[0] <= session.time && session.time < $0[1] }) { return "保持上一坐标" }
        return object.kind == "static" ? "静态锚点" : "ADM 坐标"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(object.title).font(.title2.weight(.semibold))
                        Text(provenance).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if object.stem != nil {
                        Button(action: session.audition) {
                            Label(session.playing ? "暂停" : "试听", systemImage: session.playing ? "pause.fill" : "play.fill")
                        }.buttonStyle(.bordered)
                    }
                }
                if let problem = session.auditionError { Text(problem).foregroundStyle(.orange) }
                HStack {
                    Text("空间轨迹").font(.headline)
                    Spacer()
                    Text(positionStatus).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    CoordinatePlot(object: object, time: session.time, vertical: 2, title: "俯视 XY")
                    CoordinatePlot(object: object, time: session.time, vertical: 3, title: "正视 XZ")
                }
                HStack(spacing: 15) {
                    ForEach(0..<3) { axis in
                        let coordinates = object.coordinate(at: session.time)
                        Metric(coordinates.map { String(format: "%+.4f", $0[axis]) } ?? "—",
                               ["X", "Y", "Z"][axis])
                    }
                    Spacer()
                    let active = activeCarriers
                    if !active.isEmpty {
                        Text(active.joined(separator: "、")).font(.system(.callout, design: .monospaced))
                    } else {
                        Text(object.kind == "residual" ? object.carriers.joined(separator: ", ") : "当前无分配片段")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("原始时间轴").font(.headline)
                        Spacer()
                        Text("\(clock(session.time)) / \(clock(duration))").monospacedDigit().foregroundStyle(.secondary)
                    }
                    ObjectTimeline(object: object, duration: duration, time: session.time, onSeek: session.seek)
                    Slider(value: Binding(get: { session.time }, set: session.seek), in: 0...max(duration, 0.001))
                        .accessibilityLabel("定位到音频时间")
                    HStack(spacing: 12) {
                        Legend(text: "播放区间", color: object.tint)
                        Legend(text: "保持坐标", color: .orange)
                        Legend(text: "坐标未知", color: .secondary)
                    }
                }
                if !object.spanTimes.isEmpty {
                    DisclosureGroup("来源片段 · \(object.spanTimes.count)") {
                        ForEach(object.spanTimes.indices, id: \.self) { index in
                            Button {
                                session.seek(object.spanTimes[index][0])
                            } label: {
                                HStack {
                                    Text(object.spanCarriers[index])
                                    Spacer()
                                    Text("\(clock(object.spanTimes[index][0])) – \(clock(object.spanTimes[index][1]))")
                                }.font(.system(.callout, design: .monospaced))
                            }.buttonStyle(.plain).padding(.vertical, 3)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private var provenance: String {
        if object.kind == "residual" { return "混合残差 · 未确定对象归属" }
        if object.confidence == "adm_declared" { return "静态 · 原始 ADM 对象" }
        if object.confidence == "decoder_declared" { return "\(object.type) · 解码器关联" }
        return "\(object.type) · 根据载体证据推断"
    }
}

private struct CoordinatePlot: View {
    let object: RecoveryObject
    let time: Double
    let vertical: Int
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Canvas { context, size in
                let inset = size.width < 110 ? 7.0 : 14.0
                func point(_ x: Double, _ y: Double) -> CGPoint {
                    CGPoint(x: inset + (x + 1) * max(0, size.width - 2 * inset) / 2,
                            y: inset + (1 - y) * max(0, size.height - 2 * inset) / 2)
                }
                for value in [-1.0, -0.5, 0, 0.5, 1.0] {
                    var grid = Path()
                    grid.move(to: point(-1, value)); grid.addLine(to: point(1, value))
                    grid.move(to: point(value, -1)); grid.addLine(to: point(value, 1))
                    context.stroke(grid, with: .color(.secondary.opacity(value == 0 ? 0.5 : 0.2)))
                }
                var line = Path()
                for index in object.path.indices {
                    let row = object.path[index]
                    let p = point(row[1], row[vertical])
                    if index == 0 { line.move(to: p) } else { line.addLine(to: p) }
                }
                context.stroke(line, with: .color(object.tint.opacity(0.65)), lineWidth: 1.5)
                if let xyz = object.coordinate(at: time) {
                    let p = point(xyz[0], xyz[vertical - 1])
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)),
                                 with: .color(object.tint))
                }
            }.frame(height: 132)
        }
        .padding(8)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

private struct ObjectTimeline: View {
    let object: RecoveryObject
    let duration, time: Double
    let onSeek: (Double) -> Void

    var body: some View {
        Canvas { context, size in
            let scale = size.width / max(duration, 0.001)
            for (row, intervals, color) in [(0, object.playbackTimes ?? object.spanTimes, object.tint), (1, object.held, .orange),
                                             (2, object.unknown, .secondary)] {
                let y = Double(row) * 12 + 2
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 8)),
                             with: .color(.secondary.opacity(0.14)))
                for interval in intervals {
                    context.fill(Path(CGRect(x: interval[0] * scale, y: y,
                                             width: (interval[1] - interval[0]) * scale, height: 8)),
                                 with: .color(color))
                }
            }
            let x = min(time * scale, size.width - 1)
            context.fill(Path(CGRect(x: max(0, x), y: 0, width: 1.5, height: size.height)), with: .foreground)
        }
        .frame(height: 36)
        .overlay {
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { point in
                        onSeek(duration * max(0, min(1, point.location.x / max(geometry.size.width, 1))))
                    })
            }
        }
        .accessibilityHidden(true)
    }
}

private struct RecoveryExport: View {
    @EnvironmentObject private var session: RecoverySession

    var body: some View {
        if let review = session.review {
            RecoverySheet {
                RecoveryHeading("保存 ADM", subtitle: "生成新的 ADM BWF 文件，原始文件保留。")
                GroupBox {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 25) {
                            if review.exportMode == .compact, let limit = review.objectLimit {
                                Metric("\(review.objects.count) / \(limit)", "声音对象与未分类")
                            } else {
                                Metric("\(review.objects.count)", "声音对象与未分类")
                            }
                            Metric("\(review.beds)", "背景声道")
                            Metric("\(review.channels)", "总声道数")
                            Metric(review.container, "\(review.rate) Hz / \(review.bits) bit")
                        }
                        Divider()
                        if let mode = review.exportMode {
                            Text(mode.title)
                            if let spans = review.nearbyStaticSpans, let gaps = review.bridgedStaticGaps {
                                if let tracks = review.mergedStaticTracks, tracks > 0 {
                                    Text("整合 \(tracks) 条静态对象轨").foregroundStyle(.secondary)
                                }
                                Text("归并 \(spans) 个相近坐标片段 · 接续 \(gaps) 处短断点")
                                    .foregroundStyle(.secondary)
                            } else if let tracks = review.mergedStaticTracks,
                               let gaps = review.bridgedStaticGaps {
                                Text("合并 \(tracks) 条静态候选轨 · 接续 \(gaps) 处短断点")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Label(review.valid ? "ADM 结构通过" : "ADM 结构校验失败",
                              systemImage: review.valid ? "checkmark.circle" : "exclamationmark.triangle")
                        Label("\(review.clipped) 个残差裁剪样本", systemImage: "waveform.path")
                        if review.clipped > 0 {
                            Text("检测到音频削波。请先检查未分类声音的电平；修复后再保存。")
                                .font(.callout).foregroundStyle(.orange)
                        }
                        ForEach(review.errors, id: \.self) { Text($0).foregroundStyle(.orange) }
                        Text("想在其他支持 ADM 的软件中继续使用，请保存 ADM 文件。").foregroundStyle(.secondary)
                    }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox {
                    DisclosureGroup("可选：与原始 ADM 对照") {
                        VStack(alignment: .leading, spacing: 10) {
                            FileLine(title: "原始 ADM 文件", icon: "checkmark.magnifyingglass",
                                     detail: "按同一时间轴核对音频和空间位置。", file: session.master,
                                     choose: session.chooseMaster, clear: session.clearMaster)
                            if let comparison = session.reference {
                            Text("\(comparison.hits) / \(comparison.masterObjects) 个母版对象有强匹配片段 · \(comparison.strongWindows) 个窗口")
                                .fontWeight(.medium)
                            Text("窗口匹配仅说明该区间存在母版对应证据。").foregroundStyle(.secondary)
                            Button("在 Finder 显示对照报告") {
                                session.reveal(URL(fileURLWithPath: review.folder).appendingPathComponent("母版对照.json"))
                            }
                            }
                            Button("开始对照", action: session.compare).disabled(!session.canCompare)
                        }
                    }.padding(8).disabled(session.working)
                }
                HStack {
                    Button("显示检查资料") { session.reveal(URL(fileURLWithPath: review.folder)) }
                    Spacer()
                    if let exported = session.exported {
                        Button("显示已保存文件") { session.reveal(exported) }
                    }
                    Button(session.exported == nil ? "选择位置并保存 ADM…" : "另存一份 ADM…", action: session.saveADM)
                        .buttonStyle(.borderedProminent).disabled(!review.exportReady || session.working)
                }
            }
        } else {
            NoRun(title: "暂无可导出的 ADM", description: "完成恢复后，App 会校验文件结构并提供保存选项。")
        }
    }
}

struct RecoverySettings: View {
    @EnvironmentObject private var session: RecoverySession

    var body: some View {
        Form {
            TextField("引擎项目目录", text: $session.engineRoot,
                      prompt: Text(session.root.path))
            TextField("Python 程序", text: $session.pythonPath, prompt: Text("使用应用内置运行环境"))
            HStack {
                TextField("工作文件夹", text: $session.outputPath)
                Button("选择…", action: session.chooseOutputFolder)
            }
        }
        .formStyle(.grouped).disabled(session.working)
        .frame(width: 580, height: 235)
    }
}

struct FileLine: View {
    let title, icon, detail: String
    let file: URL?
    let choose, clear: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).frame(width: 27).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(file?.lastPathComponent ?? detail).foregroundStyle(.secondary)
                    .lineLimit(2).help(file?.path ?? detail)
            }
            Spacer()
            if file != nil { Button("移除", action: clear) }
            Button(file == nil ? "添加…" : "更换…", action: choose)
                .accessibilityLabel(file == nil ? "添加\(title)" : "更换\(title)")
        }.padding(10)
    }
}

struct RecoverySheet<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) { content }
                .frame(maxWidth: 850, alignment: .leading).padding(20)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

struct RecoveryHeading: View {
    let title, subtitle: String
    init(_ title: String, subtitle: String) { self.title = title; self.subtitle = subtitle }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(subtitle).foregroundStyle(.secondary)
        }
    }
}

struct Metric: View {
    let value, label: String
    init(_ value: String, _ label: String) { self.value = value; self.label = label }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(.title3, design: .monospaced).weight(.medium))
            Text(LocalizedStringKey(label)).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Legend: View {
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 9, height: 6)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }
}

private struct NoRun: View {
    @EnvironmentObject private var session: RecoverySession
    let title, description: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform").font(.system(size: 42)).foregroundStyle(.secondary)
            Text(title).font(.title2.weight(.semibold))
            Text(description).foregroundStyle(.secondary)
            Button(session.source == nil ? "前往导入" : "选择处理目标") {
                session.page = session.source == nil ? .input : .target
            }.buttonStyle(.borderedProminent)
            Button("打开恢复结果…") { session.openRun() }.disabled(session.working)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private func clock(_ seconds: Double) -> String {
    let milliseconds = Int((max(0, seconds) * 1000).rounded())
    return String(format: "%02d:%02d.%03d", milliseconds / 60_000,
                  (milliseconds / 1000) % 60, milliseconds % 1000)
}
