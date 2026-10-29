import AudioNexus
import Foundation

struct Meeting: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var title: String
    var notesMarkdown: String
    let createdAt: Date
    var updatedAt: Date
    var lastRecordedAt: Date?

    init(
        id: UUID = UUID(),
        title: String = "Untitled meeting",
        notesMarkdown: String = "",
        createdAt: Date = .now,
        updatedAt: Date = .now,
        lastRecordedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.notesMarkdown = notesMarkdown
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastRecordedAt = lastRecordedAt
    }
}

enum MeetingSessionState: Equatable {
    case ready
    case starting(requestedAt: Date)
    case recording(startedAt: Date, temporaryFileURL: URL)
    case stopped(recording: TemporaryRecording, stoppedAt: Date)

    var isBusy: Bool {
        switch self {
        case .starting, .recording:
            return true
        case .ready, .stopped:
            return false
        }
    }

    var temporaryFileURL: URL? {
        switch self {
        case .ready, .starting:
            nil
        case let .recording(_, temporaryFileURL):
            temporaryFileURL
        case let .stopped(recording, _):
            recording.fileURL
        }
    }
}

enum MeetingSessionTransitionError: LocalizedError, Equatable {
    case expectedReady
    case expectedStarting
    case expectedRecording
    case expectedStopped

    var errorDescription: String? {
        switch self {
        case .expectedReady:
            "The meeting must be ready before recording can start."
        case .expectedStarting:
            "The meeting must be starting before capture can begin."
        case .expectedRecording:
            "The meeting must be recording before it can stop."
        case .expectedStopped:
            "Only a stopped recording can be discarded."
        }
    }
}

struct MeetingSessionMachine: Equatable {
    private(set) var state: MeetingSessionState = .ready

    mutating func beginStart(at date: Date) throws {
        guard state == .ready else {
            throw MeetingSessionTransitionError.expectedReady
        }
        state = .starting(requestedAt: date)
    }

    mutating func confirmStart(temporaryFileURL: URL) throws {
        guard case let .starting(requestedAt) = state else {
            throw MeetingSessionTransitionError.expectedStarting
        }
        state = .recording(
            startedAt: requestedAt,
            temporaryFileURL: temporaryFileURL
        )
    }

    mutating func failStart() {
        guard case .starting = state else {
            return
        }
        state = .ready
    }

    mutating func stop(with recording: TemporaryRecording, at date: Date) throws {
        guard case .recording = state else {
            throw MeetingSessionTransitionError.expectedRecording
        }
        state = .stopped(recording: recording, stoppedAt: date)
    }

    mutating func failRecording() {
        guard case .recording = state else {
            return
        }
        state = .ready
    }

    func stoppedRecordingURL() throws -> URL {
        guard case let .stopped(recording, _) = state else {
            throw MeetingSessionTransitionError.expectedStopped
        }
        return recording.fileURL
    }

    mutating func confirmDiscard() throws {
        guard case .stopped = state else {
            throw MeetingSessionTransitionError.expectedStopped
        }
        state = .ready
    }
}
