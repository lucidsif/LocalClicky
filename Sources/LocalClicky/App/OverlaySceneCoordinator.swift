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
    let sketchControlsPill = SketchControlsPillWindowManager()
    let inkTrail: InkTrailModel
    let assistantMarks: AssistantMarksModel
    let keptMarks: AssistantMarksModel

    var onKeepSketch: (@MainActor () -> Void)?
    var onClearSketch: (@MainActor () -> Void)?
    var onToggleSketchPause: (@MainActor () -> Void)?
    var onReplaySketch: (@MainActor () -> Void)?
    var onAssistantMarksAutoCleared: (@MainActor () -> Void)?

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
        self.assistantMarks.onAutoCleared = { [weak self] in
            self?.sketchControlsPill.hide()
            self?.onAssistantMarksAutoCleared?()
        }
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
        sketchControlsPill.hide()
    }

    func cancelScheduledMarksClear() {
        marksClearTask?.cancel()
        marksClearTask = nil
    }

    func togglePause() {
        assistantMarks.togglePause()
        onToggleSketchPause?()
    }

    func replay() {
        assistantMarks.replay(reduceMotion: InkDisplayOptions.current().reduceMotion)
        onReplaySketch?()
    }

    @discardableResult
    func addMark(
        _ drawing: InkDrawing,
        mapping: ScreenMapping,
        showsLabels: Bool,
        toKeptLayer: Bool,
        reduceMotion: Bool,
        showsBackdropPlate: Bool = false
    ) -> Bool {
        let overlayDrawing = MarkGeometryBuilder.overlayDrawing(from: drawing, mapping: mapping)
        let handDrawn = showsBackdropPlate
        let geometry = handDrawn
            ? HandDrawnStrokeBuilder.geometry(for: overlayDrawing)
            : MarkGeometryBuilder.geometry(for: overlayDrawing)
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
        let color = overlayDrawing.color
        let isFilledBox: Bool
        let boxRect: CGRect?
        if case .shape(let kind, let overlayPoints, _) = overlayDrawing, kind == .box {
            isFilledBox = true
            if overlayPoints.count == 2 {
                boxRect = CGRect(
                    x: min(overlayPoints[0].x, overlayPoints[1].x),
                    y: min(overlayPoints[0].y, overlayPoints[1].y),
                    width: abs(overlayPoints[1].x - overlayPoints[0].x),
                    height: abs(overlayPoints[1].y - overlayPoints[0].y)
                )
            } else if overlayPoints.count >= 3,
                      let bounding = InkGeometry.boundingBox(overlayPoints),
                      bounding.width > 0, bounding.height > 0 {
                boxRect = bounding
            } else {
                boxRect = nil
            }
        } else {
            isFilledBox = false
            boxRect = nil
        }

        if toKeptLayer {
            keptSketchWindows.show(marks: keptMarks, inkTrail: inkTrail)
            keptMarks.add(
                geometry: geometry,
                displayFrame: mapping.displayFrame,
                reduceMotion: reduceMotion,
                label: label,
                color: color,
                isFilledBox: isFilledBox,
                boxRect: boxRect,
                showsBackdropPlate: showsBackdropPlate,
                handDrawn: handDrawn
            )
        } else {
            assistantMarks.add(
                geometry: geometry,
                displayFrame: mapping.displayFrame,
                reduceMotion: reduceMotion,
                label: label,
                color: color,
                isFilledBox: isFilledBox,
                boxRect: boxRect,
                showsBackdropPlate: showsBackdropPlate,
                handDrawn: handDrawn
            )
            if showsBackdropPlate {
                updateSketchControlsPill(for: mapping.displayFrame)
            }
        }
        return true
    }

    func addMotion(
        _ motion: SketchMotionTag,
        mapping: ScreenMapping,
        toKeptLayer: Bool
    ) {
        let overlayPoints = motion.points.map { mapping.overlayPoint(forImagePoint: $0) }
        guard !overlayPoints.isEmpty else { return }
        if toKeptLayer {
            keptSketchWindows.show(marks: keptMarks, inkTrail: inkTrail)
            keptMarks.addMotion(
                kind: motion.kind,
                overlayPoints: overlayPoints,
                color: motion.color,
                durationSeconds: motion.durationSeconds,
                displayFrame: mapping.displayFrame
            )
        } else {
            assistantMarks.addMotion(
                kind: motion.kind,
                overlayPoints: overlayPoints,
                color: motion.color,
                durationSeconds: motion.durationSeconds,
                displayFrame: mapping.displayFrame
            )
        }
    }

    func updateSketchControlsPill(for displayFrame: CGRect) {
        let conceptualMarks = assistantMarks.marks.filter { $0.displayFrame == displayFrame && $0.showsBackdropPlate }
        guard !conceptualMarks.isEmpty,
              let plate = SketchBackdropBounds.plateRect(for: conceptualMarks.map(\.geometry), in: displayFrame.size) else {
            sketchControlsPill.hide()
            return
        }
        sketchControlsPill.showOrUpdate(
            marks: assistantMarks,
            plateRect: plate,
            screenFrame: displayFrame,
            onTogglePause: { [weak self] in self?.togglePause() },
            onReplay: { [weak self] in self?.replay() },
            onKeep: { [weak self] in self?.onKeepSketch?() },
            onClear: { [weak self] in self?.onClearSketch?() }
        )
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
        sketchControlsPill.hide()
        clearKeptLayer()
    }
}
