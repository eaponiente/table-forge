import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Read-only SQL viewer with lightweight syntax highlighting, copy, and
/// save-to-file.
struct SQLPreviewView: View {
    let sql: String
    @State private var showExporter = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView([.vertical, .horizontal]) {
                Text(SQLHighlighter.highlight(sql))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor))

            Divider()
            HStack {
                Button {
                    copyToPasteboard(sql)
                } label: {
                    Label("Copy SQL", systemImage: "doc.on.clipboard")
                }
                Button {
                    showExporter = true
                } label: {
                    Label("Save to File…", systemImage: "square.and.arrow.down")
                }
                Spacer()
            }
            .controlSize(.small)
            .padding(8)
        }
        .fileExporter(
            isPresented: $showExporter,
            document: TextDocument(text: sql),
            contentType: .plainText,
            defaultFilename: "clone.sql"
        ) { _ in }
    }
}

/// Plain-text `FileDocument` used by SQL/log exporters.
struct TextDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// Regex-based highlighter — good enough for generated DDL/DML previews.
enum SQLHighlighter {
    private static let keywords: Set<String> = [
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "CREATE", "TABLE",
        "DROP", "ALTER", "ADD", "CONSTRAINT", "PRIMARY", "KEY", "FOREIGN",
        "REFERENCES", "UNIQUE", "INDEX", "ON", "NOT", "NULL", "DEFAULT", "IF",
        "EXISTS", "AND", "OR", "ORDER", "BY", "LIMIT", "OFFSET", "AS", "CASCADE",
        "SET", "UPDATE", "DELETE", "RESTRICT", "ACTION", "ENGINE", "AUTO_INCREMENT",
        "GENERATED", "ALWAYS", "IDENTITY", "AUTOINCREMENT",
    ]

    static func highlight(_ sql: String) -> AttributedString {
        var result = AttributedString()
        for line in sql.components(separatedBy: "\n") {
            var attributedLine: AttributedString
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("--") {
                attributedLine = AttributedString(line)
                attributedLine.foregroundColor = .secondary
            } else {
                attributedLine = highlightLine(line)
            }
            result += attributedLine + AttributedString("\n")
        }
        return result
    }

    private static func highlightLine(_ line: String) -> AttributedString {
        var result = AttributedString()
        var current = ""
        var inString = false

        func flush() {
            guard !current.isEmpty else { return }
            var piece = AttributedString(current)
            if inString {
                piece.foregroundColor = NSColor.systemRed
            } else if keywords.contains(current.uppercased()) {
                piece.foregroundColor = NSColor.systemBlue
                piece.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .semibold)
            } else if Double(current) != nil {
                piece.foregroundColor = NSColor.systemPurple
            }
            result += piece
            current = ""
        }

        for character in line {
            if character == "'" {
                if inString {
                    current.append(character)
                    flush()
                    inString = false
                } else {
                    flush()
                    inString = true
                    current.append(character)
                }
            } else if inString {
                current.append(character)
            } else if character.isLetter || character.isNumber || character == "_" {
                current.append(character)
            } else {
                flush()
                result += AttributedString(String(character))
            }
        }
        flush()
        return result
    }
}
