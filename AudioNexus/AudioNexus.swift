import Foundation
@preconcurrency import AVFoundation

public struct TemporaryRecording: Equatable, Sendable {
    public let fileURL: URL
    public let duration: TimeInterval
    public let byteCount: Int64

    public init(fileURL: URL, duration: TimeInterval, byteCount: Int64) {
        self.fileURL = fileURL
        self.duration = duration
        self.byteCount = byteCount
    }
}

@MainActor
public protocol AudioCapturing: AnyObject {
    func startRecording() async throws -> URL
    func stopRecording() async throws -> TemporaryRecording
    func discardRecording(at fileURL: URL) throws
    func purgeAbandonedRecordings() throws
}

public enum AudioCaptureError: LocalizedError, Equatable {
    case permissionDenied
    case alreadyRecording
    case notRecording
    case unavailableInput
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Microphone access is required to record a meeting."
        case .alreadyRecording:
            "A recording is already in progress."
        case .notRecording:
            "There is no active recording to stop."
        case .unavailableInput:
            "No usable microphone input is available."
        case let .writeFailed(message):
            "The WAV file could not be written: \(message)"
        }
    }
}

public struct TemporaryWAVStore: Sendable {
    public let directoryURL: URL

    public init(directoryURL: URL = FileManager.default.temporaryDirectory) {
        self.directoryURL = directoryURL.appending(
            path: "BriefScribe-AudioNexus",
            directoryHint: .isDirectory
        )
    }

    public func makeRecordingURL() throws -> URL {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        return directoryURL
            .appending(path: UUID().uuidString)
            .appendingPathExtension("wav")
    }

    public func discard(_ fileURL: URL) throws {
        guard owns(fileURL), FileManager.default.fileExists(atPath: fileURL.path) else {
            return
        }
        try FileManager.default.removeItem(at: fileURL)
    }

    public func purge() throws {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else {
            return
        }

        let recordings = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )
        try recordings
            .filter { $0.pathExtension.lowercased() == "wav" }
            .forEach { try FileManager.default.removeItem(at: $0) }
    }

    private func owns(_ fileURL: URL) -> Bool {
        fileURL.standardizedFileURL
            .deletingLastPathComponent() == directoryURL.standardizedFileURL
    }
}

private final class WAVWriter: @unchecked Sendable {
    private let file: AVAudioFile
    private let lock = NSLock()
    private var firstErrorMessage: String?

    init(file: AVAudioFile) {
        self.file = file
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer {
            lock.unlock()
        }

        guard firstErrorMessage == nil else {
            return
        }
        do {
            try file.write(from: buffer)
        } catch {
            firstErrorMessage = error.localizedDescription
        }
    }

    func finish() -> (frameCount: AVAudioFramePosition, errorMessage: String?) {
        lock.lock()
        defer {
            lock.unlock()
        }
        return (file.length, firstErrorMessage)
    }
}

@MainActor
public final class AVAudioNexusCapture: AudioCapturing {
    private let engine = AVAudioEngine()
    private let temporaryStore: TemporaryWAVStore
    private var outputWriter: WAVWriter?
    private var outputURL: URL?
    private var sampleRate: Double?
    private var hasInstalledTap = false
    private var isStarting = false

    public init(temporaryStore: TemporaryWAVStore = TemporaryWAVStore()) {
        self.temporaryStore = temporaryStore
    }

    public func startRecording() async throws -> URL {
        guard outputURL == nil, !isStarting else {
            throw AudioCaptureError.alreadyRecording
        }
        isStarting = true
        defer {
            isStarting = false
        }

        guard await requestMicrophoneAccess() else {
            throw AudioCaptureError.permissionDenied
        }

        var pendingFileURL: URL?

        do {
            #if os(iOS)
            try configureIOSAudioSession()
            #endif

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw AudioCaptureError.unavailableInput
            }

            let fileURL = try temporaryStore.makeRecordingURL()
            pendingFileURL = fileURL
            let file = try AVAudioFile(
                forWriting: fileURL,
                settings: wavSettings(for: format)
            )
            let writer = WAVWriter(file: file)
            input.installTap(
                onBus: 0,
                bufferSize: 4_096,
                format: format
            ) { buffer, _ in
                writer.write(buffer)
            }
            hasInstalledTap = true

            engine.prepare()
            try engine.start()

            outputWriter = writer
            outputURL = fileURL
            sampleRate = format.sampleRate
            return fileURL
        } catch {
            stopEngine()
            outputWriter = nil
            outputURL = nil
            sampleRate = nil
            if let pendingFileURL {
                try? temporaryStore.discard(pendingFileURL)
            }
            deactivateIOSAudioSession()
            throw error
        }
    }

    public func stopRecording() async throws -> TemporaryRecording {
        guard let fileURL = outputURL,
              outputWriter != nil,
              let sampleRate else {
            throw AudioCaptureError.notRecording
        }

        stopEngine()
        guard let writeResult = outputWriter?.finish() else {
            throw AudioCaptureError.notRecording
        }
        let duration = sampleRate > 0
            ? TimeInterval(writeResult.frameCount) / sampleRate
            : 0

        self.outputWriter = nil
        outputURL = nil
        self.sampleRate = nil
        deactivateIOSAudioSession()

        if let errorMessage = writeResult.errorMessage {
            try? temporaryStore.discard(fileURL)
            throw AudioCaptureError.writeFailed(errorMessage)
        }

        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
        return TemporaryRecording(
            fileURL: fileURL,
            duration: duration,
            byteCount: Int64(values?.fileSize ?? 0)
        )
    }

    public func discardRecording(at fileURL: URL) throws {
        guard outputURL != fileURL else {
            throw AudioCaptureError.alreadyRecording
        }
        try temporaryStore.discard(fileURL)
    }

    public func purgeAbandonedRecordings() throws {
        guard outputURL == nil else {
            return
        }
        try temporaryStore.purge()
    }

    private func stopEngine() {
        engine.stop()
        if hasInstalledTap {
            engine.inputNode.removeTap(onBus: 0)
            hasInstalledTap = false
        }
    }

    private func wavSettings(for format: AVAudioFormat) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    private func requestMicrophoneAccess() async -> Bool {
        #if os(iOS)
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
        #else
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
        #endif
    }

    private func deactivateIOSAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
        #endif
    }

    #if os(iOS)
    private func configureIOSAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
    }
    #endif
}
