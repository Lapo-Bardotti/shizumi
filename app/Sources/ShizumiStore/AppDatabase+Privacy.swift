import Foundation
import GRDB
import ShizumiCore

/// What an export wrote, for the screen and the tests.
public struct DataExport: Sendable {
    public var folder: URL
    /// Rows per table, every table the person owns.
    public var tables: [String: Int]
    public var fileCount: Int
}

/// What the database knew about secrets kept elsewhere, so they can go too.
public struct ErasedData: Sendable {
    /// Names of the Keychain items of GitHub connections.
    public var credentialReferences: [String]
}

// MARK: - Export and erase everything

extension AppDatabase {
    /// Tables that hold the person's data: every table except SQLite's own, the migration record, and the
    /// full-text indexes, which are rebuilt from their tables and travel inside the database copy.
    public func ownedTables() throws -> [String] {
        try read { db in try Self.ownedTables(db) }
    }

    static func ownedTables(_ db: Database) throws -> [String] {
        let virtual = try String.fetchAll(
            db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND sql LIKE 'CREATE VIRTUAL TABLE%'")
        return try String.fetchAll(
            db,
            sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'
                ORDER BY name
                """
        ).filter { name in !virtual.contains { name == $0 || name.hasPrefix($0 + "_") } }
    }

    /// Rows per owned table, for the summary shown before anything is deleted.
    public func ownedRowCounts() throws -> [String: Int] {
        try read { db in
            try Dictionary(
                uniqueKeysWithValues: Self.ownedTables(db).map { table in
                    (table, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table.quotedDatabaseIdentifier)") ?? 0)
                })
        }
    }

    /// Writes everything the person owns into a new folder inside `parent`: a copy of the database, each table
    /// as JSON, the files the app keeps, a manifest and a README that says what is and is not included.
    public func exportEverything(into parent: URL, now: Date) throws -> DataExport {
        let stamp = Self.stamp(now)
        let folder = parent.appending(path: "shizumi-export-\(stamp)", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: folder.appending(path: "tabelas"), withIntermediateDirectories: true)

        try backup(to: folder.appending(path: "shizumi.sqlite"))
        let tables = try read { db -> [String: Int] in
            var counts: [String: Int] = [:]
            for table in try Self.ownedTables(db) {
                let rows = try Row.fetchAll(db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier)")
                let objects = rows.map { row in
                    Dictionary(uniqueKeysWithValues: row.columnNames.map { ($0, Self.json(row[$0] as DatabaseValue)) })
                }
                let data = try JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: folder.appending(path: "tabelas/\(table).json"), options: .atomic)
                counts[table] = rows.count
            }
            return counts
        }

        var fileCount = 0
        if manager.fileExists(atPath: filesDirectory.path) {
            try manager.copyItem(at: filesDirectory, to: folder.appending(path: "arquivos"))
            fileCount =
                manager.enumerator(
                    at: folder.appending(path: "arquivos"), includingPropertiesForKeys: [.isRegularFileKey])?
                .compactMap {
                    ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile }
                }
                .filter { $0 }.count ?? 0
        }

        let schema = try read { db in try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations") }.last
        let manifest: [String: Any] = [
            "createdAt": ISO8601DateFormatter().string(from: now), "schema": schema ?? "",
            "tables": tables, "files": fileCount,
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: folder.appending(path: "manifesto.json"), options: .atomic)
        try Data(Self.readme(schema: schema, tables: tables, files: fileCount).utf8)
            .write(to: folder.appending(path: "LEIA-ME.md"), options: .atomic)
        Self.log.info("export written: \(tables.count) tables, \(fileCount) files")
        return DataExport(folder: folder, tables: tables, fileCount: fileCount)
    }

    /// Deletes every row the person owns, the derived indexes and the files the app keeps, then compacts the
    /// file so the deleted pages do not stay on disk. Returns what lives outside the database and must go too.
    /// The schema stays, so the app opens empty instead of failing.
    public func eraseEverything() throws -> ErasedData {
        let references = try write("privacy.erase") { db -> [String] in
            let references = try String.fetchAll(db, sql: "SELECT credentialRef FROM integrationConnection")
            // Order does not matter: references are checked only when the transaction ends, when all is gone.
            try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
            for table in try Self.ownedTables(db) {
                try db.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier)")
            }
            try db.execute(sql: "INSERT INTO taskSearch(taskSearch) VALUES('rebuild')")
            try db.execute(sql: "INSERT INTO documentChunkText(documentChunkText) VALUES('rebuild')")
            return references
        }
        try writer.vacuum()
        _ = try writer.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
        try? FileManager.default.removeItem(at: filesDirectory)
        Self.log.info("all data erased")
        return ErasedData(credentialReferences: references)
    }

    static func json(_ value: DatabaseValue) -> Any {
        switch value.storage {
        case .null: NSNull()
        case .int64(let number): number
        case .double(let number): number
        case .string(let text): text
        case .blob(let data): ["base64": data.base64EncodedString()]
        }
    }

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }

    static func readme(schema: String?, tables: [String: Int], files: Int) -> String {
        let lines = tables.sorted { $0.key < $1.key }.map { "- `\($0.key)`: \($0.value)" }.joined(separator: "\n")
        return """
            # Exportação do Shizumi

            Tudo o que estava guardado neste Mac para este perfil de dados, no momento da exportação.

            - `shizumi.sqlite`: cópia completa do banco (esquema `\(schema ?? "desconhecido")`), incluindo \
            memória do assistente, versões do plano e o índice de busca dos documentos. Abre com qualquer \
            leitor de SQLite.
            - `tabelas/`: cada tabela em JSON, uma linha por registro. Valores binários vêm em base64.
            - `arquivos/`: cópias que o app guarda (capturas, comprovantes, biblioteca gerenciada). \
            \(files) arquivo(s).
            - `manifesto.json`: data, esquema e contagens.

            ## O que não está aqui

            - Chaves e tokens (GitHub, portal, provedor de IA) ficam nas Chaves do macOS e nunca são exportados.
            - Arquivos vinculados no lugar original continuam onde estão; só o vínculo está no banco.
            - Preferências de tela (filtros, layout) ficam nas preferências do macOS.
            - O que já foi publicado no portal ou lido do GitHub fica nesses serviços.

            ## Registros por tabela

            \(lines)

            """
    }
}
