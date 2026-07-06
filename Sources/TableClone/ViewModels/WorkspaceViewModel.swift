import Foundation
import Observation

/// One open tab in the workspace. The heavy lifting lives in ``TableViewerViewModel``;
/// the tab itself is identity + pin state.
@MainActor
@Observable
final class TableTab: Identifiable {
    let id = UUID()
    let sessionID: UUID
    let ref: TableRef
    var isPinned = false
    let viewer: TableViewerViewModel

    init(session: ConnectionSession, ref: TableRef) {
        self.sessionID = session.id
        self.ref = ref
        self.viewer = TableViewerViewModel(session: session, ref: ref)
    }
}

/// Multi-tab workspace: open/close/pin/reopen tabs, remember them between
/// launches (restored when their connection reconnects).
@MainActor
@Observable
final class WorkspaceViewModel {
    private(set) var tabs: [TableTab] = []
    var activeTabID: UUID?

    /// Descriptor used for "reopen closed tab" and cross-launch persistence.
    struct TabDescriptor: Codable, Hashable {
        var sessionID: UUID
        var ref: TableRef
    }

    private var recentlyClosed: [TabDescriptor] = []
    /// Tabs remembered for connections that are currently disconnected.
    private var pendingRestore: [TabDescriptor] = []

    private static let persistenceKey = "TableClone.openTabs"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.persistenceKey),
           let decoded = try? JSONDecoder().decode([TabDescriptor].self, from: data) {
            pendingRestore = decoded
        }
    }

    var activeTab: TableTab? {
        tabs.first { $0.id == activeTabID }
    }

    // MARK: - Opening

    /// Opens a table. Reuses an existing tab for the same table unless
    /// `inNewTab` is set.
    func openTable(_ ref: TableRef, session: ConnectionSession, inNewTab: Bool = false) {
        if !inNewTab, let existing = tabs.first(where: { $0.sessionID == session.id && $0.ref == ref }) {
            activeTabID = existing.id
            return
        }
        let tab = TableTab(session: session, ref: ref)
        tabs.append(tab)
        activeTabID = tab.id
        tab.viewer.loadIfNeeded()
        persist()
    }

    // MARK: - Closing

    func close(_ tab: TableTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        recentlyClosed.append(TabDescriptor(sessionID: tab.sessionID, ref: tab.ref))
        tabs.remove(at: index)
        if activeTabID == tab.id {
            activeTabID = tabs[safe: min(index, tabs.count - 1)]?.id
        }
        persist()
    }

    /// Closes all unpinned tabs.
    func closeAll() {
        for tab in tabs where !tab.isPinned {
            recentlyClosed.append(TabDescriptor(sessionID: tab.sessionID, ref: tab.ref))
        }
        tabs.removeAll { !$0.isPinned }
        if activeTab == nil { activeTabID = tabs.first?.id }
        persist()
    }

    func closeActiveTab() {
        if let activeTab { close(activeTab) }
    }

    /// Closes tabs belonging to a session (on disconnect/delete). When
    /// `rememberForRestore` they come back the next time the connection connects.
    func closeTabs(sessionID: UUID, rememberForRestore: Bool) {
        let affected = tabs.filter { $0.sessionID == sessionID }
        if rememberForRestore {
            pendingRestore.append(contentsOf: affected.map { TabDescriptor(sessionID: $0.sessionID, ref: $0.ref) })
        }
        tabs.removeAll { $0.sessionID == sessionID }
        if activeTab == nil { activeTabID = tabs.first?.id }
        persist(includePending: rememberForRestore)
    }

    // MARK: - Reopen / restore

    func reopenLastClosed(sessionProvider: (UUID) -> ConnectionSession?) {
        while let descriptor = recentlyClosed.popLast() {
            guard let session = sessionProvider(descriptor.sessionID), session.isConnected else { continue }
            openTable(descriptor.ref, session: session, inNewTab: true)
            return
        }
    }

    /// Reopens remembered tabs for a connection that just connected.
    func restoreTabs(for session: ConnectionSession) {
        let mine = pendingRestore.filter { $0.sessionID == session.id }
        guard !mine.isEmpty else { return }
        pendingRestore.removeAll { $0.sessionID == session.id }
        for descriptor in mine {
            openTable(descriptor.ref, session: session, inNewTab: true)
        }
    }

    // MARK: - Pinning

    func togglePin(_ tab: TableTab) {
        tab.isPinned.toggle()
        // Keep pinned tabs grouped at the leading edge.
        tabs.sort { $0.isPinned && !$1.isPinned }
    }

    // MARK: - Persistence

    private func persist(includePending: Bool = true) {
        var descriptors = tabs.map { TabDescriptor(sessionID: $0.sessionID, ref: $0.ref) }
        if includePending { descriptors += pendingRestore }
        if let data = try? JSONEncoder().encode(descriptors) {
            UserDefaults.standard.set(data, forKey: Self.persistenceKey)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
