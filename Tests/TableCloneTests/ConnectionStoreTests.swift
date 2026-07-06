import Foundation
import Testing
@testable import TableClone

/// In-memory stand-in for the Keychain.
final class MockPasswordStore: PasswordStore, @unchecked Sendable {
    private var storage: [UUID: String] = [:]
    private let lock = NSLock()

    func password(for connectionID: UUID) -> String? {
        lock.lock(); defer { lock.unlock() }
        return storage[connectionID]
    }

    func setPassword(_ password: String, for connectionID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        storage[connectionID] = password
    }

    func deletePassword(for connectionID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        storage[connectionID] = nil
    }
}

@Suite @MainActor final class ConnectionStoreTests {
    private let directory: URL
    private let passwords = MockPasswordStore()

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConnectionStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() -> ConnectionStore {
        ConnectionStore(passwordStore: passwords, directory: directory)
    }

    @Test func saveAndReloadRoundTrip() throws {
        let store = makeStore()
        let config = ConnectionConfig(engine: .postgresql, name: "Prod", host: "db.example.com", username: "app")
        try store.save(config, password: "s3cret")

        // A brand-new store instance reads the same JSON back.
        let reloaded = makeStore()
        #expect(reloaded.connections.count == 1)
        #expect(reloaded.connections.first?.name == "Prod")
        #expect(reloaded.password(for: config) == "s3cret")
    }

    @Test func passwordNeverTouchesDisk() throws {
        let store = makeStore()
        try store.save(
            ConnectionConfig(engine: .mysql, name: "MyDB", username: "root"),
            password: "hunter2-very-secret"
        )
        let json = try String(
            contentsOf: directory.appendingPathComponent("connections.json"), encoding: .utf8
        )
        #expect(!json.contains("hunter2-very-secret"))
    }

    @Test func deleteRemovesPassword() throws {
        let store = makeStore()
        let config = ConnectionConfig(engine: .mysql, name: "Temp")
        try store.save(config, password: "pw")
        #expect(passwords.password(for: config.id) != nil)
        store.delete(config)
        #expect(store.connections.isEmpty)
        #expect(passwords.password(for: config.id) == nil)
    }

    @Test func duplicateCopiesPasswordUnderNewID() throws {
        let store = makeStore()
        let config = ConnectionConfig(engine: .postgresql, name: "Prod")
        try store.save(config, password: "pw")
        let copy = try store.duplicate(config)
        #expect(copy.id != config.id)
        #expect(copy.name == "Prod copy")
        #expect(passwords.password(for: copy.id) == "pw")
    }

    @Test func searchMatchesNameHostAndDatabase() throws {
        let store = makeStore()
        try store.save(ConnectionConfig(engine: .mysql, name: "Analytics", host: "10.0.0.9"), password: nil)
        try store.save(
            ConnectionConfig(engine: .postgresql, name: "Shop", host: "db.internal", database: "orders"),
            password: nil
        )

        #expect(store.search("analyt").map(\.name) == ["Analytics"])
        #expect(store.search("db.intern").map(\.name) == ["Shop"])
        #expect(store.search("orders").map(\.name) == ["Shop"])
        #expect(store.search("").count == 2)
    }

    @Test func favoritesAndRecents() throws {
        let store = makeStore()
        let a = ConnectionConfig(engine: .mysql, name: "A")
        let b = ConnectionConfig(engine: .sqlite, name: "B", filePath: "/tmp/b.sqlite")
        try store.save(a, password: nil)
        try store.save(b, password: nil)

        store.toggleFavorite(a)
        #expect(store.favorites.map(\.name) == ["A"])

        store.markUsed(b)
        #expect(store.recents.first?.name == "B")
        #expect(store.recentSQLiteFiles == ["/tmp/b.sqlite"])
    }
}
