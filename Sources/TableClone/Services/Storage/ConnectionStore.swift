import Foundation
import Observation

/// Repository for saved connections.
///
/// Configs persist as JSON in Application Support; passwords go through the
/// injected ``PasswordStore`` (the Keychain in production) and never touch
/// the JSON file. Recent SQLite files are tracked here too.
@MainActor
@Observable
final class ConnectionStore {
    private(set) var connections: [ConnectionConfig] = []
    private(set) var recentSQLiteFiles: [String] = []

    private let passwordStore: any PasswordStore
    private let fileURL: URL
    private let recentsURL: URL

    init(passwordStore: any PasswordStore, directory: URL? = nil) {
        self.passwordStore = passwordStore
        let dir = directory ?? Self.defaultDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("connections.json")
        self.recentsURL = dir.appendingPathComponent("recent-sqlite-files.json")
        load()
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("TableClone", isDirectory: true)
    }

    // MARK: - Queries

    var favorites: [ConnectionConfig] {
        connections.filter(\.isFavorite).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Most recently used connections, newest first.
    var recents: [ConnectionConfig] {
        connections
            .filter { $0.lastUsedAt != nil }
            .sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
            .prefix(5)
            .map { $0 }
    }

    func search(_ text: String) -> [ConnectionConfig] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let all = connections.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        guard !trimmed.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.host.localizedCaseInsensitiveContains(trimmed)
                || $0.database.localizedCaseInsensitiveContains(trimmed)
                || $0.filePath.localizedCaseInsensitiveContains(trimmed)
        }
    }

    func connection(id: UUID) -> ConnectionConfig? {
        connections.first { $0.id == id }
    }

    func password(for config: ConnectionConfig) -> String? {
        passwordStore.password(for: config.id)
    }

    // MARK: - Mutations

    func save(_ config: ConnectionConfig, password: String?) throws {
        if let index = connections.firstIndex(where: { $0.id == config.id }) {
            connections[index] = config
        } else {
            connections.append(config)
        }
        if let password, !password.isEmpty {
            try passwordStore.setPassword(password, for: config.id)
        }
        persist()
    }

    func delete(_ config: ConnectionConfig) {
        connections.removeAll { $0.id == config.id }
        try? passwordStore.deletePassword(for: config.id)
        persist()
    }

    func duplicate(_ config: ConnectionConfig) throws -> ConnectionConfig {
        let copy = config.duplicated()
        connections.append(copy)
        if let password = passwordStore.password(for: config.id) {
            try passwordStore.setPassword(password, for: copy.id)
        }
        persist()
        return copy
    }

    func toggleFavorite(_ config: ConnectionConfig) {
        guard let index = connections.firstIndex(where: { $0.id == config.id }) else { return }
        connections[index].isFavorite.toggle()
        persist()
    }

    func markUsed(_ config: ConnectionConfig) {
        guard let index = connections.firstIndex(where: { $0.id == config.id }) else { return }
        connections[index].lastUsedAt = .now
        if config.engine == .sqlite, !config.filePath.isEmpty {
            recentSQLiteFiles.removeAll { $0 == config.filePath }
            recentSQLiteFiles.insert(config.filePath, at: 0)
            recentSQLiteFiles = Array(recentSQLiteFiles.prefix(10))
        }
        persist()
    }

    // MARK: - Persistence

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder.store.decode([ConnectionConfig].self, from: data) {
            connections = decoded
        }
        if let data = try? Data(contentsOf: recentsURL),
           let decoded = try? JSONDecoder.store.decode([String].self, from: data) {
            recentSQLiteFiles = decoded
        }
    }

    private func persist() {
        do {
            try JSONEncoder.store.encode(connections).write(to: fileURL, options: .atomic)
            try JSONEncoder.store.encode(recentSQLiteFiles).write(to: recentsURL, options: .atomic)
        } catch {
            // Persistence failures are non-fatal; connections stay usable in-memory.
            NSLog("TableClone: failed to persist connections: \(error)")
        }
    }
}

private extension JSONEncoder {
    static let store: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
}

private extension JSONDecoder {
    static let store: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
