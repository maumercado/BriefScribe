# BriefScribe

BriefScribe is a deliberately small, native SwiftUI meeting-notes app for iOS
and macOS. The first slice records microphone audio to a temporary WAV file,
normalized to 16 kHz mono PCM through the shared echo-core package, enforces the
recording lifecycle with an explicit state machine, edits notes as plain
Markdown, and persists meetings locally.

This repository intentionally does **not** include calendar integration,
transcription, LLM features, cloud sync, audio playback, or rich-text editing.

## Requirements

- Xcode 27.1 or newer with the Swift 6.4 compiler
- iOS 27 or newer
- macOS 27 or newer
- A sibling checkout of `echo-core` at `../echo-core`

## Run

1. Open `BriefScribe.xcodeproj`.
2. Select the shared `BriefScribe` scheme.
3. Choose an iOS device/simulator or **My Mac**, then build and run.
4. Allow microphone access when prompted.

A physical device or Mac with an available microphone is needed to verify real
capture. The first run creates a local meeting automatically.

## Project layout

```text
BriefScribe/
  BriefScribeApp.swift      App entry point and scene lifecycle handling
  ContentView.swift         SwiftUI meeting list, recorder controls, Markdown editor
  Domain.swift              Meeting model and recording state machine
  MeetingAudioCapture.swift App-owned capture boundary and recording values
  EchoCoreCapture.swift     Adapter from echo-core events to app recording lifecycle
  Persistence.swift         SQLite meeting repository (GRDB)
  WorkspaceModel.swift      UI orchestration and dependency boundary
BriefScribeTests/
  BriefScribeTests.swift    State-machine and persistence tests
  EchoCoreCaptureTests.swift Adapter mapping and unexpected-end tests
../echo-core/
  Sources/AudioNexusCapture Shared microphone capture and temporary WAV mechanics
```

The Xcode project consumes `AudioNexusCapture` from `../echo-core` as a local
Swift package. It does not link `AudioNexusParakeet` yet.

## Architecture

```mermaid
flowchart LR
    UI[SwiftUI views] --> VM[WorkspaceModel]
    VM --> SM[MeetingSessionMachine]
    VM --> AC[MeetingAudioCapturing protocol]
    VM --> MP[MeetingPersisting protocol]
    AC --> EC[EchoCoreCapture adapter]
    EC --> MIC[MicrophoneCaptureService]
    EC --> WAV[TemporaryRecordingStore + WAVRecordingWriter]
    MP --> MR[MeetingRepository]
    MR --> DB[Application Support SQLite via GRDB]
```

### Dependency and concurrency rules

- `ContentView` renders state and forwards user intent; it does not capture audio
  or access files directly.
- `WorkspaceModel` is `@MainActor` and is the only UI-facing coordinator. It
  sequences capture, state transitions, meeting selection, and persistence.
- `MeetingSessionMachine` is a value type with no I/O. It rejects invalid
  transitions and is independently testable.
- `MeetingAudioCapturing` isolates the app from echo-core. Tests and future
  capture providers can replace the live implementation without changing the UI.
- `EchoCoreCapture` is `@MainActor`; echo-core's capture service, writer and
  temporary store are actors. The adapter subscribes to capture events before
  starting and forwards unexpected interruptions and failures to the model.
- `MeetingPersisting` isolates storage. `MeetingRepository` uses a GRDB
  `DatabaseQueue`, so reads and writes are serialized off the main thread.

There is no service locator or dependency-injection framework. Dependencies are
passed into `WorkspaceModel` through its initializer to keep the first slice
simple and testable.

## Recording state machine

```text
ready -> starting -> recording -> stopped -> ready
           |             |
           +-- failure --+--> ready
```

- `starting` is entered before requesting microphone permission. This prevents
  repeated Record taps or meeting changes from starting overlapping sessions.
- `recording` begins only after echo-core starts the microphone service and the
  adapter owns a WAV writer.
- `stopped` retains `TemporaryRecording` metadata and its WAV URL until the user
  discards it, starts another recording, or changes meetings.
- Capture/setup/write failures return the machine to `ready` and clean up partial
  files.
- iOS stops an active recording when its scene deactivates, avoiding unsupported
  background capture. macOS keeps recording when the window loses focus.

## echo-core and temporary WAV lifecycle

`EchoCoreCapture` adapts `MicrophoneCaptureService`'s event stream to
BriefScribe's file-oriented recording boundary. It creates a
`WAVRecordingWriter` before capture starts, appends each normalized frame, and
finalizes the writer when the user stops. Recordings are signed 16-bit linear
PCM WAV files at 16 kHz, mono, ready for later transcription.

The macOS target includes the App Sandbox audio-input entitlement; both
platforms declare a microphone usage description. Temporary files are owned by
echo-core's `TemporaryRecordingStore` under:

```text
Caches/AudioNexus/Recordings/
```

On interruption or capture failure, the adapter stops capture, discards the
partial writer and tells `WorkspaceModel` to return the session machine to
`ready`. A finalized WAV remains transient: it is removed through
`TemporaryRecordingStore.remove` when discarded or replaced. On launch,
`.partial` and `.wav` files older than 24 hours are considered abandoned and
removed. Audio paths are never stored in the meetings database.

If durable audio is added later, move the completed file into Application
Support before persisting its relative path. Do not persist a temporary URL.

## Meeting and note persistence

`Meeting` stores:

- stable UUID
- title
- plain Markdown source
- creation and update timestamps
- timestamp of the last completed recording

`MeetingRepository` stores meetings in SQLite through
[GRDB](https://github.com/groue/GRDB.swift) (7.12.1+, the app's only
third-party package):

```text
Application Support/BriefScribe/BriefScribe.sqlite
```

- The schema is versioned with GRDB's `DatabaseMigrator` (`v1_meetings`). Add a
  new migration for each schema change. Never edit a shipped one.
- `WorkspaceModel` tracks which meetings changed and saves only those rows.
  Saves insert or update and never delete, so a failed load cannot overwrite
  saved meetings.
- An update is skipped when the stored row has a newer `updated_at`, so an
  out-of-order save cannot replace a newer edit.
- On launch, an existing `meetings.json` from earlier builds is imported. Rows
  already in SQLite win. On success, the file is renamed to
  `meetings-imported-<timestamp>.json`. If it cannot be decoded, the app shows
  an error, leaves the file untouched and retries on the next launch.

Title and note changes use a short 300 ms debounce. Pending changes are flushed
when the scene deactivates. Startup temporary-file cleanup, the legacy import
and loading each report their own errors, so one failure cannot block the
others.

The Markdown editor is intentionally a monospaced `TextEditor`; no attributed
string or rich-text document model exists yet.

## Tests

The unit-test target covers:

- valid and invalid meeting-state transitions
- recovery from a failed recording start
- adapter metadata, interruption and failure mapping without microphone access
- recovery when a capture provider reports an unexpected recording end
- SQLite round trips; saving some meetings keeps all others; older saves do
  not replace newer edits
- legacy `meetings.json` import, including a corrupt file left untouched and
  existing rows not replaced

echo-core owns and tests WAV writing, store ownership and stale-file cleanup.

Run tests in Xcode with **Product → Test**, or from macOS:

```sh
xcodebuild test \
  -project BriefScribe.xcodeproj \
  -scheme BriefScribe \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/dd-bs-adapter \
  CODE_SIGNING_ALLOWED=NO
```

## Safe extension points

- **New capture backend:** conform to `MeetingAudioCapturing` and inject it into
  `WorkspaceModel`.
- **Different persistence:** conform to `MeetingPersisting`; keep audio storage
  separate from meeting metadata.
- **Transcription later:** consume a completed `TemporaryRecording` from the
  stopped state, then explicitly decide whether to retain or delete its WAV.
- **Markdown rendering later:** add a read-only preview while preserving
  `notesMarkdown` as the canonical persisted value.

Preserve the state machine and file-ownership boundaries when extending the
app. Calendar, LLM, sync, and rich-text concerns should remain separate modules
rather than being added to `WorkspaceModel`.

## Current constraints

- Audio is microphone-only and temporary.
- Only one capture session can exist at a time.
- There is no meeting deletion, audio playback, export, or recovery UI.
- Storage holds meetings only. Recordings, transcripts and full-text search
  tables come with transcription.
- Capture interruptions and failures end the current recording and surface an
  error. Automatic route-change recovery remains future work.
