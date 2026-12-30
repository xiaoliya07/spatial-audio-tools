import Observation
import SwiftUI

@Observable
final class SpeakerLayoutWorkspaceState {
    var mode: SpeakerLayoutViewMode = .room
    var layoutID = "5.1.2"
    var rendererStyle: ObjectMonitorStyle = .dolbyAtmosRenderer

    var rendererConfiguration: String {
        get { SpeakerRoomLayout.preset(id: layoutID).configuration }
        set {
            guard newValue != rendererConfiguration else { return }
            layoutID = newValue
        }
    }
}

/// Keep layout and mode changes inside one SwiftUI hosting root.
struct SpeakerLayoutWorkspaceView: View {
    var toolbarInset: CGFloat = 0
    @Bindable var state: SpeakerLayoutWorkspaceState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
                .padding(.leading, toolbarInset)

            SpeakerLayoutGuideView(viewMode: state.mode, selectedLayoutID: $state.layoutID,
                                   rendererStyle: $state.rendererStyle)
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                modePicker
                Spacer(minLength: 0)
                layoutPicker.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                modePicker
                layoutPicker
            }
        }
    }

    private var modePicker: some View {
        SpeakerLayoutModePicker(selection: $state.mode)
            .frame(minWidth: 154, idealWidth: 244, maxWidth: 244, minHeight: WorkspaceToolbar.height, maxHeight: WorkspaceToolbar.height)
    }

    private var layoutPicker: some View {
        Group {
            if state.mode == .room {
                Picker("扬声器布局", selection: $state.layoutID) {
                    ForEach(SpeakerRoomLayout.allPresets) { preset in
                        Text(LocalizedStringKey(preset.title)).tag(preset.id)
                    }
                }
            } else {
                Picker("扬声器布局", selection: $state.rendererConfiguration) {
                    ForEach(SpeakerRoomLayout.rendererPresets) { preset in
                        Text(preset.configuration).tag(preset.configuration)
                    }
                }
            }
        }
        .pickerStyle(.menu)
        .font(.caption)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 264, alignment: .trailing)
        .frame(height: 36)
        .accessibilityIdentifier("speakerLayoutPicker")
    }
}
