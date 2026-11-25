# BriefScribe

BriefScribe is a deliberately small, native SwiftUI meeting-notes app for iOS
and macOS. The first slice records microphone audio to a temporary WAV file,
enforces the recording lifecycle with an explicit state machine, edits notes as
plain Markdown, and persists meetings locally.

This repository intentionally does **not** include calendar integration,
transcription, LLM features, cloud sync, audio playback, or rich-text editing.

## Requirements

- Xcode 27.1 or newer with the Swift 6.4 compiler
- iOS 18 or newer
- macOS 15 or newer

The project builds against the latest SDK selected by Xcode while retaining the
deployment targets above.

## Run

1. Open `BriefScribe.xcodeproj`.
2. Select the shared `BriefScribe` scheme.
3. Choose an iOS device/simulator or **My Mac**, then build and run.
4. Allow microphone access when prompted.

A physical device or Mac with an available microphone is needed to verify real
capture. The first run creates a local meeting automatically.

## Project layout

```text
AudioNexus/
  AudioNexus.swift          Capture protocol, AVAudioEngine adapter, WAV ownership
BriefScribe/
  BriefScribeApp.swift      App entry point and scene lifecycle handling
  ContentView.swift         SwiftUI meeting list, recorder controls, Markdown editor
  Domain.swift              Meeting model and recording state machine
  Persistence.swift         Atomic JSON meeting repository
  WorkspaceModel.swift      UI orchestration and dependency boundary
BriefScribeTests/
  BriefScribeTests.swift    State, persistence, and temporary-file tests
```

`AudioNexus` is the name of the local capture module in this repository; it is
not a bundled third-party SDK. Its protocol boundary is the intended integration
point if a proprietary AudioNexus implementation is introduced later.

## Architecture

```mermaid
flowchart LR
    UI[SwiftUI views] --> VM[WorkspaceModel]
    VM --> SM[MeetingSessionMachine]
    VM --> AC[AudioCapturing protocol]
    VM --> MP[MeetingPersisting protocol]
    AC --> AV[AVAudioNexusCapture]
    AV --> WAV[TemporaryWAVStore]
    MP --> MR[MeetingRepository actor]
    MR --> JSON[Application Support JSON]
```

### Dependency and concurrency rules

- `ContentView` renders state and forwards user intent; it does not capture audio
  or access files directly.
- `WorkspaceModel` is `@MainActor` and is the only UI-facing coordinator. It
  sequences capture, state transitions, meeting selection, and persistence.
- `MeetingSessionMachine` is a value type with no I/O. It rejects invalid
  transitions and is independently testable.
- `AudioCapturing` isolates the app from `AVAudioEngine`. Tests and future capture
  providers can replace the live implementation without changing the UI.
- `MeetingPersisting` isolates storage. `MeetingRepository` is an actor, so JSON
  reads and writes are serialized away from UI state.
- The real-time audio callback writes through a small locked writer because
  `AVAudioFile` is not concurrency-safe.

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
- `recording` begins only after `AVAudioEngine` starts and owns a temporary URL.
- `stopped` retains `TemporaryRecording` metadata and its WAV URL until the user
  discards it, starts another recording, or changes meetings.
- Capture/setup/write failures return the machine to `ready` and clean up partial
  files.
- iOS stops an active recording when its scene deactivates, avoiding unsupported
  background capture. macOS keeps recording when the window loses focus.

## AudioNexus and temporary WAV lifecycle

`AVAudioNexusCapture` requests microphone permission, configures the iOS audio
session when applicable, installs an input-node tap, and writes 16-bit linear
PCM WAV data. The macOS target includes the App Sandbox audio-input entitlement;
both platforms declare a microphone usage description.

Temporary files are owned exclusively by:

```text
FileManager.default.temporaryDirectory/BriefScribe-AudioNexus/
```

Ownership checks prevent the cleanup code from deleting files outside that
directory. A stopped WAV is deliberately transient: it is removed when
discarded or replaced, and abandoned WAV files are purged on the next launch.
Audio paths are never stored in the meeting JSON.

If durable audio is added later, move the completed file into Application
Support before persisting its relative path. Do not persist a temporary URL.

## Meeting and note persistence

`Meeting` stores:

- stable UUID
- title
- plain Markdown source
- creation and update timestamps
- timestamp of the last completed recording

`MeetingRepository` encodes the complete meeting array as human-readable JSON
with stable key ordering and writes it atomically to:

```text
Application Support/BriefScribe/meetings.json
```

Title and note changes use a short 300 ms debounce. Pending changes are flushed
when the scene deactivates. Startup temporary-file cleanup is isolated from JSON
loading, so a cleanup failure cannot prevent valid notes from loading.

The Markdown editor is intentionally a monospaced `TextEditor`; no attributed
string or rich-text document model exists yet.

## Tests

The unit-test target covers:

- valid and invalid meeting-state transitions
- recovery from a failed recording start
- JSON persistence round trips
- owned temporary-WAV purging
- protection against deleting files outside the owned temporary directory

Run tests in Xcode with **Product → Test**, or from macOS:

```sh
xcodebuild test \
  -project BriefScribe.xcodeproj \
  -scheme BriefScribe \
  -destination 'platform=macOS'
```

## Safe extension points

- **New capture backend:** conform to `AudioCapturing` and inject it into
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
- Persistence is a single local JSON file with no migration layer yet.
- Audio interruption and route-change recovery beyond scene deactivation remain
  future work.
