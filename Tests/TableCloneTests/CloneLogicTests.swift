import Foundation
import Testing
@testable import TableClone

@Suite struct ClonePathTests {
    @Test func sameEngineAlwaysAllowed() {
        for engine in DatabaseEngine.allCases {
            #expect(engine.canClone(to: engine))
        }
    }

    @Test func sqlitePathsAllowed() {
        #expect(DatabaseEngine.mysql.canClone(to: .sqlite))
        #expect(DatabaseEngine.sqlite.canClone(to: .mysql))
        #expect(DatabaseEngine.postgresql.canClone(to: .sqlite))
        #expect(DatabaseEngine.sqlite.canClone(to: .postgresql))
    }

    @Test func mysqlPostgresPathsRejected() {
        #expect(!DatabaseEngine.mysql.canClone(to: .postgresql))
        #expect(!DatabaseEngine.postgresql.canClone(to: .mysql))
    }

    @Test func planValidationRejectsUnsupportedPath() {
        let plan = ClonePlan(
            sourceConnection: ConnectionConfig(engine: .mysql, name: "a"),
            destinationConnection: ConnectionConfig(engine: .postgresql, name: "b"),
            sourceTable: TableRef(name: "t"),
            destinationTable: TableRef(name: "t2"),
            options: CloneOptions(),
            estimatedRows: nil
        )
        #expect(plan.validationError != nil)
    }

    @Test func planValidationRejectsSelfClone() {
        let config = ConnectionConfig(engine: .sqlite, name: "db", filePath: "/tmp/x.sqlite")
        let plan = ClonePlan(
            sourceConnection: config,
            destinationConnection: config,
            sourceTable: TableRef(name: "t"),
            destinationTable: TableRef(name: "t"),
            options: CloneOptions(),
            estimatedRows: nil
        )
        #expect(plan.validationError != nil)
    }

    @Test func planValidationAcceptsRename() {
        let config = ConnectionConfig(engine: .sqlite, name: "db", filePath: "/tmp/x.sqlite")
        let plan = ClonePlan(
            sourceConnection: config,
            destinationConnection: config,
            sourceTable: TableRef(name: "t"),
            destinationTable: TableRef(name: "t_copy"),
            options: CloneOptions(),
            estimatedRows: nil
        )
        #expect(plan.validationError == nil)
    }
}

@Suite struct QueryPageTests {
    @Test func offsets() {
        #expect(QueryPage(pageIndex: 0, pageSize: 100).offset == 0)
        #expect(QueryPage(pageIndex: 3, pageSize: 250).offset == 750)
    }

    @Test func pageCount() {
        let page = QueryPage(pageIndex: 0, pageSize: 100)
        #expect(page.pageCount(totalRows: 0) == 1)
        #expect(page.pageCount(totalRows: 100) == 1)
        #expect(page.pageCount(totalRows: 101) == 2)
        #expect(page.pageCount(totalRows: 1000) == 10)
    }

    @Test func clampingAfterShrink() {
        // Page 9 of a table that now only fills 3 pages snaps to the last page.
        let page = QueryPage(pageIndex: 9, pageSize: 100)
        #expect(page.clamped(totalRows: 250).pageIndex == 2)
        #expect(page.clamped(totalRows: 0).pageIndex == 0)
    }
}

@Suite struct ForeignKeyParserTests {
    @Test func parsesSimpleConstraint() throws {
        let fk = try #require(PostgresClient.parseForeignKey(
            name: "orders_customer_fkey",
            definition: "FOREIGN KEY (customer_id) REFERENCES public.customers(id) ON DELETE CASCADE"
        ))
        #expect(fk.columns == ["customer_id"])
        #expect(fk.referencedTable == "customers")
        #expect(fk.referencedColumns == ["id"])
        #expect(fk.onDelete == "CASCADE")
        #expect(fk.onUpdate == nil)
    }

    @Test func parsesCompositeKeyAndRules() throws {
        let fk = try #require(PostgresClient.parseForeignKey(
            name: "fk2",
            definition: "FOREIGN KEY (a, b) REFERENCES other(x, y) ON UPDATE SET NULL ON DELETE RESTRICT"
        ))
        #expect(fk.columns == ["a", "b"])
        #expect(fk.referencedColumns == ["x", "y"])
        #expect(fk.onUpdate == "SET NULL")
        #expect(fk.onDelete == "RESTRICT")
    }
}

@Suite struct CloneProgressTests {
    @Test func fraction() {
        var progress = CloneProgress()
        #expect(progress.fraction == nil)
        progress.totalRows = 200
        progress.rowsCopied = 50
        #expect(progress.fraction == 0.25)
        progress.rowsCopied = 400 // estimate was low; cap at 1
        #expect(progress.fraction == 1)
    }
}
