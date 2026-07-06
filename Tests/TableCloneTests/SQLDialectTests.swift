import Foundation
import Testing
@testable import TableClone

@Suite struct SQLDialectTests {
    let mysql = SQLDialect(engine: .mysql)
    let postgres = SQLDialect(engine: .postgresql)
    let sqlite = SQLDialect(engine: .sqlite)

    // MARK: Identifier quoting

    @Test func quoting() {
        #expect(mysql.quote("users") == "`users`")
        #expect(postgres.quote("users") == "\"users\"")
        #expect(sqlite.quote("users") == "\"users\"")
    }

    @Test func quotingEscapesEmbeddedQuotes() {
        #expect(mysql.quote("we`ird") == "`we``ird`")
        #expect(postgres.quote("we\"ird") == "\"we\"\"ird\"")
    }

    @Test func qualifiedNames() {
        let ref = TableRef(database: "shop", schema: "public", name: "orders")
        #expect(mysql.qualifiedName(ref) == "`shop`.`orders`")
        #expect(postgres.qualifiedName(ref) == "\"public\".\"orders\"")
        #expect(sqlite.qualifiedName(ref) == "\"orders\"")
    }

    // MARK: Literals

    @Test func stringLiteralEscaping() {
        #expect(sqlite.literal(.text("it's")) == "'it''s'")
        #expect(postgres.literal(.text("it's")) == "'it''s'")
        // MySQL also escapes backslashes.
        #expect(mysql.literal(.text(#"a\b'c"#)) == #"'a\\b''c'"#)
    }

    @Test func nullAndNumericLiterals() {
        #expect(mysql.literal(.null) == "NULL")
        #expect(mysql.literal(.integer(42)) == "42")
        #expect(postgres.literal(.real(1.5)) == "1.5")
        #expect(sqlite.literal(.decimal("123.456")) == "123.456")
    }

    @Test func nonFiniteRealsBecomeNull() {
        #expect(mysql.literal(.real(.nan)) == "NULL")
        #expect(postgres.literal(.real(.infinity)) == "NULL")
    }

    @Test func malformedDecimalFallsBackToQuotedString() {
        // A decimal carrying non-numeric text must not be emitted bare.
        #expect(sqlite.literal(.decimal("12; DROP TABLE x")) == "'12; DROP TABLE x'")
    }

    @Test func booleanLiterals() {
        #expect(postgres.literal(.boolean(true)) == "TRUE")
        #expect(mysql.literal(.boolean(true)) == "1")
        #expect(sqlite.literal(.boolean(false)) == "0")
    }

    @Test func blobLiterals() {
        let data = Data([0xDE, 0xAD])
        #expect(mysql.literal(.blob(data)) == "X'dead'")
        #expect(sqlite.literal(.blob(data)) == "X'dead'")
        #expect(postgres.literal(.blob(data)) == "'\\xdead'::bytea")
    }

    // MARK: Cross-engine type mapping

    @Test func textPrimaryKeyGetsBoundedTypeOnMySQL() {
        #expect(mysql.columnType(for: .text, isPrimaryKey: true) == "VARCHAR(255)")
        #expect(mysql.columnType(for: .text, isPrimaryKey: false) == "TEXT")
    }

    @Test func sqliteMapsTemporalToText() {
        #expect(sqlite.columnType(for: .datetime, isPrimaryKey: false) == "TEXT")
        #expect(sqlite.columnType(for: .boolean, isPrimaryKey: false) == "INTEGER")
    }
}

@Suite struct TypeMapperTests {
    @Test func mysqlMapping() {
        #expect(TypeMapper.generic(forMySQL: "int(11) unsigned") == .integer)
        #expect(TypeMapper.generic(forMySQL: "tinyint(1)") == .boolean)
        #expect(TypeMapper.generic(forMySQL: "tinyint(4)") == .integer)
        #expect(TypeMapper.generic(forMySQL: "VARCHAR(255)") == .text)
        #expect(TypeMapper.generic(forMySQL: "decimal(10,2)") == .decimal)
        #expect(TypeMapper.generic(forMySQL: "longblob") == .blob)
        #expect(TypeMapper.generic(forMySQL: "datetime") == .datetime)
        #expect(TypeMapper.generic(forMySQL: "json") == .json)
        #expect(TypeMapper.generic(forMySQL: "geometry") == .unknown)
    }

    @Test func postgresMapping() {
        #expect(TypeMapper.generic(forPostgres: "bigint") == .integer)
        #expect(TypeMapper.generic(forPostgres: "character varying(120)") == .text)
        #expect(TypeMapper.generic(forPostgres: "double precision") == .real)
        #expect(TypeMapper.generic(forPostgres: "timestamp with time zone") == .datetime)
        #expect(TypeMapper.generic(forPostgres: "uuid") == .uuid)
        #expect(TypeMapper.generic(forPostgres: "bytea") == .blob)
        #expect(TypeMapper.generic(forPostgres: "numeric(12,4)") == .decimal)
    }

    @Test func sqliteAffinityRules() {
        #expect(TypeMapper.generic(forSQLite: "INTEGER") == .integer)
        #expect(TypeMapper.generic(forSQLite: "MEDIUMINT") == .integer)
        #expect(TypeMapper.generic(forSQLite: "NVARCHAR(80)") == .text)
        #expect(TypeMapper.generic(forSQLite: "BLOB") == .blob)
        #expect(TypeMapper.generic(forSQLite: "DOUBLE") == .real)
        #expect(TypeMapper.generic(forSQLite: "") == .unknown)
    }
}
