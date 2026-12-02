import Foundation
import GRDB

protocol MeetingPersisting: Sendable {
    func loadMeetings() async throws -> [Meeting]
    /// Inserts or updates the given meetings. Never deletes other meetings.
    func upsertMeetings(_ meetings: [Meeting]) async throws
    /// Imports a legacy `meetings.json` once, then renames it.
    /// Returns the number of meetings inserted.
    func importLegacyMeetings() async throws -> Int
}

/// Stores meetings in `Application Support/BriefScribe/BriefScribe.sqlite`.
///
/// Each write touches only the rows it is given, so a failed or partial load
/// can never cause saved meetings to be overwritten. An update is ignored when
/// the stored row has a newer `updated_at`, so out-of-order saves cannot
/// replace newer edits with older ones.
struct MeetingRepository: MeetingPersisting {
    private let database: Result<DatabaseQueue, any Error>
    private let legacyJSONURL: URL?

    init(
        databaseURL: URL = MeetingRepository.defaultDirectoryURL()
            .appending(path: "BriefScribe.sqlite"),
        legacyJSONURL: URL? = MeetingRepository.defaultDirectoryURL()
            .appending(path: "meetings.json")
    ) {
        database = Result { try Self.openDatabase(at: databaseURL) }
        self.legacyJSONURL = legacyJSONURL
    }

    func loadMeetings() async throws -> [Meeting] {
        try await database.get().read { db in
            try Meeting
                .order(Column("updated_at").desc)
                .fetchAll(db)
        }
    }

    func upsertMeetings(_ meetings: [Meeting]) async throws {
        guard !meetings.isEmpty else {
            return
        }
        try await database.get().write { db in
            for meeting in meetings {
                try Self.write(meeting, in: db, onConflict: .keepNewer)
            }
        }
    }

    func importLegacyMeetings() async throws -> Int {
        guard let legacyJSONURL,
              FileManager.default.fileExists(atPath: legacyJSONURL.path) else {
            return 0
        }

        // A decode failure throws before anything is written, and leaves the
        // file in place so the import is retried on the next launch.
        let data = try Data(contentsOf: legacyJSONURL)
        let meetings = try Self.legacyDecoder.decode([Meeting].self, from: data)

        let insertedCount = try await database.get().write { db in
            try meetings.reduce(into: 0) { count, meeting in
                try Self.write(meeting, in: db, onConflict: .keepExisting)
                count += db.changesCount
            }
        }

        try FileManager.default.moveItem(
            at: legacyJSONURL,
            to: Self.importedBackupURL(for: legacyJSONURL)
        )
        return insertedCount
    }

    private enum ConflictPolicy {
        case keepNewer
        case keepExisting
    }

    private static func write(
        _ meeting: Meeting,
        in db: Database,
        onConflict policy: ConflictPolicy
    ) throws {
        let conflictClause = switch policy {
        case .keepNewer:
            """
            DO UPDATE SET
                title = excluded.title,
                notes_markdown = excluded.notes_markdown,
                updated_at = excluded.updated_at,
                last_recorded_at = excluded.last_recorded_at
            WHERE excluded.updated_at >= meetings.updated_at
            """
        case .keepExisting:
            "DO NOTHING"
        }

        try db.execute(
            sql: """
            INSERT INTO meetings
                (id, title, notes_markdown, created_at, updated_at, last_recorded_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) \(conflictClause)
            """,
            arguments: [
                meeting.id.uuidString.lowercased(),
                meeting.title,
                meeting.notesMarkdown,
                meeting.createdAt,
                meeting.updatedAt,
                meeting.lastRecordedAt,
            ]
        )
    }

    private static func openDatabase(at url: URL) throws -> DatabaseQueue {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let queue = try DatabaseQueue(path: url.path)
        try migrator.migrate(queue)
        return queue
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_meetings") { db in
            try db.create(table: "meetings") { table in
                table.primaryKey("id", .text)
                table.column("title", .text).notNull()
                table.column("notes_markdown", .text).notNull()
                table.column("created_at", .datetime).notNull()
                table.column("updated_at", .datetime).notNull().indexed()
                table.column("last_recorded_at", .datetime)
            }
        }
        return migrator
    }

    private static var legacyDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func importedBackupURL(for url: URL) -> URL {
        let stamp = Int(Date.now.timeIntervalSince1970)
        return url.deletingLastPathComponent()
            .appending(path: "meetings-imported-\(stamp).json")
    }

    static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "BriefScribe", directoryHint: .isDirectory)
    }
}

extension Meeting: FetchableRecord, TableRecord {
    static var databaseTableName: String { "meetings" }

    static var databaseColumnDecodingStrategy: DatabaseColumnDecodingStrategy {
        .convertFromSnakeCase
    }
}
