---
id: task-104
title: "Refactor LocalClicky SwiftPM Target Boundaries (ClickyChromeKit & LocalVoiceKit Free of Screen Recording/AX/CUA) and Dead-Code Cleanup"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - architecture
  - refactor
  - swiftpm
  - mizan-prep
  - security
dependencies:
  - task-103
priority: high
---

## Description

Prepare the LocalClicky SwiftPM repository as the clean foundation for unified native SwiftUI `Mizan.app` (Stage 0 all-in-one bundle with zero-TCC main app + embedded `MizanScreenHelper.app` + zero-TCC `MizanConfirmHelper.app`):
1. Extract **`LocalVoiceKit`** (`Sources/LocalVoiceKit/`, depends ONLY on `LocalBrainKit` + `CSherpaOnnx`): all local STT/TTS/Speaker-ID/Full-Duplex AEC audio engines (`SherpaModelLocator`, `SequentialWAVAudioPlayer`, `AppleSpeechSynthesisClient`, `PiperSpeechSynthesisClient`, `SpeechSynthesizing`, `BuddyAudioConversionSupport`, `BuddyTranscriptionProvider`, `AppleSpeechTranscriptionProvider`, `LocalSpeechServerTranscriptionProvider`, `SherpaWhisperTranscriptionProvider`, `SherpaSpeakerEmbeddingProvider`, `AdvocateAudioListener`). Zero `ScreenCaptureKit`, zero `LocalClickyActions`, zero `ApplicationServices` AX, zero `CGEvent`.
2. Extract **`ClickyChromeKit`** (`Sources/ClickyChromeKit/`, depends ONLY on `LocalBrainKit` + AppKit/SwiftUI/WebKit): reusable window/HUD chrome (`DesignSystem`, `TopRightHUDRegistry` + `AgentCardMargins`, `ChatHistoryNotchWindow`, `LiveCompanionOverlayWindow`, `VisualStagePanel`, `AdvocateOverlayWindow`). Zero `ScreenCaptureKit`, zero `LocalClickyActions`, zero `ApplicationServices` AX, zero `CGEvent`, zero `CSherpaOnnx`.
3. Remove dead legacy `leanring-buddy` files and unused methods (`CompanionResponseOverlay.swift`, `AppBundleConfiguration.swift`, dead window-shrinking/positioning methods in `WindowPositionManager.swift`).
4. Add static boundary verification tests (`Tests/LocalBrainKitTests/TargetBoundaryTests.swift`) proving zero TCC/CUA/ScreenCaptureKit tokens or imports in `ClickyChromeKit` and `LocalVoiceKit`.
5. Keep `LocalClicky.app` compiling, linking, and passing 100% of existing tests (`1,506+` `swift test`, `40/40` `CUABench`, `--selftest`, `--drive-sim`, `-c release`, and `13/13` live Studio Broker E2E).

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `Package.swift` exports `LocalVoiceKit` and `ClickyChromeKit` library products/targets with zero dependency on `LocalClickyActions`, `ScreenCaptureKit`, or `ApplicationServices`.
- [x] #2 `TopRightHUDRegistry` and `AgentCardMargins` are extracted cleanly into `ClickyChromeKit/TopRightHUDRegistry.swift`.
- [x] #3 Dead legacy files (`CompanionResponseOverlay.swift`, `AppBundleConfiguration.swift`) and unused `WindowPositionManager` methods are removed cleanly.
- [x] #4 `TargetBoundaryTests` statically asserts zero `ScreenCaptureKit`, `LocalClickyActions`, `ApplicationServices`, `AXUIElement`, `CGEvent`, `SCShareableContent`, `CGRequestScreenCaptureAccess`, or `AXIsProcessTrusted` in non-comment code across `Sources/ClickyChromeKit/`, `Sources/LocalVoiceKit/`, and transitive dependency `Sources/LocalBrainKit/` (noting `LocalVoiceKit` still legitimately owns Microphone + Speech Recognition).
- [x] #5 Full `swift test`, `CUABench` Suites 1–8, `--selftest`, `--drive-sim`, `-c release --product LocalClicky`, and live Studio Broker E2E all pass with zero warnings.
<!-- AC:END -->

## Implementation Notes
- Extracted `LocalVoiceKit` (12 files; depends only on `LocalBrainKit` + `CSherpaOnnx`) and `ClickyChromeKit` (6 files including `TopRightHUDRegistry.swift`; depends only on `LocalBrainKit` + AppKit/SwiftUI/WebKit) in `Package.swift`.
- Removed dead legacy `CompanionResponseOverlay.swift`, `AppBundleConfiguration.swift`, and 4 unused `WindowPositionManager` methods.
- Added static boundary enforcement in `Tests/LocalBrainKitTests/TargetBoundaryTests.swift`.
- Verified: `1,509 / 1,509` `swift test` PASS (0 warnings), `CUABench` Suites 1–8 (`40/40`) PASS, `--selftest` PASS, `--drive-sim` PASS, `swift build -c release --product LocalClicky` PASS (0 warnings, `48.85 s`), and `13 / 13` live Studio Broker E2E PASS (`24.4 s`).
