//
//  GlobalPushToTalkShortcutMonitor.swift
//  leanring-buddy
//
//  Captures push-to-talk keyboard shortcuts while makesomething is running in the
//  background. Uses a listen-only CGEvent tap so modifier-only shortcuts like
//  ctrl + option behave more like a real system-wide voice tool.
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import LocalBrainKit

@MainActor
final class GlobalPushToTalkShortcutMonitor: ObservableObject {
    let shortcutTransitionPublisher = PassthroughSubject<BuddyPushToTalkShortcut.ShortcutTransition, Never>()
    /// Emits when the user taps plain Escape (no modifiers, non-synthetic) to stop talking.
    let escapePressedPublisher = PassthroughSubject<Void, Never>()
    /// The event user data of every key press, so an agent run can tell its own keys from the user's.
    let keyDownPublisher = PassthroughSubject<Int64, Never>()
    /// The same with the modifier flags held (CGEventFlags raw value), for a drive run in the foreground.
    let keyDownFlagsPublisher = PassthroughSubject<(userData: Int64, flags: UInt64), Never>()
    /// The drive turn's own key (ModelPreferences.driveShortcut), separate from the normal one.
    let driveShortcutTransitionPublisher = PassthroughSubject<BuddyPushToTalkShortcut.ShortcutTransition, Never>()
    private var driveShortcutOption: BuddyPushToTalkShortcut.ShortcutOption = ModelPreferences.driveShortcut
    private var isDriveShortcutPressed = false
    /// Universal toggle hotkey for Silent Conversational Advocate (fires once on `.pressed`).
    private let advocateToggleSubject = PassthroughSubject<Void, Never>()
    var advocateTogglePublisher: AnyPublisher<Void, Never> {
        advocateToggleSubject.eraseToAnyPublisher()
    }
    var advocateShortcutOption: BuddyPushToTalkShortcut.ShortcutOption = ModelPreferences.advocateShortcut {
        didSet {
            if advocateShortcutOption != oldValue {
                isAdvocateShortcutPressed = false
            }
        }
    }
    private var isAdvocateShortcutPressed = false
    private static let liveCompanionShortcutDefaultsKey = "localClicky.liveCompanionShortcut"
    /// Universal toggle hotkey for Continuous Live Companion (fires once on `.pressed`).
    private let liveCompanionToggleSubject = PassthroughSubject<Void, Never>()
    var liveCompanionTogglePublisher: AnyPublisher<Void, Never> {
        liveCompanionToggleSubject.eraseToAnyPublisher()
    }
    var liveCompanionShortcutOption: BuddyPushToTalkShortcut.ShortcutOption = GlobalPushToTalkShortcutMonitor.storedLiveCompanionShortcut() {
        didSet {
            if liveCompanionShortcutOption != oldValue {
                isLiveCompanionShortcutPressed = false
            }
        }
    }
    private var isLiveCompanionShortcutPressed = false
    private var hasExplicitLiveCompanionShortcutOverride = false
    private var defaultsObserver: NSObjectProtocol?

    private var globalEventTap: CFMachPort?
    private var globalEventTapRunLoopSource: CFRunLoopSource?
    /// Mutated exclusively from the CGEvent tap callback, which runs on
    /// `CFRunLoopGetMain()` and therefore always executes on the main thread.
    /// Published so the overlay can hide immediately on key release without
    /// waiting for the async dictation state pipeline to catch up.
    @Published private(set) var isShortcutCurrentlyPressed = false

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
        if let globalEventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
        }
        if let globalEventTap {
            CFMachPortInvalidate(globalEventTap)
        }
    }

    func start() {
        // If the event tap is already running, don't restart it.
        // Restarting resets isShortcutCurrentlyPressed, which would kill
        // the waveform overlay mid-press when the permission poller calls
        // refreshAllPermissions → start() every few seconds.
        guard globalEventTap == nil else { return }

        driveShortcutOption = ModelPreferences.driveShortcut
        advocateShortcutOption = ModelPreferences.advocateShortcut
        reloadLiveCompanionShortcut()
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: UserDefaults.standard,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reloadDriveShortcut()
                    self?.reloadAdvocateShortcut()
                    self?.reloadLiveCompanionShortcut()
                }
            }
        }

        let monitoredEventTypes: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let eventMask = monitoredEventTypes.reduce(CGEventMask(0)) { currentMask, eventType in
            currentMask | (CGEventMask(1) << eventType.rawValue)
        }

        let eventTapCallback: CGEventTapCallBack = { _, eventType, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let globalPushToTalkShortcutMonitor = Unmanaged<GlobalPushToTalkShortcutMonitor>
                .fromOpaque(userInfo)
                .takeUnretainedValue()

            return MainActor.assumeIsolated {
                globalPushToTalkShortcutMonitor.handleGlobalEventTap(
                    eventType: eventType,
                    event: event
                )
            }
        }

        guard let globalEventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            print("⚠️ Global push-to-talk: couldn't create CGEvent tap")
            return
        }

        guard let globalEventTapRunLoopSource = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            globalEventTap,
            0
        ) else {
            CFMachPortInvalidate(globalEventTap)
            print("⚠️ Global push-to-talk: couldn't create event tap run loop source")
            return
        }

        self.globalEventTap = globalEventTap
        self.globalEventTapRunLoopSource = globalEventTapRunLoopSource

        CFRunLoopAddSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
        CGEvent.tapEnable(tap: globalEventTap, enable: true)
    }

    func stop() {
        isShortcutCurrentlyPressed = false
        isDriveShortcutPressed = false
        isAdvocateShortcutPressed = false
        isLiveCompanionShortcutPressed = false

        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }

        if let globalEventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
            self.globalEventTapRunLoopSource = nil
        }

        if let globalEventTap {
            CFMachPortInvalidate(globalEventTap)
            self.globalEventTap = nil
        }
    }

    /// Reloads the drive shortcut from preferences and releases any in-flight drive press
    /// if the shortcut changed or now collides with the normal talk key.
    func reloadDriveShortcut() {
        let updated = ModelPreferences.driveShortcut
        let changed = updated != driveShortcutOption
        driveShortcutOption = updated
        if isDriveShortcutPressed && (changed || updated.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)) {
            isDriveShortcutPressed = false
            driveShortcutTransitionPublisher.send(.released)
        }
    }

    /// Reloads the Conversational Advocate toggle shortcut from preferences.
    func reloadAdvocateShortcut() {
        let updated = ModelPreferences.advocateShortcut
        let changed = updated != advocateShortcutOption
        advocateShortcutOption = updated
        if isAdvocateShortcutPressed && (
            changed
                || updated.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
                || updated.conflicts(with: driveShortcutOption)
        ) {
            isAdvocateShortcutPressed = false
        }
    }

    /// Explicitly updates the Continuous Live Companion toggle shortcut.
    func setLiveCompanionShortcutOption(_ option: BuddyPushToTalkShortcut.ShortcutOption) {
        hasExplicitLiveCompanionShortcutOverride = true
        let changed = option != liveCompanionShortcutOption
        liveCompanionShortcutOption = option
        if isLiveCompanionShortcutPressed && (changed || liveCompanionShortcutConflicts(option)) {
            isLiveCompanionShortcutPressed = false
        }
    }

    /// Reloads the Continuous Live Companion toggle shortcut from UserDefaults if stored,
    /// preserving any explicit in-memory override when the defaults key is absent.
    func reloadLiveCompanionShortcut() {
        guard let raw = UserDefaults.standard.string(forKey: Self.liveCompanionShortcutDefaultsKey),
              let updated = BuddyPushToTalkShortcut.ShortcutOption(rawValue: raw) else {
            if !hasExplicitLiveCompanionShortcutOverride {
                let fallback: BuddyPushToTalkShortcut.ShortcutOption = .optionCommandSpace
                let changed = fallback != liveCompanionShortcutOption
                liveCompanionShortcutOption = fallback
                if isLiveCompanionShortcutPressed && (changed || liveCompanionShortcutConflicts(fallback)) {
                    isLiveCompanionShortcutPressed = false
                }
            } else if isLiveCompanionShortcutPressed && liveCompanionShortcutConflicts(liveCompanionShortcutOption) {
                isLiveCompanionShortcutPressed = false
            }
            return
        }
        hasExplicitLiveCompanionShortcutOverride = false
        let changed = updated != liveCompanionShortcutOption
        liveCompanionShortcutOption = updated
        if isLiveCompanionShortcutPressed && (changed || liveCompanionShortcutConflicts(updated)) {
            isLiveCompanionShortcutPressed = false
        }
    }

    private static func storedLiveCompanionShortcut() -> BuddyPushToTalkShortcut.ShortcutOption {
        UserDefaults.standard.string(forKey: liveCompanionShortcutDefaultsKey)
            .flatMap(BuddyPushToTalkShortcut.ShortcutOption.init(rawValue:))
            ?? .optionCommandSpace
    }

    private func liveCompanionShortcutConflicts(_ option: BuddyPushToTalkShortcut.ShortcutOption) -> Bool {
        option.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
            || option.conflicts(with: driveShortcutOption)
            || option.conflicts(with: advocateShortcutOption)
    }

    private func handleGlobalEventTap(
        eventType: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            if let globalEventTap {
                CGEvent.tapEnable(tap: globalEventTap, enable: true)
            }
            // The tap was disabled (usually because the main thread was briefly
            // busy and the tap timed out), so we may have MISSED the key-release
            // flagsChanged event. If we still think the shortcut is held, we'd be
            // stuck "listening" forever with no way to release. Treat a disable
            // while-pressed as a release: the worst case is a slightly early end
            // to a hold, which is far better than a wedged listening state that
            // the user can't exit. The next genuine press starts fresh.
            if isShortcutCurrentlyPressed {
                isShortcutCurrentlyPressed = false
                shortcutTransitionPublisher.send(.released)
            }
            if isDriveShortcutPressed {
                isDriveShortcutPressed = false
                driveShortcutTransitionPublisher.send(.released)
            }
            isAdvocateShortcutPressed = false
            isLiveCompanionShortcutPressed = false
            return Unmanaged.passUnretained(event)
        }

        let eventKeyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if eventType == .keyDown {
            let userData = event.getIntegerValueField(.eventSourceUserData)
            keyDownPublisher.send(userData)
            keyDownFlagsPublisher.send((userData, event.flags.rawValue))
            let blockingModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
            if eventKeyCode == 53,
               userData != InputInterlock.agentEventTag,
               event.flags.intersection(blockingModifiers).isEmpty {
                escapePressedPublisher.send()
            }
        }
        let advocateConflicts = advocateShortcutOption.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
            || advocateShortcutOption.conflicts(with: driveShortcutOption)
        if !advocateConflicts {
            let advocateTransition = BuddyPushToTalkShortcut.shortcutTransition(
                for: eventType,
                keyCode: eventKeyCode,
                modifierFlagsRawValue: event.flags.rawValue,
                wasShortcutPreviouslyPressed: isAdvocateShortcutPressed,
                option: advocateShortcutOption
            )
            if advocateTransition == .pressed {
                isAdvocateShortcutPressed = true
                advocateToggleSubject.send()
            } else if advocateTransition == .released {
                isAdvocateShortcutPressed = false
            }
        } else if isAdvocateShortcutPressed {
            isAdvocateShortcutPressed = false
        }

        let liveCompanionConflicts = liveCompanionShortcutConflicts(liveCompanionShortcutOption)
        if !liveCompanionConflicts {
            let liveCompanionTransition = BuddyPushToTalkShortcut.shortcutTransition(
                for: eventType,
                keyCode: eventKeyCode,
                modifierFlagsRawValue: event.flags.rawValue,
                wasShortcutPreviouslyPressed: isLiveCompanionShortcutPressed,
                option: liveCompanionShortcutOption
            )
            if liveCompanionTransition == .pressed {
                isLiveCompanionShortcutPressed = true
                liveCompanionToggleSubject.send()
            } else if liveCompanionTransition == .released {
                isLiveCompanionShortcutPressed = false
            }
        } else if isLiveCompanionShortcutPressed {
            isLiveCompanionShortcutPressed = false
        }

        if !driveShortcutOption.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption) {
            let driveTransition = BuddyPushToTalkShortcut.shortcutTransition(
                for: eventType,
                keyCode: eventKeyCode,
                modifierFlagsRawValue: event.flags.rawValue,
                wasShortcutPreviouslyPressed: isDriveShortcutPressed,
                option: driveShortcutOption
            )
            if driveTransition == .pressed || driveTransition == .released {
                isDriveShortcutPressed = driveTransition == .pressed
                driveShortcutTransitionPublisher.send(driveTransition)
            }
        } else if isDriveShortcutPressed {
            isDriveShortcutPressed = false
            driveShortcutTransitionPublisher.send(.released)
        }

        let shortcutTransition = BuddyPushToTalkShortcut.shortcutTransition(
            for: eventType,
            keyCode: eventKeyCode,
            modifierFlagsRawValue: event.flags.rawValue,
            wasShortcutPreviouslyPressed: isShortcutCurrentlyPressed
        )

        switch shortcutTransition {
        case .none:
            break
        case .pressed:
            isShortcutCurrentlyPressed = true
            shortcutTransitionPublisher.send(.pressed)
        case .released:
            isShortcutCurrentlyPressed = false
            shortcutTransitionPublisher.send(.released)
        }

        return Unmanaged.passUnretained(event)
    }
}
