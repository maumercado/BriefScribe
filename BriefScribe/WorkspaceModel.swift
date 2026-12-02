import AudioNexus
import Foundation
import Observation

@MainActor
@Observable
final class WorkspaceModel {
    private(set) var meetings: [Meeting] = []
    private(set) var selectedMeetingID: Meeting.ID?
    private(set) var session = MeetingSessionMachine()
    private(set) var isLoading = true
    var errorMessage: String?

    private let repository: any MeetingPersisting
    private let audioCapture: any AudioCapturing
    private var saveTask: Task<Void, Never>?
    private var pendingMeetingIDs: Set<Meeting.ID> = []

    init(
        repository: any MeetingPersisting = MeetingRepository(),
        audioCapture: any AudioCapturing = AVAudioNexusCapture()
    ) {
        self.repository = repository
        self.audioCapture = audioCapture

        Task {
            await prepare()
        }
    }

    var selectedMeeting: Meeting? {
        meetings.first { $0.id == selectedMeetingID }
    }

    var canChangeMeeting: Bool {
        !isLoading && !session.state.isBusy
    }

    func updateTitle(_ title: String) {
        updateSelectedMeeting {
            $0.title = title
            $0.updatedAt = .now
        }
    }

    func updateNotes(_ notesMarkdown: String) {
        updateSelectedMeeting {
            $0.notesMarkdown = notesMarkdown
            $0.updatedAt = .now
        }
    }

    func createMeeting() async {
        guard !isLoading else {
            return
        }
        guard canChangeMeeting else {
            errorMessage = "Stop the current recording before creating a meeting."
            return
        }

        guard discardStoppedRecordingIfNeeded() else {
            return
        }
        let meeting = Meeting()
        meetings.insert(meeting, at: 0)
        selectedMeetingID = meeting.id
        pendingMeetingIDs.insert(meeting.id)
        await persistNow()
    }

    func selectMeeting(_ id: Meeting.ID) {
        guard canChangeMeeting else {
            errorMessage = "Stop the current recording before changing meetings."
            return
        }
        guard meetings.contains(where: { $0.id == id }) else {
            return
        }

        guard discardStoppedRecordingIfNeeded() else {
            return
        }
        selectedMeetingID = id
    }

    func startRecording() async {
        guard selectedMeeting != nil else {
            return
        }

        guard discardStoppedRecordingIfNeeded() else {
            return
        }

        do {
            try session.beginStart(at: .now)
            let fileURL = try await audioCapture.startRecording()
            do {
                try session.confirmStart(temporaryFileURL: fileURL)
            } catch {
                if let recording = try? await audioCapture.stopRecording() {
                    try? audioCapture.discardRecording(at: recording.fileURL)
                }
                throw error
            }
        } catch {
            session.failStart()
            errorMessage = error.localizedDescription
        }
    }

    func stopRecording() async {
        do {
            let recording = try await audioCapture.stopRecording()
            try session.stop(with: recording, at: .now)
            updateSelectedMeeting {
                $0.lastRecordedAt = .now
                $0.updatedAt = .now
            }
            await persistNow()
        } catch {
            session.failRecording()
            errorMessage = error.localizedDescription
        }
    }

    func discardRecording() {
        do {
            let fileURL = try session.stoppedRecordingURL()
            try audioCapture.discardRecording(at: fileURL)
            try session.confirmDiscard()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearError() {
        errorMessage = nil
    }

    func handleSceneDeactivation() async {
        guard !isLoading else {
            return
        }

        #if os(iOS)
        if case .recording = session.state {
            await stopRecording()
        }
        #endif

        await persistNow()
    }

    private func prepare() async {
        defer {
            isLoading = false
        }

        do {
            try audioCapture.purgeAbandonedRecordings()
        } catch {
            errorMessage = "Temporary audio cleanup failed: \(error.localizedDescription)"
        }

        do {
            _ = try await repository.importLegacyMeetings()
        } catch {
            errorMessage = "meetings.json could not be imported and was left unchanged: \(error.localizedDescription)"
        }

        do {
            meetings = try await repository.loadMeetings()
                .sorted { $0.updatedAt > $1.updatedAt }

            if let firstMeeting = meetings.first {
                selectedMeetingID = firstMeeting.id
            } else {
                let meeting = Meeting()
                meetings = [meeting]
                selectedMeetingID = meeting.id
                try await repository.upsertMeetings(meetings)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func updateSelectedMeeting(
        _ update: (inout Meeting) -> Void
    ) {
        guard let selectedMeetingID,
              let index = meetings.firstIndex(where: { $0.id == selectedMeetingID }) else {
            return
        }

        update(&meetings[index])
        pendingMeetingIDs.insert(selectedMeetingID)
        schedulePersistence()
    }

    private func schedulePersistence() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(300))
                guard let self else {
                    return
                }
                try await self.savePendingMeetings()
            } catch is CancellationError {
                return
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    private func persistNow() async {
        saveTask?.cancel()
        do {
            try await savePendingMeetings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Writes only meetings changed since the last successful save. IDs are
    /// cleared before the write so edits made while it runs stay pending.
    private func savePendingMeetings() async throws {
        let ids = pendingMeetingIDs
        let changedMeetings = meetings.filter { ids.contains($0.id) }
        pendingMeetingIDs.removeAll()
        do {
            try await repository.upsertMeetings(changedMeetings)
        } catch {
            pendingMeetingIDs.formUnion(ids)
            throw error
        }
    }

    @discardableResult
    private func discardStoppedRecordingIfNeeded() -> Bool {
        guard case .stopped = session.state else {
            return true
        }

        do {
            let fileURL = try session.stoppedRecordingURL()
            try audioCapture.discardRecording(at: fileURL)
            try session.confirmDiscard()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
