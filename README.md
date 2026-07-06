# Table Clone

A native macOS database tool built with Swift and SwiftUI, focused on a fast,
polished workflow for **connecting to databases, browsing schemas and tables,
viewing data across multiple tabs, and reliably cloning tables** — including
across engines (MySQL ↔ SQLite, PostgreSQL ↔ SQLite).

Supported engines: **MySQL**, **PostgreSQL**, **SQLite**. Nothing else, by design.

## Features

### Connection manager
- Create, edit, duplicate, delete, and favorite connections
- Test Connection before saving
- Search saved connections; recent connections and recent SQLite files
- Passwords stored **only** in the macOS Keychain (never on disk)
- SSL/TLS for MySQL/PostgreSQL: disabled, required (verified), or required
  trusting any certificate
- Live status per connection: disconnected / connecting / connected / failed

### Database explorer
- Tree per connection: databases → schemas (PostgreSQL) → tables & views
- Views are marked and read-only; tables show estimated row count, size and
  storage engine (where the catalog provides them cheaply)
- Instant table filter, per-scope refresh, expand/collapse
- Right-click a table: View Data, Open in New Tab, View Structure,
  Clone Table…, Refresh, Copy Table Name, Show Table Information

### Multi-tab workspace
- Open any number of tables in tabs; double-click a table to open it
- Pin, close, close-all (pinned survive), reopen recently closed (⇧⌘T)
- Tabs are restored across launches when their connection reconnects
- Each tab keeps its own pagination, sort, filter, selection and scroll position

### Table viewer
- Paginated loading with adjustable page size (50–1000 rows)
- Click a column header to sort server-side; filter rows via a
  substring search across columns (server-side, engine-appropriate)
- Total row count, NULL styling, typed rendering for numbers, booleans,
  dates and binary blobs; long text is truncated with a hover preview
- Info panel: schema, row count, storage size, primary key, columns,
  indexes, foreign keys

### Table cloning
- Modes: structure only, data only, structure + data
- Destinations: same database, another database (same engine), another
  schema (PostgreSQL), a different connection, with a new table name
- Supported paths: MySQL→MySQL, PostgreSQL→PostgreSQL, SQLite→SQLite,
  MySQL↔SQLite, PostgreSQL↔SQLite. **MySQL↔PostgreSQL is intentionally
  unsupported** (lossless type mapping between the two is out of scope).
- Options: copy primary keys / indexes / foreign keys (same-engine only),
  drop destination if exists, create destination if missing, batch size
- Read-only **SQL preview** with syntax highlighting, copy, and save-to-file
  before anything runs
- Confirmation summary (source, destination, mode, estimated rows), then live
  progress: phase, rows copied, percentage, elapsed, estimated remaining —
  and cancellation between batches
- Data streams in bounded batches, so memory stays flat on large tables

### Logging & errors
- Bottom log panel: connection events, SQL, clone progress, warnings, errors
- Clear, copy, or save logs as a text file
- Driver errors are translated into plain-language messages with concrete
  recovery suggestions (auth failures, missing tables, existing destinations,
  file permissions, network interruptions, …)

Dark Mode, Light Mode, keyboard shortcuts (⌘N new connection, ⌘W/⇧⌘T tabs,
⌘R refresh, ⌘I table info, ⇧⌘D clone, ⇧⌘L logs), empty states and loading
indicators throughout.

## Building

Requirements: **macOS 15+**, **Swift 6.0+ toolchain** (Xcode 16+, or just the
Command Line Tools — the app builds with either).

```sh
# Run from source
swift run

# Run the tests (48 unit + integration tests)
./scripts/test.sh          # wraps `swift test`; handles CLT-only setups

# Build a double-clickable app bundle at build/TableClone.app
./scripts/make-app.sh
open build/TableClone.app
```

To work in Xcode, just open the package: `open Package.swift` (or
File ▸ Open… the project folder). The `TableClone` scheme runs the app.

> **Note (Command Line Tools only):** the CLT does not ship XCTest, so
> `scripts/test.sh` runs the suite on Swift Testing with the framework path
> the CLT needs. With full Xcode, plain `swift test` also works.

## Usage

1. **Create a connection** — ⌘N or the toolbar “+”. Pick MySQL, PostgreSQL,
   or SQLite; for SQLite choose the database file. Use **Test Connection**,
   then Save. The password goes to your login Keychain.
2. **Connect** — double-click the connection in the sidebar. The explorer
   expands into databases, schemas and tables.
3. **Browse data** — double-click a table (or right-click ▸ View Data).
   Filter, sort by clicking headers, page through rows, and open the info
   panel (⌘I) for structure details.
4. **Clone a table** — right-click ▸ Clone Table… (or ⇧⌘D). Choose the
   destination connection/database/schema/name, pick what to copy, review
   the generated SQL, then Start Clone. Watch progress and cancel anytime.
5. **Logs** — ⇧⌘L toggles the log panel; save or copy the session log from
   its toolbar.

## Architecture

MVVM + repository pattern with constructor-injected dependencies, Swift
Concurrency throughout (actors for drivers, `@MainActor` for UI state).

```
Sources/TableClone/
├── App/               Entry point, main window, menu commands
├── Models/            Engine-agnostic value types (ConnectionConfig, TableRef,
│                      ColumnInfo, DBValue, ClonePlan, CloneProgress, …)
├── Services/
│   ├── Database/      The abstraction layer:
│   │                  • DatabaseClient protocol — one live session, any engine
│   │                  • MySQLClient (MySQLNIO), PostgresClient (PostgresNIO),
│   │                    SQLiteClient (system libsqlite3), all actors
│   │                  • SQLDialect / TypeMapper / SQLGenerator — pure,
│   │                    unit-tested SQL + type mapping for cloning
│   ├── Cloning/       CloneService: stream source → batch-insert destination
│   ├── Keychain/      PasswordStore protocol + Keychain implementation
│   ├── Storage/       ConnectionStore: JSON persistence (no secrets)
│   └── Logging/       LogService feeding the log panel
├── ViewModels/        AppModel (composition root), ConnectionSession,
│                      WorkspaceViewModel, TableViewerViewModel, CloneViewModel
└── Views/             SwiftUI: sidebar/explorer, tabbed workspace, data grid,
                       clone sheet, SQL preview, log panel
Tests/TableCloneTests/ Dialect/generator/type-mapping unit tests, clone-path
                       validation, pagination, connection store (mock
                       keychain), and SQLite end-to-end integration tests
```

Design notes:

- **`DBValue` is the pivot.** Every driver decodes into the same value enum
  and all INSERT generation encodes out of it — that one seam is what makes
  cross-engine cloning a single code path in `CloneService`.
- **Same-engine clones preserve fidelity** (raw column types, defaults,
  storage engine); **cross-engine clones map** through a generic type system
  with engine-appropriate choices (e.g. text PKs become `VARCHAR(255)` on
  MySQL, temporals become TEXT on SQLite).
- **Streaming with bounded memory:** SQLite steps its cursor, PostgreSQL
  consumes the async row sequence, MySQL pages with keyed LIMIT/OFFSET
  batches; the destination writes multi-row INSERTs per batch.
- **Deadlock safety:** cloning within one PostgreSQL connection would
  interleave a streaming SELECT with INSERTs on the same wire, so the clone
  opens a dedicated destination connection in that case. SQLite same-file
  clones share one serialized handle on purpose.
- **Secrets:** `ConnectionConfig` has no password field at all; the Keychain
  item is keyed by the connection's UUID. Tests assert passwords never land
  in the JSON store.

## Limitations (deliberate MVP scope)

- Read-only: no editing of rows or DDL beyond the clone workflow
- Views are browsable but never cloned as tables with data-only mode caveats
- Cross-engine clones don't carry foreign keys or column defaults
  (rarely translatable); the UI disables/labels these options accordingly
- MySQL ↔ PostgreSQL cloning is not offered
