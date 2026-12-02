import SwiftUI

struct ContentView: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
        NavigationSplitView {
            meetingList
                .navigationTitle("Meetings")
                .toolbar {
                    ToolbarItem {
                        Button {
                            Task {
                                await model.createMeeting()
                            }
                        } label: {
                            Label("New meeting", systemImage: "plus")
                        }
                        .disabled(!model.canChangeMeeting)
                    }
                }
        } detail: {
            if model.isLoading {
                ProgressView("Loading meetings…")
            } else if let meeting = model.selectedMeeting {
                meetingEditor(meeting)
            } else {
                ContentUnavailableView(
                    "No Meeting",
                    systemImage: "note.text",
                    description: Text("Create a meeting to start taking notes.")
                )
            }
        }
        .alert(
            "BriefScribe",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        model.clearError()
                    }
                }
            )
        ) {
            Button("OK") {
                model.clearError()
            }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var meetingList: some View {
        List(model.meetings) { meeting in
            Button {
                Task {
                    await model.selectMeeting(meeting.id)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(meeting.title.isEmpty ? "Untitled meeting" : meeting.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(meeting.updatedAt, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(
                meeting.id == model.selectedMeetingID
                    ? Color.accentColor.opacity(0.14)
                    : Color.clear
            )
            .disabled(!model.canChangeMeeting && meeting.id != model.selectedMeetingID)
        }
    }

    private func meetingEditor(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField(
                "Meeting title",
                text: Binding(
                    get: { meeting.title },
                    set: model.updateTitle
                )
            )
            .font(.title)
            .textFieldStyle(.plain)

            recordingControls

            VStack(alignment: .leading, spacing: 8) {
                Text("Markdown notes")
                    .font(.headline)
                TextEditor(
                    text: Binding(
                        get: { meeting.notesMarkdown },
                        set: model.updateNotes
                    )
                )
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Markdown notes")
            }
            .frame(maxHeight: .infinity)
        }
        .padding()
        .navigationTitle(meeting.title.isEmpty ? "Untitled meeting" : meeting.title)
    }

    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                switch model.session.state {
                case .recording:
                    Button(role: .destructive) {
                        Task {
                            await model.stopRecording()
                        }
                    } label: {
                        Label("Stop recording", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)

                case .ready, .stopped:
                    Button {
                        Task {
                            await model.startRecording()
                        }
                    } label: {
                        Label("Record", systemImage: "record.circle")
                    }
                    .buttonStyle(.borderedProminent)

                case .starting:
                    ProgressView("Starting recording…")
                }
            }

            recordingStatus
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var recordingStatus: some View {
        switch model.session.state {
        case .ready:
            Label("Ready to record", systemImage: "mic")
                .foregroundStyle(.secondary)

        case .starting:
            Label("Requesting microphone access…", systemImage: "mic.badge.plus")
                .foregroundStyle(.secondary)

        case let .recording(startedAt):
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("Recording since \(startedAt.formatted(date: .omitted, time: .shortened))")
            }
            .foregroundStyle(.red)

        case let .stopped(recording, _):
            VStack(alignment: .leading, spacing: 6) {
                Label(
                    "Temporary WAV · \(recording.duration.formatted(.number.precision(.fractionLength(1)))) seconds",
                    systemImage: "waveform"
                )
                Text(recording.fileURL.lastPathComponent)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Button("Discard temporary audio", role: .destructive) {
                    Task {
                        await model.discardRecording()
                    }
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

#Preview {
    ContentView(model: WorkspaceModel())
}
