import SwiftUI

struct ThemeColorButton: View {
    @AppStorage(AppThemeAccent.storageKey) private var accent = AppThemeAccent.system

    var body: some View {
        Menu {
            Picker("主题色", selection: $accent) {
                ForEach(AppThemeAccent.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "paintpalette")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20)
                Text("主题色")
                    .font(.system(size: 14))
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 12)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("主题色")
        .accessibilityValue(accent.title)
        .help("全局主题色：\(accent.title)")
    }
}
