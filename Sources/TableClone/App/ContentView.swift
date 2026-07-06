import SwiftUI

/// Main window: sidebar (connections + explorer), workspace (tabs), log panel.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
        } detail: {
            VSplitView {
                WorkspaceView()
                    .frame(minHeight: 280)
                    .layoutPriority(1)
                if model.showLogPanel {
                    LogPanelView()
                        .frame(minHeight: 110, idealHeight: 170, maxHeight: 320)
                }
            }
        }
        .navigationTitle("Table Clone")
        // Bring the window forward when launched via `swift run`.
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
        .toolbar {
            ToolbarItemGroup {
                Button {
                    model.beginNewConnection(engine: .postgresql)
                } label: {
                    Label("New Connection", systemImage: "plus")
                }
                .help("New Connection (⌘N)")

                Button {
                    model.showLogPanel.toggle()
                } label: {
                    Label("Logs", systemImage: "text.alignleft")
                }
                .help("Toggle Log Panel (⇧⌘L)")
            }
        }
        .sheet(item: $model.editingConnection) { config in
            ConnectionEditorView(
                editor: ConnectionEditorModel(config: config, isNew: model.editingIsNew, app: model)
            )
        }
        .sheet(item: $model.cloneViewModel) { viewModel in
            CloneSheetView(viewModel: viewModel)
        }
        .sheet(item: $model.inspectedTable) { details in
            TableInfoSheet(details: details)
        }
        .alert(
            model.presentedError?.title ?? "Error",
            isPresented: Binding(
                get: { model.presentedError != nil },
                set: { if !$0 { model.presentedError = nil } }
            ),
            presenting: model.presentedError
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text([error.message, error.suggestion].compactMap { $0 }.joined(separator: "\n\n"))
        }
    }
}

extension TableDetails: Identifiable {
    var id: String { "\(ref.database)/\(ref.schema)/\(ref.name)" }
}
