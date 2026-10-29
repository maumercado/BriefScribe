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
    func testRoundTripPersistsMeetings() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let repository = MeetingRepository(
            fileURL: rootURL.appending(path: "meetings.json")
        )
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let meetings = [
            Meeting(
                title: "Planning",
                notesMarkdown: "# Decisions\n\n- Ship the first slice",
                createdAt: date,
                updatedAt: date,
                lastRecordedAt: date
            ),
        ]

        try await repository.saveMeetings(meetings)

        let restoredMeetings = try await repository.loadMeetings()
        XCTAssertEqual(restoredMeetings, meetings)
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
