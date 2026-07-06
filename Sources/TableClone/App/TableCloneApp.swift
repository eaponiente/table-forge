import SwiftUI

@main
struct TableCloneApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 600)
        }
        .windowToolbarStyle(.unified)
        .commands {
            AppCommands(model: model)
        }
    }
}

/// Menu bar items and their keyboard shortcuts.
struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Menu("New Connection") {
                ForEach(DatabaseEngine.allCases) { engine in
                    Button(engine.displayName) {
                        model.beginNewConnection(engine: engine)
                    }
                }
            }
            Button("New Connection…") {
                model.beginNewConnection(engine: .postgresql)
            }
            .keyboardShortcut("n", modifiers: .command)
        }

        CommandGroup(after: .newItem) {
            Divider()
            Button("Close Tab") {
                model.workspace.closeActiveTab()
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(model.workspace.activeTab == nil)

            Button("Close All Tabs") {
                model.workspace.closeAll()
            }
            .keyboardShortcut("w", modifiers: [.command, .option])
            .disabled(model.workspace.tabs.isEmpty)

            Button("Reopen Closed Tab") {
                model.workspace.reopenLastClosed { model.session(for: $0) }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
        }

        CommandMenu("Table") {
            Button("Refresh") {
                model.workspace.activeTab?.viewer.refresh()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.workspace.activeTab == nil)

            Button("Show Table Information") {
                model.workspace.activeTab?.viewer.showInfoPanel.toggle()
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(model.workspace.activeTab == nil)

            Divider()

            Button("Clone Table…") {
                if let tab = model.workspace.activeTab,
                   let session = model.session(for: tab.sessionID) {
                    model.beginClone(of: tab.ref, from: session)
                }
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(model.workspace.activeTab == nil)
        }

        CommandGroup(after: .toolbar) {
            Button(model.showLogPanel ? "Hide Log Panel" : "Show Log Panel") {
                model.showLogPanel.toggle()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
        }
    }
}
