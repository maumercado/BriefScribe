import Foundation

struct TemporaryRecording: Equatable, Sendable {
    let fileURL: URL
    let duration: TimeInterval
    let byteCount: Int64
}

enum MeetingAudioCaptureUnexpectedEnd: Equatable, LocalizedError, Sendable {
    case interrupted
    case failed

    var errorDescription: String? {
        switch self {
        case .interrupted:
            "Recording ended because microphone capture was interrupted."
        case .failed:
            "Recording ended unexpectedly."
        }
    }
}

enum MeetingAudioCaptureError: Equatable, LocalizedError, Sendable {
    case permissionDenied
    case alreadyRecording
    case notRecording
    case unavailableInput
    case recordingUnavailable
    case writeFailed(String)
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Microphone access is required to record a meeting."
        case .alreadyRecording:
            "A recording is already in progress."
        case .notRecording:
            "There is no active recording to stop."
        case .unavailableInput:
            "No usable microphone input is available."
        case .recordingUnavailable:
            "The temporary recording is no longer available."
        case let .writeFailed(message):
            "The WAV file could not be written: \(message)"
        case let .captureFailed(message):
            "Microphone capture failed: \(message)"
        }
    }
}

@MainActor
protocol MeetingAudioCapturing: AnyObject {
    var unexpectedRecordingEnds: AsyncStream<MeetingAudioCaptureUnexpectedEnd> { get }

    func startRecording() async throws
    func stopRecording() async throws -> TemporaryRecording
    func discardRecording(at fileURL: URL) async throws
    func purgeAbandonedRecordings() async throws
}
