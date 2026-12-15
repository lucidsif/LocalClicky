//
//  AgentSessionSupport.swift
//  LocalClicky
//
//  Shared UI-positioning, VoiceOver-announcement, and foreground-interlock
//  helpers used across agent runs and step-card panels.
//

import AppKit
import Combine
import Foundation
import LocalBrainKit

enum AgentCardMargins {
    static let edgeMargin: CGFloat = 16

    /// Returns a visible frame on the requested screen (falling back to main/first).
    @MainActor
    static func visibleFrame(for screen: NSScreen?) -> CGRect {
        (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
    }

    /// Clamps a panel origin so a card of `size` remains fully within `visibleFrame`
    /// inset by `margin` across multi-monitor setups.
    static func clampedOrigin(
        _ origin: CGPoint,
        size: CGSize,
        in visibleFrame: CGRect,
        margin: CGFloat = edgeMargin
    ) -> CGPoint {
        guard !visibleFrame.isEmpty else { return origin }
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - size.width - margin)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - size.height - margin)
        return CGPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }

    /// Returns a top-right frame for `size` inside `visibleFrame`, clamped to stay on screen.
    static func safeFrame(
        size: CGSize,
        in visibleFrame: CGRect,
        margin: CGFloat = edgeMargin
    ) -> CGRect {
        let desired = CGPoint(
            x: visibleFrame.maxX - size.width - margin,
            y: visibleFrame.maxY - size.height - margin
        )
        return CGRect(
            origin: clampedOrigin(desired, size: size, in: visibleFrame, margin: margin),
            size: size
        )
    }

    /// Returns a clamped frame for the given `CardPlacement.Corner` inside `visibleFrame`.
    static func safeFrame(
        for corner: CardPlacement.Corner,
        cardSize: CGSize,
        in visibleFrame: CGRect,
        margin: CGFloat = edgeMargin
    ) -> CGRect {
        let raw = CardPlacement.rect(for: corner, cardSize: cardSize, in: visibleFrame, margin: margin)
        return CGRect(
            origin: clampedOrigin(raw.origin, size: cardSize, in: visibleFrame, margin: margin),
            size: cardSize
        )
    }
}

enum AgentAccessibilityAnnouncement {
    @MainActor
    static func post(_ text: String, priority: NSAccessibilityPriorityLevel = .high) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: priority.rawValue,
            ]
        )
    }
}

/// Watches for user keyboard presses and mouse travel (>= `InputInterlock` threshold)
/// during foreground agent runs, firing `onUserTakeover` once the user intervenes.
/// Also provides an always-on lightweight global + local `Esc × 2` panic kill switch
/// that works across both background AX and foreground runs.
@MainActor
final class AgentInterlockMonitor {
    private static let mousePollSeconds = 0.05

    private var mouseTimer: Timer?
    private var lastMouseLocation: CGPoint?
    private var cumulativeMouseTravel: Double = 0
    private var sensitivity: InterlockSensitivity = .standard
    private var keyDownCancellable: AnyCancellable?
    private var panicKillSwitch = DoubleEscapeKillSwitch()
    private var panicGlobalMonitor: Any?
    private var panicLocalMonitor: Any?
    private var onPanicStopHandler: (@MainActor () -> Void)?
    private(set) var isActive = false
    private(set) var isPanicMonitorActive = false
    var isPaused = false {
        didSet {
            if isPaused && !oldValue {
                resetMouseBaseline()
            }
        }
    }

    func start(
        keyDowns: AnyPublisher<(userData: Int64, flags: UInt64), Never>,
        sensitivity: InterlockSensitivity = .standard,
        onUserTakeover: @escaping @MainActor () -> Void
    ) {
        guard !isActive else { return }
        isActive = true
        self.sensitivity = sensitivity
        lastMouseLocation = nil
        cumulativeMouseTravel = 0

        let timer = Timer(timeInterval: Self.mousePollSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkMouse(onUserTakeover: onUserTakeover)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer

        keyDownCancellable = keyDowns
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self, self.isActive, !self.isPaused else { return }
                if InputInterlock.shouldStop(
                    keyDownWithUserData: event.userData,
                    modifierFlagsRawValue: event.flags
                ) {
                    onUserTakeover()
                }
            }
    }

    /// Starts a lightweight global + local `Esc × 2` (within `DoubleEscapeKillSwitch.windowSeconds`)
    /// panic kill switch that stays armed across both background AX and foreground runs, even while
    /// foreground mouse/key interlocks are inactive or paused.
    func startPanicEscapeMonitor(onPanicStop: @escaping @MainActor () -> Void) {
        stopPanicEscapeMonitor()
        panicKillSwitch.reset()
        onPanicStopHandler = onPanicStop
        isPanicMonitorActive = true

        panicGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard !event.isARepeat else { return }
            let keyCode = Int64(event.keyCode)
            let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
            let now = ProcessInfo.processInfo.systemUptime
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handlePanicKeyDown(keyCode: keyCode, userData: userData, at: now)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handlePanicKeyDown(keyCode: keyCode, userData: userData, at: now)
                }
            }
        }

        panicLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if !event.isARepeat {
                let keyCode = Int64(event.keyCode)
                let userData = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
                let now = ProcessInfo.processInfo.systemUptime
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handlePanicKeyDown(keyCode: keyCode, userData: userData, at: now)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.handlePanicKeyDown(keyCode: keyCode, userData: userData, at: now)
                    }
                }
            }
            return event
        }
    }

    func stopPanicEscapeMonitor() {
        isPanicMonitorActive = false
        onPanicStopHandler = nil
        panicKillSwitch.reset()
        if let monitor = panicGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            panicGlobalMonitor = nil
        }
        if let monitor = panicLocalMonitor {
            NSEvent.removeMonitor(monitor)
            panicLocalMonitor = nil
        }
    }

    func resetMouseBaseline() {
        lastMouseLocation = nil
        cumulativeMouseTravel = 0
    }

    func stop() {
        isActive = false
        isPaused = false
        mouseTimer?.invalidate()
        mouseTimer = nil
        lastMouseLocation = nil
        cumulativeMouseTravel = 0
        keyDownCancellable?.cancel()
        keyDownCancellable = nil
        stopPanicEscapeMonitor()
    }

    private func handlePanicKeyDown(keyCode: Int64, userData: Int64, at now: TimeInterval) {
        guard isPanicMonitorActive else { return }
        guard panicKillSwitch.recordKeyDown(keyCode: keyCode, userData: userData, at: now) else {
            return
        }
        DriveInputExecutor.releaseAllHeldInputs()
        let handler = onPanicStopHandler
        stopPanicEscapeMonitor()
        handler?()
    }

    private func checkMouse(onUserTakeover: @MainActor () -> Void) {
        guard isActive, !isPaused else { return }
        let location = NSEvent.mouseLocation
        guard let previous = lastMouseLocation else {
            lastMouseLocation = location
            return
        }
        let stepTravel = hypot(location.x - previous.x, location.y - previous.y)
        lastMouseLocation = location
        if stepTravel > 0 {
            cumulativeMouseTravel += stepTravel
        }
        if InputInterlock.shouldStop(
            stepTravel: stepTravel,
            cumulativeTravel: cumulativeMouseTravel,
            sensitivity: sensitivity
        ) {
            onUserTakeover()
        }
    }
}
