import AppKit
import SwiftUI
import QuillFS
import QuillWorkspace

/// Names that finish the wikilink or word at the caret.
struct CompletionList: View {
    static let rowHeight: CGFloat = 26
    static let padding: CGFloat = 5

    var names: [String]
    var selection: Int
    var text: Color
    var background: Color
    var accent: Color
    var choose: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    Button { choose(name) } label: {
                        Text(name)
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .foregroundStyle(text)
                            .padding(.horizontal, 9)
                            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(
                        index == selection ? accent.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                }
            }
            .padding(Self.padding)
        }
        .scrollIndicators(.never)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: QuillMetrics.panelRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: QuillMetrics.panelRadius, style: .continuous)
                .strokeBorder(text.opacity(0.12), lineWidth: 1)
        )
    }
}

struct UnsavedSheet: View {
    var message: String
    var onSave: () -> Void
    var onDiscard: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message.isEmpty ? NavigationGuard.unsavedMessage : message)
                .font(.headline)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Don't Save", action: onDiscard)
                    .keyboardShortcut("d", modifiers: .command)
                Button("Save", action: onSave)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct ConfirmSheet: View {
    var ops: [FSOperation]
    var warning: String
    var onConfirm: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Apply filesystem changes?")
                .font(.headline)
            Text(warning.isEmpty ? "Deletes go to the Trash." : warning)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            List {
                ForEach(Array(ops.enumerated()), id: \.offset) { _, op in
                    Text(op.summary)
                        .font(.system(.body, design: .monospaced))
                }
            }
            .frame(minHeight: 120)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Apply") { onConfirm() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 320)
    }
}

