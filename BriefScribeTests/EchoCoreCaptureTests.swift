import AudioNexusCapture
import Foundation
import XCTest
@testable import BriefScribe

@MainActor
final class EchoCoreCaptureTests: XCTestCase {
    func testTemporaryRecordingMapsFinalizedFileMetadata() {
        let fileURL = URL(fileURLWithPath: "/tmp/recording.wav")

        let recording = EchoCoreCapture.temporaryRecording(
            fileURL: fileURL,
            frameCount: 160_000,
            sampleRate: 16_000,
            byteCount: 320_044
        )

        XCTAssertEqual(
            recording,
            TemporaryRecording(
                fileURL: fileURL,
                duration: 10,
                byteCount: 320_044
            )
        )
    }

    func testInterruptionBeginningMapsToUnexpectedEnd() {
        XCTAssertEqual(
            EchoCoreCapture.unexpectedEnd(for: .interruption(.began)),
            .interrupted
        )
        XCTAssertNil(
            EchoCoreCapture.unexpectedEnd(
                for: .interruption(.ended(shouldResume: true))
            )
        )
    }

    func testCaptureFailureMapsToUnexpectedEndMessage() {
        XCTAssertEqual(
            EchoCoreCapture.unexpectedEnd(
                for: .failed(.conversionFailed("bad frame"))
            ),
            .failed
        )
        XCTAssertEqual(
            MeetingAudioCaptureUnexpectedEnd.failed.localizedDescription,
            "Recording ended unexpectedly."
        )
    }
}

@MainActor
final class WorkspaceModelCaptureTests: XCTestCase {
    func testUnexpectedCaptureEndReturnsSessionToReady() async {
        let repository = InMemoryMeetingRepository(meetings: [Meeting()])
        let capture = FakeMeetingAudioCapture()
        let model = WorkspaceModel(
            repository: repository,
            audioCapture: capture
        )
        await waitUntil { !model.isLoading }

        await model.startRecording()
        guard case .recording = model.session.state else {
            return XCTFail("Expected an active recording.")
        }

        capture.endUnexpectedly(.interrupted)
        await waitUntil { model.session.state == .ready }

        XCTAssertEqual(model.session.state, .ready)
        XCTAssertEqual(
            model.errorMessage,
            "Recording ended because microphone capture was interrupted."
        )
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<100 {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for an asynchronous condition.")
    }
}

private actor InMemoryMeetingRepository: MeetingPersisting {
    private var meetings: [Meeting]

    init(meetings: [Meeting]) {
        self.meetings = meetings
    }

    func loadMeetings() -> [Meeting] {
        meetings
    }

    func upsertMeetings(_ meetings: [Meeting]) {
        self.meetings = meetings
    }

    func importLegacyMeetings() -> Int {
        0
    }
}

@MainActor
private final class FakeMeetingAudioCapture: MeetingAudioCapturing {
    let unexpectedRecordingEnds: AsyncStream<MeetingAudioCaptureUnexpectedEnd>

    private let unexpectedEndContinuation:
        AsyncStream<MeetingAudioCaptureUnexpectedEnd>.Continuation

    init() {
        let stream = AsyncStream.makeStream(
            of: MeetingAudioCaptureUnexpectedEnd.self
        )
        unexpectedRecordingEnds = stream.stream
        unexpectedEndContinuation = stream.continuation
    }

    func startRecording() async throws {}

    func stopRecording() async throws -> TemporaryRecording {
        throw MeetingAudioCaptureError.notRecording
    }

    func discardRecording(at fileURL: URL) async throws {}

    func purgeAbandonedRecordings() async throws {}

    func endUnexpectedly(_ unexpectedEnd: MeetingAudioCaptureUnexpectedEnd) {
        unexpectedEndContinuation.yield(unexpectedEnd)
    }
}
