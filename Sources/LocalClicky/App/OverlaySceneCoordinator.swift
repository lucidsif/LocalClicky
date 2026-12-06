//
//  OverlaySceneCoordinator.swift
//  LocalClicky
//
//  Manages the multi-monitor cursor overlay windows, transient fade-out,
//  assistant marks, and kept-sketch windows on behalf of CompanionManager.
//

import AppKit
import Foundation
import LocalBrainKit

@MainActor
final class OverlaySceneCoordinator {
    let overlayWindowManager: OverlayWindowManager
    let keptSketchWindows: KeptSketchWindowManager
    let inkTrail: InkTrailModel
    let assistantMarks: AssistantMarksModel
    let keptMarks: AssistantMarksModel

    private var transientHideTask: Task<Void, Never>?
    private var marksClearTask: Task<Void, Never>?
    var marksHoldSeconds: Double?

    init(
        overlayWindowManager: OverlayWindowManager,
        keptSketchWindows: KeptSketchWindowManager,
        inkTrail: InkTrailModel,
        assistantMarks: AssistantMarksModel,
        keptMarks: AssistantMarksModel
    ) {
        self.overlayWindowManager = overlayWindowManager
        self.keptSketchWindows = keptSketchWindows
        self.inkTrail = inkTrail
        self.assistantMarks = assistantMarks
        self.keptMarks = keptMarks
    }

    func showOverlay(companionManager: CompanionManager) {
        overlayWindowManager.hasShownOverlayBefore = true
        overlayWindowManager.showOverlay(onScreens: NSScreen.screens, companionManager: companionManager)
    }

    /// Reveals the overlay transiently when the user has the persistent cursor disabled.
    /// Returns `true` if the overlay was newly shown.
    func showTransientOverlayIfNeeded(
        isClickyCursorEnabled: Bool,
        isOverlayVisible: Bool,
        companionManager: CompanionManager
    ) -> Bool {
        cancelTransientHide()
        guard !isClickyCursorEnabled && !isOverlayVisible else { return false }
        showOverlay(companionManager: companionManager)
        return true
    }

    func hideOverlayNow() {
        cancelTransientHide()
        overlayWindowManager.hideOverlay()
    }

    func cancelTransientHide() {
        transientHideTask?.cancel()
        transientHideTask = nil
    }

    func scheduleTransientHideIfNeeded(
        isClickyCursorEnabled: Bool,
        isOverlayVisible: Bool,
        shouldKeepVisible: @escaping @MainActor () -> Bool,
        onHidden: @escaping @MainActor () -> Void
    ) {
        guard !isClickyCursorEnabled && isOverlayVisible else { return }
        transientHideTask?.cancel()
        transientHideTask = Task { [weak self] in
            while shouldKeepVisible() {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.overlayWindowManager.fadeOutAndHideOverlay()
            onHidden()
        }
    }

    func clearKeptLayer() {
        keptMarks.clearNow()
        keptSketchWindows.hide()
    }

    func clearAssistantMarksNow() {
        assistantMarks.clearNow()
    }

    func cancelScheduledMarksClear() {
        marksClearTask?.cancel()
        marksClearTask = nil
    }

    @discardableResult
    func addMark(
        _ drawing: InkDrawing,
        mapping: ScreenMapping,
        showsLabels: Bool,
        toKeptLayer: Bool,
        reduceMotion: Bool
    ) -> Bool {
        let overlayDrawing = MarkGeometryBuilder.overlayDrawing(from: drawing, mapping: mapping)
        let geometry = MarkGeometryBuilder.geometry(for: overlayDrawing)
        guard geometry.passes.contains(where: { !$0.isEmpty }) else { return false }
        // Only a freeform sketch labels its shapes; a circle drawn at a button has no caption.
        var label: MarkLabel?
        if showsLabels, case .shape(let tag) = drawing {
            label = SketchLabelPlacement.label(
                for: overlayDrawing,
                text: tag.label,
                bounds: mapping.displaySizeInPoints
            )
        }
        if toKeptLayer {
            keptSketchWindows.show(marks: keptMarks, inkTrail: inkTrail)
            keptMarks.add(
                geometry: geometry,
                displayFrame: mapping.displayFrame,
                reduceMotion: reduceMotion,
                label: label
            )
        } else {
            assistantMarks.add(
                geometry: geometry,
                displayFrame: mapping.displayFrame,
                reduceMotion: reduceMotion,
                label: label
            )
        }
        return true
    }

    func scheduleMarksClearAfterSpeech(
        hasPendingMarks: @escaping @MainActor () -> Bool,
        isSpeaking: @escaping @MainActor () -> Bool,
        onScheduleFade: @escaping @MainActor (Double) -> Void
    ) {
        guard assistantMarks.isShowing || hasPendingMarks() else { return }
        marksClearTask?.cancel()
        marksClearTask = Task { [weak self] in
            while self != nil, isSpeaking() || hasPendingMarks() {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled else { return }
            let fade = self.inkTrail.style.fade
            let hold = self.marksHoldSeconds ?? fade.hold
            self.marksHoldSeconds = nil
            self.assistantMarks.scheduleClear(hold: hold, fade: fade.fade)
            onScheduleFade(hold + fade.fade + 0.5)
        }
    }

    func stopAll() {
        cancelTransientHide()
        cancelScheduledMarksClear()
        overlayWindowManager.hideOverlay()
        clearKeptLayer()
    }
}
