import SwiftUI

/// Selected formats use a filled system button; labels remain free of status icons.
struct ExportSelectionToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Group {
      if configuration.isOn {
        button(configuration)
          .buttonStyle(.borderedProminent)
      } else {
        button(configuration)
          .buttonStyle(.bordered)
      }
    }
    .fixedSize()
    .accessibilityValue(configuration.isOn ? "已选择" : "未选择")
    .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
  }

  private func button(_ configuration: Configuration) -> some View {
    Button { configuration.isOn.toggle() } label: {
      configuration.label
        .lineLimit(1)
    }
  }
}
