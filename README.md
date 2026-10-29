# BriefScribe

BriefScribe is a deliberately small SwiftUI meeting-notes app for iOS and macOS.
The first slice records microphone audio into a temporary WAV file, manages the
recording with an explicit state machine, and persists editable Markdown notes
locally.

## Requirements

- Xcode 27.1 or newer (Swift 6.4)
- iOS 18 or newer
- macOS 15 or newer

## Run

1. Open `BriefScribe.xcodeproj`.
2. Select the `BriefScribe` scheme and an iOS simulator/device or **My Mac**.
3. Build and run.
4. Allow microphone access when prompted.

Physical devices are required to exercise real microphone capture reliably.

## Architecture

- `AudioNexus` is a local capture module. Its `AudioCapturing` protocol isolates
  the app from the current `AVAudioEngine` implementation.
- `MeetingSessionMachine` owns the valid ready → recording → stopped transitions.
- `MeetingRepository` atomically stores meetings as JSON in Application Support.
- WAV files live only under the app's temporary directory. They can be discarded
  explicitly, are replaced before a new recording, and are purged on next launch.

Calendar integration, transcription/LLM features, and rich-text editing are
intentionally outside this slice.
