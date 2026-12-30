import SwiftUI

struct SpeakerLayoutGuideView: View {
    @Environment(\.locale) private var locale
    var viewMode: SpeakerLayoutViewMode = .room
    @Binding var selectedLayoutID: String
    @Binding var rendererStyle: ObjectMonitorStyle
    @State private var highlightedSpeaker: String?
    @State private var selectedSpeaker: String?
    @State private var sceneHoveredSpeaker: String?
    @State private var displayedMode: SpeakerLayoutViewMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var layout: SpeakerRoomLayout.Preset {
        SpeakerRoomLayout.preset(id: selectedLayoutID)
    }

    private var rendererLayout: SpeakerMonitorLayout {
        SpeakerMonitorLayout.guideRenderer(layout)
    }

    private var rendererPreset: SpeakerRoomLayout.Preset {
        SpeakerRoomLayout.rendererPreset(for: layout)
    }

    private var listedSpeakers: [SpeakerRoomLayout.Speaker] {
        displayedMode == .room ? layout.speakers : rendererPreset.speakers
    }

    init(viewMode: SpeakerLayoutViewMode = .room, selectedLayoutID: Binding<String>,
         rendererStyle: Binding<ObjectMonitorStyle>) {
        self.viewMode = viewMode
        _selectedLayoutID = selectedLayoutID
        _rendererStyle = rendererStyle
        _displayedMode = State(initialValue: viewMode)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                scenePanel
                controlsPanel
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentMargins(.bottom, PlaybackTransportView.contentClearance, for: .scrollContent)
        .scrollIndicators(.automatic)
        .padding(.vertical, 4)
        .onChange(of: viewMode) { _, mode in
            // Keep the page animation local to the layout workspace.
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                displayedMode = mode
            }
            highlightedSpeaker = selectedSpeaker
            sceneHoveredSpeaker = nil
        }
        .onChange(of: selectedLayoutID) { _, _ in
            highlightedSpeaker = nil
            selectedSpeaker = nil
            sceneHoveredSpeaker = nil
        }
    }

    private var scenePanel: some View {
        // Retain both native scenes so changing tabs never rebuilds SceneKit
        // meshes or discards the Renderer camera midway through an interaction.
        ZStack {
            SpeakerLayoutRoomSceneView(layout: layout, highlightedSpeaker: highlightedSpeaker,
                                      onSpeakerHover: { name in
                                          guard viewMode == .room else { return }
                                          sceneSpeakerHovered(name)
                                      }, interactionEnabled: viewMode == .room)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("speakerLayoutRoomScene")
                .opacity(displayedMode == .room ? 1 : 0)
                .offset(x: displayedMode == .room || reduceMotion ? 0 : -18)
                .allowsHitTesting(displayedMode == .room)
                .accessibilityHidden(displayedMode != .room)

            SpeakerObjectMonitorView(speakers: rendererLayout,
                                         highlightedSpeaker: highlightedSpeaker,
                                         zoomEnabled: true,
                                         verticalControls: true,
                                         showsOverheadPreset: false,
                                         monitorStyle: rendererStyle,
                                         monitorStyleSelection: $rendererStyle,
                                         onSpeakerHover: { name in
                                             guard viewMode == .renderer else { return }
                                             sceneSpeakerHovered(name)
                                         },
                                         sceneInteractionEnabled: viewMode == .renderer,
                                         drawsChrome: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("speakerLayoutRendererMonitor")
            .opacity(displayedMode == .renderer ? 1 : 0)
            .offset(x: displayedMode == .renderer || reduceMotion ? 0 : 18)
            .allowsHitTesting(displayedMode == .renderer)
            .accessibilityHidden(displayedMode != .renderer)
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .overlay(alignment: .bottomTrailing) {
            if let speaker = listedSpeakers.first(where: { $0.name == sceneHoveredSpeaker }) {
                Label(locale.language.languageCode?.identifier == "en" ? "\(speaker.name) · \(speaker.englishName)" : "\(speaker.name) · \(speaker.chineseName) · \(speaker.englishName)", systemImage: "speaker.wave.2")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .modifier(WorkspaceGlass(shape: Capsule()))
                    .padding(12)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("speakerHoverName")
            }
        }
    }

    private var controlsPanel: some View {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        layoutTitle
                        Spacer(minLength: 8)
                        channelSummary
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        layoutTitle
                        channelSummary
                    }
                }
                Divider()
                speakerList
                if layout.configuration == "11.1" {
                    Text("11.1 为保留的补充配置，对应 11.1.8 的地面层；Dolby 当前目录单列的完整方案为 11.1.8。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Link(destination: displayedMode == .room ? layout.sourceURL : rendererPreset.sourceURL) {
                    Label("Dolby 扬声器设置指南", systemImage: "arrow.up.right")
                        .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 3)
    }

    private var layoutTitle: some View {
        Text(LocalizedStringKey(displayedMode == .room ? layout.title : layout.configuration))
            .font(.title2.weight(.semibold).monospacedDigit())
    }

    private var channelSummary: some View {
        Text("\(layout.ground) 个地面声道、\(layout.lfe) 个低频声道和 \(layout.top) 个高度声道")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var speakerList: some View {
        HStack(alignment: .top, spacing: 24) {
            speakerLayer("人耳层", speakers: (displayedMode == .room ? layout : rendererPreset).earLevelSpeakers)
            speakerLayer("空中层", speakers: listedSpeakers.filter { $0.group.isOverhead })
        }
    }

    private func sceneSpeakerHovered(_ name: String?) {
        sceneHoveredSpeaker = name
        highlightedSpeaker = name ?? selectedSpeaker
    }

    private func speakerLayer(_ title: String, speakers: [SpeakerRoomLayout.Speaker]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(title))
                .font(.subheadline.weight(.semibold))
                .padding(.bottom, 2)
            ForEach(speakers) { speaker in
                speakerRow(speaker)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func speakerRow(_ speaker: SpeakerRoomLayout.Speaker, showsChineseName: Bool = true) -> some View {
        let highlighted = highlightedSpeaker == speaker.name || selectedSpeaker == speaker.name
        return VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            Text(speaker.name)
                .font(.system(.callout, design: .rounded).weight(.semibold))
                .frame(width: 42, alignment: .leading)
            Text(speaker.englishName)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if showsChineseName && locale.language.languageCode?.identifier != "en" {
                Spacer(minLength: 4)
                Text(speaker.chineseName)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.primary)
            }
          }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(highlighted ? Color.orange.opacity(0.18) : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering in highlightedSpeaker = hovering ? speaker.name : selectedSpeaker }
        .onTapGesture {
            selectedSpeaker = selectedSpeaker == speaker.name ? nil : speaker.name
            highlightedSpeaker = selectedSpeaker
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
