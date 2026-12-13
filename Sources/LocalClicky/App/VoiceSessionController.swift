//
//  VoiceSessionController.swift
//  LocalClicky
//
//  Coordinates push-to-talk and drive shortcut transitions, audio power updates,
//  and dictation start/stop lifecycle for CompanionManager.
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class VoiceSessionController {
    let dictationManager: BuddyDictationManager
    let shortcutMonitor: GlobalPushToTalkShortcutMonitor

    private var shortcutTransitionCancellable: AnyCancellable?
    private var driveShortcutTransitionCancellable: AnyCancellable?
    private var advocateToggleCancellable: AnyCancellable?
    private var liveCompanionToggleCancellable: AnyCancellable?
    private var escapePressedCancellable: AnyCancellable?
    private var voiceStateCancellable: AnyCancellable?
    private var audioPowerCancellable: AnyCancellable?
    private var pendingKeyboardShortcutStartTask: Task<Void, Never>?
    private(set) var activeShortcutIsDrive = false
    /// When `true`, tapping the talk shortcut once starts hands-free recording and
    /// tapping it again stops & submits (lifting fingers on `.released` is ignored).
    var isTapToToggleDictationEnabled: Bool = false {
        didSet {
            if !isTapToToggleDictationEnabled {
                isTapToggleRecordingActive = false
            }
        }
    }
    private var isTapToggleRecordingActive: Bool = false
    private var wasRecordingFromKeyboardShortcut: Bool = false
    private var wasPreparingToRecord: Bool = false

    init(
        dictationManager: BuddyDictationManager,
        shortcutMonitor: GlobalPushToTalkShortcutMonitor
    ) {
        self.dictationManager = dictationManager
        self.shortcutMonitor = shortcutMonitor
    }

    var isDictationInProgress: Bool {
        dictationManager.isDictationInProgress
    }

    var keyDownPublisher: AnyPublisher<Int64, Never> {
        shortcutMonitor.keyDownPublisher.eraseToAnyPublisher()
    }

    var keyDownFlagsPublisher: AnyPublisher<(userData: Int64, flags: UInt64), Never> {
        shortcutMonitor.keyDownFlagsPublisher.eraseToAnyPublisher()
    }

    func bind(
        onAudioPower: @escaping @MainActor (CGFloat) -> Void,
        onVoiceActivity: @escaping @MainActor (_ isRecording: Bool, _ isFinalizing: Bool, _ isPreparing: Bool) -> Void,
        onListeningStarted: @escaping @MainActor () -> Void,
        onTalkPressed: @escaping @MainActor () -> Void,
        onTalkReleased: @escaping @MainActor () -> Void,
        onDrivePressed: @escaping @MainActor () -> Void,
        onDriveReleased: @escaping @MainActor () -> Void,
        onEscapePressed: @escaping @MainActor () -> Void = {},
        onAdvocateToggle: @escaping @MainActor () -> Void = {},
        onLiveCompanionToggle: @escaping @MainActor () -> Void = {}
    ) {
        dictationManager.onListeningStarted = onListeningStarted
        wasRecordingFromKeyboardShortcut = dictationManager.isRecordingFromKeyboardShortcut
        wasPreparingToRecord = dictationManager.isPreparingToRecord

        audioPowerCancellable = dictationManager.$currentAudioPowerLevel
            .receive(on: DispatchQueue.main)
            .sink { powerLevel in
                onAudioPower(powerLevel)
            }

        voiceStateCancellable = dictationManager.$isRecordingFromKeyboardShortcut
            .combineLatest(
                dictationManager.$isFinalizingTranscript,
                dictationManager.$isPreparingToRecord
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRecording, isFinalizing, isPreparing in
                if let self {
                    let recordingEnded = self.wasRecordingFromKeyboardShortcut && !isRecording
                    let prepareEndedWithoutRecording = self.wasPreparingToRecord && !isPreparing && !isRecording
                    if recordingEnded || prepareEndedWithoutRecording {
                        self.isTapToggleRecordingActive = false
                    }
                    self.wasRecordingFromKeyboardShortcut = isRecording
                    self.wasPreparingToRecord = isPreparing
                }
                onVoiceActivity(isRecording, isFinalizing, isPreparing)
            }

        shortcutTransitionCancellable = shortcutMonitor
            .shortcutTransitionPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transition in
                guard let self else { return }
                if self.isTapToToggleDictationEnabled {
                    switch transition {
                    case .pressed:
                        guard !self.activeShortcutIsDrive else { return }
                        if self.isTapToggleRecordingActive || self.dictationManager.isRecordingFromKeyboardShortcut {
                            self.isTapToggleRecordingActive = false
                            onTalkReleased()
                        } else if !self.dictationManager.isDictationInProgress {
                            self.isTapToggleRecordingActive = true
                            self.activeShortcutIsDrive = false
                            onTalkPressed()
                        }
                    case .released, .none:
                        break
                    }
                } else {
                    switch transition {
                    case .pressed:
                        guard !self.dictationManager.isDictationInProgress else { return }
                        self.activeShortcutIsDrive = false
                        onTalkPressed()
                    case .released:
                        guard !self.activeShortcutIsDrive else { return }
                        onTalkReleased()
                    case .none:
                        break
                    }
                }
            }

        driveShortcutTransitionCancellable = shortcutMonitor
            .driveShortcutTransitionPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transition in
                guard let self else { return }
                switch transition {
                case .pressed:
                    guard !self.dictationManager.isDictationInProgress else { return }
                    self.activeShortcutIsDrive = true
                    onDrivePressed()
                case .released:
                    guard self.activeShortcutIsDrive else { return }
                    self.activeShortcutIsDrive = false
                    onDriveReleased()
                case .none:
                    break
                }
            }

        escapePressedCancellable = shortcutMonitor
            .escapePressedPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.isTapToggleRecordingActive = false
                onEscapePressed()
            }

        advocateToggleCancellable = shortcutMonitor
            .advocateTogglePublisher
            .receive(on: DispatchQueue.main)
            .sink {
                onAdvocateToggle()
            }

        liveCompanionToggleCancellable = shortcutMonitor
            .liveCompanionTogglePublisher
            .receive(on: DispatchQueue.main)
            .sink {
                onLiveCompanionToggle()
            }
    }

    func setShortcutMonitoringActive(_ active: Bool) {
        if active {
            shortcutMonitor.start()
        } else {
            shortcutMonitor.stop()
        }
    }

    func reloadDriveShortcut() {
        shortcutMonitor.reloadDriveShortcut()
    }

    func reloadAdvocateShortcut() {
        shortcutMonitor.reloadAdvocateShortcut()
    }

    func setLiveCompanionShortcut(_ option: BuddyPushToTalkShortcut.ShortcutOption) {
        shortcutMonitor.setLiveCompanionShortcutOption(option)
    }

    func reloadLiveCompanionShortcut() {
        shortcutMonitor.reloadLiveCompanionShortcut()
    }

    func beginDictation(onTranscript: @escaping @MainActor (String) -> Void) {
        pendingKeyboardShortcutStartTask?.cancel()
        pendingKeyboardShortcutStartTask = Task { [weak self] in
            guard let self else { return }
            await self.dictationManager.startPushToTalkFromKeyboardShortcut(
                currentDraftText: "",
                updateDraftText: { _ in },
                submitDraftText: { finalTranscript in
                    onTranscript(finalTranscript)
                }
            )
        }
    }

    func endDictation() {
        isTapToggleRecordingActive = false
        pendingKeyboardShortcutStartTask?.cancel()
        pendingKeyboardShortcutStartTask = nil
        dictationManager.stopPushToTalkFromKeyboardShortcut()
    }

    func stopAll() {
        isTapToggleRecordingActive = false
        activeShortcutIsDrive = false
        wasRecordingFromKeyboardShortcut = false
        wasPreparingToRecord = false
        shortcutMonitor.stop()
        pendingKeyboardShortcutStartTask?.cancel()
        pendingKeyboardShortcutStartTask = nil
        dictationManager.cancelCurrentDictation()
        shortcutTransitionCancellable?.cancel()
        shortcutTransitionCancellable = nil
        driveShortcutTransitionCancellable?.cancel()
        driveShortcutTransitionCancellable = nil
        advocateToggleCancellable?.cancel()
        advocateToggleCancellable = nil
        liveCompanionToggleCancellable?.cancel()
        liveCompanionToggleCancellable = nil
        escapePressedCancellable?.cancel()
        escapePressedCancellable = nil
        voiceStateCancellable?.cancel()
        voiceStateCancellable = nil
        audioPowerCancellable?.cancel()
        audioPowerCancellable = nil
    }
}
