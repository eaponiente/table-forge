import Foundation

/// Production factory: maps a saved config onto the right driver.
struct DefaultDatabaseClientFactory: DatabaseClientFactory {
    func makeClient(config: ConnectionConfig, password: String?) throws -> any DatabaseClient {
        switch config.engine {
        case .sqlite:
            return SQLiteClient(path: config.filePath)
        case .mysql:
            return MySQLClient(
                host: config.host,
                port: config.port,
                username: config.username,
                password: password,
                database: config.database,
                sslMode: config.sslMode
            )
        case .postgresql:
            return PostgresClient(
                host: config.host,
                port: config.port,
                username: config.username,
                password: password,
                database: config.database,
                sslMode: config.sslMode
            )
        }
    }
}
