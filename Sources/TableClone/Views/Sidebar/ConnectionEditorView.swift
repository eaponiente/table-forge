import SwiftUI
import UniformTypeIdentifiers

/// Sheet for creating or editing a connection, with inline "Test Connection".
struct ConnectionEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var editor: ConnectionEditorModel
    @State private var showFilePicker = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Engine", selection: $editor.config.engine) {
                        ForEach(DatabaseEngine.allCases) { engine in
                            Text(engine.displayName).tag(engine)
                        }
                    }
                    .onChange(of: editor.config.engine) { _, newEngine in
                        if let port = newEngine.defaultPort { editor.config.port = port }
                    }
                    TextField("Name", text: $editor.config.name, prompt: Text("My Database"))
                }

                if editor.config.engine == .sqlite {
                    sqliteSection
                } else {
                    networkSection
                }
            }
            .formStyle(.grouped)

            Divider()
            footer
        }
        .frame(width: 480, height: editor.config.engine == .sqlite ? 380 : 520)
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.data, .sqliteFile],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                editor.config.filePath = url.path
                if editor.config.name.isEmpty {
                    editor.config.name = url.deletingPathExtension().lastPathComponent
                }
            }
        }
    }

    @ViewBuilder private var sqliteSection: some View {
        Section("Database File") {
            HStack {
                Text(editor.config.filePath.isEmpty
                     ? "No file selected"
                     : (editor.config.filePath as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(editor.config.filePath.isEmpty ? .secondary : .primary)
                Spacer()
                Button("Choose…") { showFilePicker = true }
            }
            if !model.store.recentSQLiteFiles.isEmpty {
                Menu("Recent Files") {
                    ForEach(model.store.recentSQLiteFiles, id: \.self) { path in
                        Button((path as NSString).abbreviatingWithTildeInPath) {
                            editor.config.filePath = path
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var networkSection: some View {
        Section("Server") {
            TextField("Host", text: $editor.config.host, prompt: Text("localhost"))
            TextField("Port", value: $editor.config.port, format: .number.grouping(.never))
            TextField(
                "Default Database",
                text: $editor.config.database,
                prompt: Text(editor.config.engine == .postgresql ? "postgres (optional)" : "optional")
            )
        }
        Section("Authentication") {
            TextField("Username", text: $editor.config.username)
            SecureField("Password", text: $editor.password)
            Picker("SSL/TLS", selection: $editor.config.sslMode) {
                ForEach(SSLMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Test Connection") { editor.test() }
                .disabled(editor.testState == .testing)

            switch editor.testState {
            case .idle:
                EmptyView()
            case .testing:
                ProgressView().controlSize(.small)
            case .success:
                Label("Connection succeeded", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            case .failure(let message):
                Label(message, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
                    .lineLimit(2)
                    .help(message)
            }

            Spacer()

            if let saveError = editor.saveError {
                Text(saveError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                if editor.save() { dismiss() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!editor.canSave)
        }
        .padding(12)
    }
}

private extension UTType {
    static var sqliteFile: UTType {
        UTType(filenameExtension: "sqlite") ?? .data
    }
}
