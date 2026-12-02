import AudioNexus
import Foundation
import XCTest
@testable import BriefScribe

@MainActor
final class MeetingSessionMachineTests: XCTestCase {
    func testRecordingMovesThroughExpectedStates() throws {
        let startedAt = Date(timeIntervalSince1970: 100)
        let stoppedAt = Date(timeIntervalSince1970: 110)
        let fileURL = URL(fileURLWithPath: "/tmp/meeting.wav")
        let recording = TemporaryRecording(
            fileURL: fileURL,
            duration: 10,
            byteCount: 320_000
        )
        var machine = MeetingSessionMachine()

        try machine.beginStart(at: startedAt)
        XCTAssertEqual(machine.state, .starting(requestedAt: startedAt))

        try machine.confirmStart(temporaryFileURL: fileURL)
        XCTAssertEqual(
            machine.state,
            .recording(startedAt: startedAt, temporaryFileURL: fileURL)
        )

        try machine.stop(with: recording, at: stoppedAt)
        XCTAssertEqual(
            machine.state,
            .stopped(recording: recording, stoppedAt: stoppedAt)
        )

        XCTAssertEqual(try machine.stoppedRecordingURL(), fileURL)
        try machine.confirmDiscard()
        XCTAssertEqual(machine.state, .ready)
    }

    func testInvalidTransitionsAreRejected() {
        let recording = TemporaryRecording(
            fileURL: URL(fileURLWithPath: "/tmp/meeting.wav"),
            duration: 1,
            byteCount: 1
        )
        var machine = MeetingSessionMachine()

        XCTAssertThrowsError(try machine.stop(with: recording, at: .now)) {
            XCTAssertEqual(
                $0 as? MeetingSessionTransitionError,
                .expectedRecording
            )
        }
        XCTAssertThrowsError(try machine.stoppedRecordingURL()) {
            XCTAssertEqual(
                $0 as? MeetingSessionTransitionError,
                .expectedStopped
            )
        }
    }

    func testFailedStartReturnsMachineToReady() throws {
        var machine = MeetingSessionMachine()

        try machine.beginStart(at: .now)
        machine.failStart()

        XCTAssertEqual(machine.state, .ready)
    }
}

@MainActor
final class MeetingRepositoryTests: XCTestCase {
    private var rootURL: URL!

    override func setUp() async throws {
        rootURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: rootURL)
    }

    private var legacyURL: URL {
        rootURL.appending(path: "meetings.json")
    }

    private func makeRepository() -> MeetingRepository {
        MeetingRepository(
            databaseURL: rootURL.appending(path: "BriefScribe.sqlite"),
            legacyJSONURL: legacyURL
        )
    }

    private func meeting(
        _ title: String,
        updatedAt seconds: TimeInterval = 1_700_000_000
    ) -> Meeting {
        let date = Date(timeIntervalSince1970: seconds)
        return Meeting(
            title: title,
            notesMarkdown: "# \(title)\n\n- item",
            createdAt: Date(timeIntervalSince1970: 1_600_000_000),
            updatedAt: date,
            lastRecordedAt: date
        )
    }

    func testRoundTripPersistsMeetings() async throws {
        let repository = makeRepository()
        let planning = meeting("Planning")

        try await repository.upsertMeetings([planning])

        let restored = try await makeRepository().loadMeetings()
        XCTAssertEqual(restored, [planning])
    }

    func testSavingSomeMeetingsKeepsAllOthers() async throws {
        let repository = makeRepository()
        let first = meeting("First", updatedAt: 1_700_000_000)
        let second = meeting("Second", updatedAt: 1_700_000_100)
        try await repository.upsertMeetings([first, second])

        let third = meeting("Third", updatedAt: 1_700_000_200)
        try await repository.upsertMeetings([third])

        let restored = try await repository.loadMeetings()
        XCTAssertEqual(restored.map(\.title), ["Third", "Second", "First"])
    }

    func testOlderSaveDoesNotReplaceNewerEdit() async throws {
        let repository = makeRepository()
        var newer = meeting("Newer", updatedAt: 1_700_000_100)
        try await repository.upsertMeetings([newer])

        var older = newer
        older.title = "Older"
        older.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        try await repository.upsertMeetings([older])

        newer.title = "Newer"
        let restored = try await repository.loadMeetings()
        XCTAssertEqual(restored, [newer])
    }

    func testLegacyJSONIsImportedOnceAndKept() async throws {
        let legacyJSON = """
        [{"createdAt":"2023-11-14T22:13:20Z","id":"6F9619FF-8B86-D011-B42D-00C04FC964FF",\
        "lastRecordedAt":"2023-11-14T22:13:20Z","notesMarkdown":"- old note",\
        "title":"Old meeting","updatedAt":"2023-11-14T22:13:20Z"}]
        """
        try Data(legacyJSON.utf8).write(to: legacyURL)
        let repository = makeRepository()

        let inserted = try await repository.importLegacyMeetings()

        XCTAssertEqual(inserted, 1)
        let restored = try await repository.loadMeetings()
        XCTAssertEqual(restored.map(\.title), ["Old meeting"])
        XCTAssertEqual(
            restored.first?.id,
            UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        let backups = try FileManager.default.contentsOfDirectory(atPath: rootURL.path)
            .filter { $0.hasPrefix("meetings-imported-") }
        XCTAssertEqual(backups.count, 1)
        let secondImport = try await repository.importLegacyMeetings()
        XCTAssertEqual(secondImport, 0)
    }

    func testCorruptLegacyJSONIsLeftUntouchedAndNothingIsOverwritten() async throws {
        let corrupt = Data("{ not json".utf8)
        try corrupt.write(to: legacyURL)
        let repository = makeRepository()

        do {
            _ = try await repository.importLegacyMeetings()
            XCTFail("Expected the corrupt file to be rejected")
        } catch {}

        try await repository.upsertMeetings([meeting("New")])

        XCTAssertEqual(try Data(contentsOf: legacyURL), corrupt)
        let restored = try await repository.loadMeetings()
        XCTAssertEqual(restored.map(\.title), ["New"])
    }

    func testLegacyImportDoesNotReplaceExistingMeetings() async throws {
        let repository = makeRepository()
        var existing = meeting("Edited in SQLite", updatedAt: 1_700_000_100)
        existing = Meeting(
            id: UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!,
            title: existing.title,
            notesMarkdown: existing.notesMarkdown,
            createdAt: existing.createdAt,
            updatedAt: existing.updatedAt,
            lastRecordedAt: existing.lastRecordedAt
        )
        try await repository.upsertMeetings([existing])
        let legacyJSON = """
        [{"createdAt":"2023-11-14T22:13:20Z","id":"6F9619FF-8B86-D011-B42D-00C04FC964FF",\
        "notesMarkdown":"","title":"Stale JSON copy","updatedAt":"2023-11-14T22:13:20Z"}]
        """
        try Data(legacyJSON.utf8).write(to: legacyURL)

        let inserted = try await repository.importLegacyMeetings()

        XCTAssertEqual(inserted, 0)
        let restored = try await repository.loadMeetings()
        XCTAssertEqual(restored, [existing])
    }
}

@MainActor
final class TemporaryWAVStoreTests: XCTestCase {
    func testPurgeRemovesOwnedWAVFilesOnly() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let store = TemporaryWAVStore(directoryURL: rootURL)
        let wavURL = try store.makeRecordingURL()
        try Data("audio".utf8).write(to: wavURL)
        let textURL = store.directoryURL.appending(path: "keep.txt")
        try Data("keep".utf8).write(to: textURL)

        try store.purge()

        XCTAssertFalse(FileManager.default.fileExists(atPath: wavURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: textURL.path))
    }

    func testDiscardDoesNotDeleteFilesOutsideOwnedDirectory() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true
        )
        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let store = TemporaryWAVStore(
            directoryURL: rootURL.appending(path: "recordings")
        )
        let outsideURL = rootURL.appending(path: "outside.wav")
        try Data("keep".utf8).write(to: outsideURL)

        try store.discard(outsideURL)

        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideURL.path))
    }
}
