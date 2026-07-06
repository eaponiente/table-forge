import Foundation
import Testing
@testable import TableClone

/// End-to-end tests against real temporary SQLite files: the full
/// browse → page → filter → clone pipeline without any mocking.
@Suite final class SQLiteIntegrationTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TableCloneTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeDatabase(named name: String) async throws -> SQLiteClient {
        let path = directory.appendingPathComponent(name).path
        FileManager.default.createFile(atPath: path, contents: nil)
        let client = SQLiteClient(path: path)
        try await client.connect()
        return client
    }

    private func seedPeople(_ client: SQLiteClient, rows: Int) async throws {
        try await client.execute("""
            CREATE TABLE people (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                score REAL,
                photo BLOB
            );
            CREATE INDEX idx_people_name ON people (name);
            """)
        for i in 1...rows {
            try await client.execute(
                "INSERT INTO people (name, score, photo) VALUES ('person\(i)', \(Double(i)) / 2, X'AB')"
            )
        }
    }

    @Test func browseAndDetails() async throws {
        let client = try await makeDatabase(named: "a.sqlite")
        try await seedPeople(client, rows: 5)

        let tables = try await client.listTables(database: "main", schema: "")
        #expect(tables.map(\.ref.name) == ["people"])

        let details = try await client.tableDetails(TableRef(name: "people"))
        #expect(details.columns.map(\.name) == ["id", "name", "score", "photo"])
        #expect(details.primaryKeyColumns == ["id"])
        #expect(details.columns[0].isAutoIncrement)
        #expect(details.rowCount == 5)
        #expect(details.indexes.contains { $0.name == "idx_people_name" })
        await client.disconnect()
    }

    @Test func paginationSortAndFilter() async throws {
        let client = try await makeDatabase(named: "b.sqlite")
        try await seedPeople(client, rows: 25)
        let ref = TableRef(name: "people")
        let details = try await client.tableDetails(ref)

        // Page 2 of 10, sorted descending by id: ids 15...6.
        let page = try await client.fetchPage(
            ref,
            columns: details.columns,
            page: QueryPage(pageIndex: 1, pageSize: 10),
            sort: RowSort(column: "id", ascending: false),
            filter: nil
        )
        #expect(page.rows.count == 10)
        #expect(page.rows.first?.values[0] == .integer(15))

        let filtered = try await client.rowCount(ref, filter: RowFilter(text: "person2"))
        // person2, person20…person25
        #expect(filtered == 7)
        await client.disconnect()
    }

    @Test func cloneStructureAndDataBetweenFiles() async throws {
        let source = try await makeDatabase(named: "src.sqlite")
        try await seedPeople(source, rows: 42)
        let destination = try await makeDatabase(named: "dst.sqlite")

        let plan = ClonePlan(
            sourceConnection: ConnectionConfig(engine: .sqlite, name: "src", filePath: "src"),
            destinationConnection: ConnectionConfig(engine: .sqlite, name: "dst", filePath: "dst"),
            sourceTable: TableRef(name: "people"),
            destinationTable: TableRef(name: "people"),
            options: CloneOptions(),
            estimatedRows: 42
        )

        let summary = try await CloneService().run(
            plan: plan, source: source, destination: destination
        ) { _ in }

        #expect(summary.rowsCopied == 42)
        let count = try await destination.rowCount(TableRef(name: "people"), filter: nil)
        #expect(count == 42)

        // Structure survived: PK + secondary index, blob data intact.
        let details = try await destination.tableDetails(TableRef(name: "people"))
        #expect(details.primaryKeyColumns == ["id"])
        #expect(details.indexes.contains { $0.name == "people_idx_people_name" })
        let firstRow = try await destination.fetchPage(
            TableRef(name: "people"), columns: details.columns,
            page: QueryPage(pageIndex: 0, pageSize: 1),
            sort: RowSort(column: "id", ascending: true), filter: nil
        ).rows[0]
        #expect(firstRow.values[3] == .blob(Data([0xAB])))

        await source.disconnect()
        await destination.disconnect()
    }

    @Test func cloneWithinSameFile() async throws {
        let client = try await makeDatabase(named: "same.sqlite")
        try await seedPeople(client, rows: 10)

        let config = ConnectionConfig(engine: .sqlite, name: "db", filePath: "same")
        let plan = ClonePlan(
            sourceConnection: config,
            destinationConnection: config,
            sourceTable: TableRef(name: "people"),
            destinationTable: TableRef(name: "people_copy"),
            options: CloneOptions(),
            estimatedRows: 10
        )
        let summary = try await CloneService().run(plan: plan, source: client, destination: client) { _ in }
        #expect(summary.rowsCopied == 10)
        let count = try await client.rowCount(TableRef(name: "people_copy"), filter: nil)
        #expect(count == 10)
        await client.disconnect()
    }

    @Test func cloneRefusesExistingDestinationWithoutDrop() async throws {
        let client = try await makeDatabase(named: "exists.sqlite")
        try await seedPeople(client, rows: 3)
        try await client.execute("CREATE TABLE people_copy (id INTEGER)")

        let config = ConnectionConfig(engine: .sqlite, name: "db", filePath: "exists")
        let plan = ClonePlan(
            sourceConnection: config,
            destinationConnection: config,
            sourceTable: TableRef(name: "people"),
            destinationTable: TableRef(name: "people_copy"),
            options: CloneOptions(),
            estimatedRows: 3
        )
        await #expect {
            _ = try await CloneService().run(plan: plan, source: client, destination: client) { _ in }
        } throws: { error in
            guard let dbError = error as? DatabaseError, case .tableAlreadyExists = dbError else {
                return false
            }
            return true
        }

        // With drop enabled it succeeds.
        var options = CloneOptions()
        options.dropDestinationIfExists = true
        let retryPlan = ClonePlan(
            sourceConnection: config, destinationConnection: config,
            sourceTable: TableRef(name: "people"),
            destinationTable: TableRef(name: "people_copy"),
            options: options, estimatedRows: 3
        )
        let summary = try await CloneService().run(plan: retryPlan, source: client, destination: client) { _ in }
        #expect(summary.rowsCopied == 3)
        await client.disconnect()
    }

    @Test func missingFileProducesFriendlyError() async throws {
        let client = SQLiteClient(path: directory.appendingPathComponent("nope.sqlite").path)
        await #expect {
            try await client.connect()
        } throws: { error in
            guard let dbError = error as? DatabaseError, case .fileNotFound = dbError else {
                return false
            }
            return dbError.recoverySuggestion != nil
        }
    }
}
