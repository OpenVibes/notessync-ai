import AppKit
import SwiftUI
import NotesSyncCore

/// The block list: one `BlockRow` per block.
struct BlockEditorView: View {
    let editor: EditorModel

    var body: some View {
        let blocks = editor.blocks
        let labels = Markdown.numberLabels(blocks)
        let focus = editor.pendingFocus
        let version = editor.layoutVersion
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { i, block in
                BlockRow(
                    editor: editor, block: block, number: labels[i], isOnlyBlock: blocks.count == 1, isFirst: i == 0,
                    focusToken: focus?.blockID == block.id ? focus?.token : nil, layoutVersion: version)
            }
        }
    }
}

struct BlockRow: View {
    let editor: EditorModel
    let block: Block
    let number: Int?
    let isOnlyBlock: Bool
    let isFirst: Bool
    let focusToken: UUID?
    let layoutVersion: Int

    private var indentWidth: CGFloat { CGFloat(block.indent) * 26 }

    private var topPadding: CGFloat {
        if isFirst { return 0 }
        switch block.kind {
        case .heading(1): return 22
        case .heading(2): return 16
        case .heading: return 10
        case .divider: return 4
        case .code, .callout, .table, .image, .quote: return 6
        default: return 2
        }
    }

    private var bottomPadding: CGFloat {
        switch block.kind {
        case .heading: return 3
        case .code, .callout, .table, .image, .quote: return 6
        default: return 1
        }
    }

    private func textView(kind: BlockKind? = nil) -> BlockTextView {
        let k = kind ?? block.kind
        let showAlways = !(k == .paragraph) || isOnlyBlock
        return BlockTextView(
            editor: editor, blockID: block.id, kind: k, text: block.text,
            placeholder: BlockStyle.placeholder(for: k, onlyBlock: isOnlyBlock),
            alwaysShowPlaceholder: showAlways, editable: !editor.readOnly,
            focusToken: focusToken, layoutVersion: layoutVersion)
    }

    /// The text view sits at the same place in the view tree whatever the block's kind, so turning a
    /// paragraph into a heading or a list item (`# `, `- `, the slash menu) keeps the same NSTextView
    /// and the caret stays where it was.
    var body: some View {
        Group {
            if block.kind == .divider {
                Divider()
                    .padding(.vertical, 10)
                    .padding(.leading, indentWidth)
                    .contextMenu { Button("Delete divider", role: .destructive) { editor.deleteBlock(block.id) } }
            } else {
                textRow
            }
        }
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
        .contextMenu { menu }
    }

    private var isBoxed: Bool {
        switch block.kind {
        case .code, .callout, .image, .table: return true
        default: return false
        }
    }

    private var textRow: some View {
        HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: indentWidth, height: 1)
            VStack(alignment: .leading, spacing: 6) {
                header
                HStack(alignment: .top, spacing: 0) {
                    decoration
                    textView()
                }
                .fixedSize(horizontal: false, vertical: block.kind == .quote)
            }
            .padding(.horizontal, isBoxed ? 14 : 0)
            .padding(.vertical, isBoxed ? 10 : (block.kind == .quote ? 2 : 0))
            .background { boxBackground }
            .overlay { boxBorder }
        }
    }

    /// Above the text: the code language field, or an image preview.
    @ViewBuilder
    private var header: some View {
        if case .code(let language) = block.kind {
            CodeLanguageField(language: language) { editor.setCodeLanguage(block.id, $0) }
        }
        if block.kind == .image {
            ImagePreview(markdown: block.text)
        }
    }

    /// Left of the text: bullet, number, checkbox, quote bar, callout icon.
    @ViewBuilder
    private var decoration: some View {
        switch block.kind {
        case .bullet:
            Group {
                switch block.indent % 3 {
                case 0: Circle().fill(Color.primary.opacity(0.85))
                case 1: Circle().strokeBorder(Color.primary.opacity(0.85), lineWidth: 1.4)
                default: Rectangle().fill(Color.primary.opacity(0.85))
                }
            }
            .frame(width: 5.5, height: 5.5)
            .frame(width: 24, height: 23)
        case .numbered:
            Text("\(number ?? 1).")
                .font(.system(size: 15, weight: .regular).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 24, alignment: .trailing)
                .padding(.trailing, 4)
        case .todo(let checked):
            Button { editor.toggleTodo(block.id) } label: {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16))
                    .foregroundStyle(checked ? Theme.accent : Color.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .disabled(editor.readOnly)
            .help(checked ? "Mark as not done" : "Mark as done")
            .padding(.trailing, 4)
        case .quote:
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(nsColor: Theme.quoteBar))
                .frame(width: 3)
                .padding(.trailing, 12)
        case .callout(let kind):
            let tint = Theme.calloutTint(kind)
            Image(systemName: tint.symbol)
                .font(.system(size: 16))
                .foregroundStyle(tint.color)
                .frame(width: 22, height: 24)
                .padding(.trailing, 10)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var boxBackground: some View {
        switch block.kind {
        case .callout(let kind):
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.calloutTint(kind).color.opacity(0.10))
        case .code, .image, .table:
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: Theme.codeBackground))
        default:
            Color.clear
        }
    }

    @ViewBuilder
    private var boxBorder: some View {
        if case .callout(let kind) = block.kind {
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.calloutTint(kind).color.opacity(0.22))
        }
    }

    @ViewBuilder
    private var menu: some View {
        if !editor.readOnly {
            Menu("Turn into") {
                ForEach(SlashMenu.all.filter { if case .turnInto = $0.action { return true } else { return false } }) { item in
                    if case .turnInto(let kind) = item.action {
                        Button(item.title) { editor.turnInto(block.id, kind) }
                    }
                }
            }
            Button("Delete block", role: .destructive) { editor.deleteBlock(block.id) }
        }
    }
}

private struct CodeLanguageField: View {
    let language: String
    let onChange: (String) -> Void
    @State private var text: String = ""

    var body: some View {
        TextField("language", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(width: 110)
            .onAppear { text = language }
            .onChange(of: text) { _, new in if new != language { onChange(new.trimmingCharacters(in: .whitespaces)) } }
    }
}

private struct ImagePreview: View {
    let markdown: String

    private var url: URL? {
        guard let open = markdown.range(of: "]("), let close = markdown.lastIndex(of: ")") else { return nil }
        let raw = String(markdown[open.upperBound..<close]).trimmingCharacters(in: .whitespaces)
        guard raw.hasPrefix("http://") || raw.hasPrefix("https://") else { return nil }
        return URL(string: raw)
    }

    var body: some View {
        if let url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit().frame(maxHeight: 360).clipShape(RoundedRectangle(cornerRadius: 6))
                case .failure:
                    Label("Image could not be loaded", systemImage: "photo.badge.exclamationmark")
                        .font(.caption).foregroundStyle(.secondary)
                default:
                    ProgressView().controlSize(.small).frame(height: 40)
                }
            }
        } else {
            Label("Image", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
        }
    }
}
