import AudioNexusCapture
import Foundation

@MainActor
final class EchoCoreCapture: MeetingAudioCapturing {
    /// Finished and partial files older than one day are treated as abandoned.
    static let abandonedRecordingRetention: TimeInterval = 24 * 60 * 60

    let unexpectedRecordingEnds: AsyncStream<MeetingAudioCaptureUnexpectedEnd>

    private let captureService: MicrophoneCaptureService
    private let recordingStore: Result<TemporaryRecordingStore, any Error>
    private let unexpectedEndContinuation:
        AsyncStream<MeetingAudioCaptureUnexpectedEnd>.Continuation

    private var writer: WAVRecordingWriter?
    private var finalizedRecordings: [URL: RecordedAudioFile] = [:]
    private var eventTask: Task<Void, Never>?
    private var isStarting = false
    private var isRecording = false

    init(
        captureService: MicrophoneCaptureService = MicrophoneCaptureService(),
        recordingStore: TemporaryRecordingStore? = nil
    ) {
        self.captureService = captureService
        self.recordingStore = Result {
            if let recordingStore {
                return recordingStore
            }
            return try TemporaryRecordingStore()
        }

        let stream = AsyncStream.makeStream(
            of: MeetingAudioCaptureUnexpectedEnd.self
        )
        unexpectedRecordingEnds = stream.stream
        unexpectedEndContinuation = stream.continuation
    }

    deinit {
        eventTask?.cancel()
        unexpectedEndContinuation.finish()
    }

    func startRecording() async throws {
        guard !isStarting, !isRecording, writer == nil else {
            throw MeetingAudioCaptureError.alreadyRecording
        }

        isStarting = true
        defer {
            isStarting = false
        }

        let store: TemporaryRecordingStore
        let pendingWriter: WAVRecordingWriter

        do {
            store = try recordingStore.get()
            pendingWriter = try await store.makeWriter()
        } catch {
            throw Self.mapRecordingError(error)
        }

        writer = pendingWriter
        await subscribeToEventsIfNeeded()

        do {
            try await captureService.start(configuration: .transcription)
            isRecording = true
        } catch {
            writer = nil
            try? await pendingWriter.discard()
            throw Self.mapCaptureError(error)
        }
    }

    func stopRecording() async throws -> TemporaryRecording {
        guard isRecording, let activeWriter = writer else {
            throw MeetingAudioCaptureError.notRecording
        }

        isRecording = false
        writer = nil

        await captureService.stop()

        let recordedFile: RecordedAudioFile
        do {
            recordedFile = try await activeWriter.finalize()
        } catch {
            throw Self.mapRecordingError(error)
        }

        finalizedRecordings[recordedFile.url] = recordedFile
        let values = try? recordedFile.url.resourceValues(
            forKeys: [.fileSizeKey]
        )
        return Self.temporaryRecording(
            fileURL: recordedFile.url,
            frameCount: recordedFile.frameCount,
            sampleRate: recordedFile.format.sampleRate,
            byteCount: Int64(values?.fileSize ?? 0)
        )
    }

    func discardRecording(at fileURL: URL) async throws {
        guard let recording = finalizedRecordings.removeValue(forKey: fileURL) else {
            throw MeetingAudioCaptureError.recordingUnavailable
        }

        do {
            try await recordingStore.get().remove(recording)
        } catch {
            finalizedRecordings[fileURL] = recording
            throw Self.mapRecordingError(error)
        }
    }

    func purgeAbandonedRecordings() async throws {
        let cutoff = Date(
            timeIntervalSinceNow: -Self.abandonedRecordingRetention
        )

        do {
            _ = try await recordingStore.get().cleanupRecordings(
                olderThan: cutoff
            )
        } catch {
            throw Self.mapRecordingError(error)
        }
    }

    static func temporaryRecording(
        fileURL: URL,
        frameCount: UInt64,
        sampleRate: Int,
        byteCount: Int64
    ) -> TemporaryRecording {
        TemporaryRecording(
            fileURL: fileURL,
            duration: TimeInterval(frameCount) / TimeInterval(sampleRate),
            byteCount: byteCount
        )
    }

    static func unexpectedEnd(
        for event: AudioCaptureEvent
    ) -> MeetingAudioCaptureUnexpectedEnd? {
        switch event {
        case .interruption(.began):
            .interrupted
        case .interruption(.ended(shouldResume: false)):
            .interrupted
        case .failed:
            .failed
        case .frame,
             .interruption(.ended(shouldResume: true)),
             .routeChanged,
             .stateChanged:
            nil
        }
    }

    /// `MicrophoneCaptureService.events()` returns one shared stream, and
    /// cancelling the task that iterates it finishes the stream for good. So
    /// one task consumes it for the adapter's lifetime, and events arriving
    /// while no writer is active are ignored.
    private func subscribeToEventsIfNeeded() async {
        guard eventTask == nil else {
            return
        }
        let events = await captureService.events()
        eventTask = Task { [weak self] in
            for await event in events {
                await self?.consume(event)
            }
        }
    }

    private func consume(_ event: AudioCaptureEvent) async {
        if case let .frame(frame) = event {
            guard let writer else {
                return
            }
            do {
                try await writer.append(frame)
            } catch {
                await finishUnexpectedly(.failed)
            }
            return
        }

        guard let unexpectedEnd = Self.unexpectedEnd(for: event) else {
            return
        }
        await finishUnexpectedly(unexpectedEnd)
    }

    private func finishUnexpectedly(
        _ unexpectedEnd: MeetingAudioCaptureUnexpectedEnd
    ) async {
        guard isRecording, let activeWriter = writer else {
            return
        }

        isRecording = false
        writer = nil

        await captureService.stop()
        try? await activeWriter.discard()
        unexpectedEndContinuation.yield(unexpectedEnd)
    }

    private static func mapCaptureError(
        _ error: any Error
    ) -> MeetingAudioCaptureError {
        guard let captureError = error as? AudioNexusCapture.AudioCaptureError else {
            return .captureFailed(error.localizedDescription)
        }

        switch captureError {
        case .permissionDenied:
            return .permissionDenied
        case .invalidState:
            return .alreadyRecording
        case .unavailableInput:
            return .unavailableInput
        case .unsupportedOutputFormat,
             .converterCreationFailed,
             .conversionFailed,
             .engineStartFailed,
             .cancelled,
             .engineStopped:
            return .captureFailed(captureErrorDescription(captureError))
        }
    }

    private static func mapRecordingError(
        _ error: any Error
    ) -> MeetingAudioCaptureError {
        .writeFailed(recordingErrorDescription(error))
    }

    private static func captureErrorDescription(
        _ error: AudioNexusCapture.AudioCaptureError
    ) -> String {
        switch error {
        case .permissionDenied:
            "Microphone permission was denied."
        case let .invalidState(expected, actual):
            "Capture expected \(expected) but was \(actual)."
        case .unavailableInput:
            "No usable microphone input is available."
        case .unsupportedOutputFormat:
            "The requested audio format is unsupported."
        case .converterCreationFailed:
            "The audio converter could not be created."
        case let .conversionFailed(message):
            "Audio conversion failed: \(message)"
        case let .engineStartFailed(message):
            "The audio engine could not start: \(message)"
        case .cancelled:
            "Recording was cancelled before it started."
        case .engineStopped:
            "The audio engine stopped unexpectedly."
        }
    }

    private static func recordingErrorDescription(_ error: any Error) -> String {
        guard let recordingError = error as? AudioRecordingError else {
            return error.localizedDescription
        }

        switch recordingError {
        case let .storageUnavailable(message):
            return "Temporary storage is unavailable: \(message)"
        case let .invalidState(expected, actual):
            return "The recording writer expected \(expected) but was \(actual)."
        case .mismatchedFormat:
            return "An audio frame had an unexpected format."
        case .unsupportedFormat:
            return "The WAV format is unsupported."
        case .fileTooLarge:
            return "The WAV file exceeded its supported size."
        case .recordingOutsideStore:
            return "The recording is outside the temporary store."
        case let .fileOperationFailed(message):
            return message
        }
    }
}
