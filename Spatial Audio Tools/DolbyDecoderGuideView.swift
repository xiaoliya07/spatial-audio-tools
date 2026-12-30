import SwiftUI

struct DolbyDecoderGuideView: View {
    @Environment(\.locale) private var locale

    private var isEnglish: Bool { locale.language.languageCode?.identifier == "en" }

    private struct Chapter: Identifiable {
        let id: String
        let commonName: String
        let fields: [String: String]
    }

    private static let chapters: [Chapter] = {
        guard let url = Bundle.main.url(forResource: "DolbyDecoderProfiles", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        return text.components(separatedBy: "  - 模块ID:").dropFirst().compactMap { module in
            let lines = module.split(whereSeparator: \.isNewline)
            guard let id = lines.first?.trimmingCharacters(in: .whitespaces) else { return nil }

            var fields: [String: String] = [:]
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1)
                guard pair.count == 2 else { continue }
                fields[pair[0].trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(in: .whitespaces)
            }
            guard let commonName = fields["常用名"] else { return nil }
            return Chapter(id: id, commonName: commonName, fields: fields)
        }
    }()

    @State private var selection = Self.chapters.first?.id

    var body: some View {
        HStack(spacing: 0) {
            List(Self.chapters, selection: $selection) { chapter in
                Text(LocalizedStringKey(chapter.commonName))
                    .tag(chapter.id)
            }
            .listStyle(.sidebar)
            .accessibilityLabel("格式目录")
            .frame(width: 176)

            Divider()

            if let chapter = Self.chapters.first(where: { $0.id == selection }) ?? Self.chapters.first {
                ScrollView {
                    profileDetails(chapter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .textSelection(.enabled)
                }
                .id(chapter.id)
            } else {
                ContentUnavailableView("无法读取格式说明", systemImage: "doc")
            }
        }
        .frame(width: 660, height: 460)
    }

    private func profileDetails(_ chapter: Chapter) -> some View {
        let fields = chapter.fields
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: fields[isEnglish ? "传播名" : "中文常用"] ?? chapter.commonName)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(LocalizedStringKey(fields["完整全称"] ?? ""))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            section("名称对照") {
                rows(["格式名", "传播名"], fields: fields)
            }

            section("码流架构") {
                rows(["压缩方式", "典型码率", "扩展名", "基础层结构", "空间元数据"], fields: fields)
            }

            section("解码与重构能力") {
                rows(["可解码布局", "可重构为ADM"], fields: fields)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(title))
                .font(.subheadline.bold())
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func rows(_ keys: [String], fields: [String: String]) -> some View {
        ForEach(keys, id: \.self) { key in
            if key != keys.first {
                Divider().opacity(0.6)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(LocalizedStringKey(key == "可重构为ADM" ? "ADM 重构" : key))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: isEnglish ? 135 : 76, alignment: .leading)

                Text(verbatim: detailValue(fields[key], for: key))
                    .fontWeight(.medium)
                    .lineLimit(nil)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
            .padding(.vertical, 11)
        }
    }

    private func detailValue(_ value: String?, for key: String) -> String {
        guard let value else { return "—" }
        if (key == "可解码布局" || key == "扩展名"), value.hasPrefix("["), value.hasSuffix("]") {
            return value.dropFirst().dropLast().split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: key == "扩展名" ? "   " : " · ")
        }
        return WorkspaceLanguage.text(value, locale: locale).replacingOccurrences(of: "\\n", with: "\n")
    }
}
