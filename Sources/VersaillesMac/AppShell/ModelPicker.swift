import SwiftUI
import VersaillesRuntime

struct ModelPicker: View {
    let catalog: ModelListing.Catalog
    let selected: String
    let choose: (String) -> Void
    @State private var search = ""
    @State private var cursor: String?
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast

    private var accent: Color { Color(dobra: scheme == .dark ? 0xa9edff : 0x15468c) }

    var body: some View {
        let matches = catalog.matching(search)
        let ink = Color(dobra: scheme == .dark ? 0xf4f7ff : 0x142037)
        let paper = Color(dobra: scheme == .dark ? 0x20232a : 0xf9fbff)
        VStack(spacing: 8) {
            searchField(matches, ink: ink)

            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(matches, id: \.self) { id in
                            ModelChoiceRow(name: id, selected: selected == id, highlighted: cursor == id,
                                           ink: ink, accent: accent, choose: choose)
                        }
                    }.frame(maxWidth: .infinity)
                }
                .overlay {
                    if matches.isEmpty {
                        Label(appText("Nenhum modelo encontrado.", "No models found.", chinese: "未找到模型。"), systemImage: "magnifyingglass").labelStyle(DobraLabel())
                            .font(.callout.weight(.medium))
                    }
                }
                .onChange(of: search) { _, _ in
                    cursor = nil
                    if let first = matches.first { scroll.scrollTo(first, anchor: .top) }
                }
                .onChange(of: cursor) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
            }
            .frame(height: CGFloat(min(7, catalog.names.count)) * 32)
        }
        .padding(12).frame(width: 360)
        .foregroundStyle(ink).background(paper)
        .onAppear { searching = true }
        .onExitCommand { dismiss() }
    }

    private func searchField(_ matches: [String], ink: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        let count = matches.count
        let total = catalog.names.count
        return HStack(spacing: 7) {
            DobraIcon(systemName: "magnifyingglass").fontWeight(.medium)
                .foregroundStyle(searching ? accent : ink).accessibilityHidden(true)
            TextField(appText("Buscar modelos", "Search models", chinese: "搜索模型"), text: $search, prompt: Text(appText("Buscar modelos", "Search models", chinese: "搜索模型")).foregroundColor(ink.opacity(0.76)))
                .textFieldStyle(.plain).focused($searching)
                .onKeyPress(.downArrow) { move(1, in: matches) }
                .onKeyPress(.upArrow) { move(-1, in: matches) }
                .onSubmit { if let id = cursor ?? matches.first { choose(id) } }
            if !search.isEmpty {
                Button {
                    search = ""
                    searching = true
                } label: {
                    DobraIcon(systemName: "xmark.circle.fill").frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(appText("Limpar busca", "Clear search", chinese: "清除搜索")).help(appText("Limpar busca", "Clear search", chinese: "清除搜索"))
            }
            Text(count == total ? "\(total)" : appText("\(count) de \(total)", "\(count) of \(total)", chinese: "\(count) / \(total)"))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .padding(.horizontal, 8).frame(height: 20).fixedSize()
                .background(accent.opacity(0.11), in: Capsule())
                .accessibilityLabel(count == 1 ? appText("1 modelo", "1 model", chinese: "1 个模型") : appText("\(count) modelos", "\(count) models", chinese: "\(count) 个模型"))
        }
        .padding(.horizontal, 10).frame(height: 36)
        .background(ink.opacity(0.045), in: shape)
        .overlay(shape.strokeBorder(searching ? accent : ink.opacity(contrast == .increased ? 0.65 : 0.17),
                                    lineWidth: searching ? 2 : 1))
    }

    private func move(_ offset: Int, in matches: [String]) -> KeyPress.Result {
        guard !matches.isEmpty else { return .handled }
        let index = cursor.flatMap { matches.firstIndex(of: $0) } ?? (offset > 0 ? -1 : matches.count)
        cursor = matches[min(matches.count - 1, max(0, index + offset))]
        return .handled
    }
}

private struct ModelChoiceRow: View {
    let name: String
    let selected: Bool
    let highlighted: Bool
    let ink: Color
    let accent: Color
    let choose: (String) -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        Button { choose(name) } label: {
            HStack(spacing: 8) {
                Text(verbatim: name).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(ink)
                Spacer(minLength: 0)
                if highlighted {
                    DobraIcon(systemName: "return").foregroundStyle(accent).accessibilityHidden(true)
                }
                if selected {
                    DobraIcon(systemName: "checkmark.circle.fill").foregroundStyle(accent).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 11).frame(height: 32)
            .background(accent.opacity(highlighted || hovered ? 0.15 : selected ? 0.09 : 0), in: shape)
            .overlay(shape.strokeBorder(highlighted ? accent : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(name)
    }
}
