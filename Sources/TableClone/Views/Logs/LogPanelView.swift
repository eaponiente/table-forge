import SwiftUI

/// Bottom log panel: connection events, SQL, clone progress, warnings, errors.
struct LogPanelView: View {
    @Environment(AppModel.self) private var model
    @State private var showExporter = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("Logs", systemImage: "text.alignleft")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    copyToPasteboard(model.logs.exportText)
                } label: {
                    Image(systemName: "doc.on.clipboard")
                }
                .help("Copy Logs")
                Button {
                    showExporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .help("Save Logs…")
                Button {
                    model.logs.clear()
                } label: {
                    Image(systemName: "trash")
                }
                .help("Clear Logs")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.bar)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.logs.entries) { entry in
                            LogRowView(entry: entry)
                                .id(entry.id)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .onChange(of: model.logs.entries.count) {
                    if let last = model.logs.entries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: TextDocument(text: model.logs.exportText),
            contentType: .plainText,
            defaultFilename: "tableclone-logs.txt"
        ) { _ in }
    }
}

private struct LogRowView: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: entry.level.symbolName)
                .font(.caption)
                .foregroundStyle(color)
                .frame(width: 14)
            Text(entry.timestamp, format: .dateTime.hour().minute().second())
                .font(.caption)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            if let connection = entry.connectionName {
                Text("[\(connection)]")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(entry.message)
                .font(.caption)
                .textSelection(.enabled)
                .foregroundStyle(entry.level == .error ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
        }
    }

    private var color: Color {
        switch entry.level {
        case .info: return .secondary
        case .sql: return .blue
        case .warning: return .orange
        case .error: return .red
        case .success: return .green
        }
    }
}
