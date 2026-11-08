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
    @Bindable var state: SpeakerLayoutWorkspaceState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                SpeakerLayoutModePicker(selection: $state.mode)
                    .frame(width: 244, height: 40)
                Spacer(minLength: 12)
                Group {
                    if state.mode == .room {
                        Picker("扬声器布局", selection: $state.layoutID) {
                            ForEach(SpeakerRoomLayout.allPresets) { preset in
                                Text(preset.title).tag(preset.id)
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
                .fixedSize()
                .frame(height: 36)
                .accessibilityIdentifier("speakerLayoutPicker")
            }
            .frame(minHeight: 41)

            SpeakerLayoutGuideView(viewMode: state.mode, selectedLayoutID: $state.layoutID,
                                   rendererStyle: $state.rendererStyle)
        }
    }
}
