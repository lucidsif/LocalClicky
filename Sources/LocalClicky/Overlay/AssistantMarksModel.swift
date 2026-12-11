//
//  AssistantMarksModel.swift
//  LocalClicky
//
//  The marks the assistant has drawn this turn (ink out): circles, arrows,
//  lines, curves, polygons and highlight boxes. The response pipeline adds a
//  mark the moment its tag closes in the stream; each overlay window draws the
//  marks that belong to its own display (AssistantMarksLayer).
//
//  Lifecycle:
//    - add: the mark starts at progress 0 and draws on over 0.35 s. With Reduce
//      Motion it appears at once and the group fades in over 0.15 s instead
//      (only for the first mark of a group, since the group is the unit that
//      fades), with no draw-on;
//    - speech ends: after the palette's hold (1.5 s) the whole group fades over
//      the palette's fade time, then clears;
//    - the next key press clears everything at once.
//  Fades animate the whole group's opacity, never a single stroke.
//

import AppKit
import Combine
import LocalBrainKit
import SwiftUI

@MainActor
final class AssistantMarksModel: ObservableObject {
    struct Mark: Identifiable {
        let id = UUID()
        /// The display the mark was drawn for, in global AppKit points. An
        /// overlay shows the mark only when this is its own screen's frame.
        let displayFrame: CGRect
        let geometry: MarkGeometry
        /// A freeform sketch's label for this shape (SketchLabel.swift); nil for every other mark.
        let label: MarkLabel?
        let color: SketchColor
        let isFilledBox: Bool
        let boxRect: CGRect?
        let showsBackdropPlate: Bool
        var drawStartTime: Date
        var usesDrawOnAnimation: Bool
        /// 0...1, how much of the stroke is drawn so far.
        var progress: Double
    }

    struct Motion: Identifiable {
        let id = UUID()
        let displayFrame: CGRect
        let kind: SketchMotionKind
        let overlayPoints: [CGPoint]
        let color: SketchColor
        let durationSeconds: Double
        var startDate: Date
    }

    static let drawOnSeconds: Double = 0.35
    static let reducedMotionFadeInSeconds: Double = 0.15
    static let replayStaggerSeconds: Double = 0.08

    @Published private(set) var marks: [Mark] = []
    @Published private(set) var motions: [Motion] = []
    /// The whole group's opacity. 1 except during a group fade.
    @Published private(set) var groupOpacity: Double = 1
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var activeDrawTip: (displayFrame: CGRect, point: CGPoint)? = nil

    var onAutoCleared: (() -> Void)?

    var isShowing: Bool { !marks.isEmpty || !motions.isEmpty }

    private var clearTask: Task<Void, Never>?
    private var replayTasks: [Task<Void, Never>] = []
    private var replayGeneration: Int = 0
    private var pausedAt: Date?
    private var activeClearHoldRemaining: Double?
    private var activeClearFade: Double?
    private var activeClearTickStart: Date?
    private var lastScheduledHold: Double?
    private var lastScheduledFade: Double?

    /// Adds a mark. `reduceMotion` is read by the caller from the system option.
    func add(
        geometry: MarkGeometry,
        displayFrame: CGRect,
        reduceMotion: Bool,
        label: MarkLabel? = nil,
        color: SketchColor = .blue,
        isFilledBox: Bool = false,
        boxRect: CGRect? = nil,
        showsBackdropPlate: Bool = false
    ) {
        // A new mark during a pending or running fade keeps the group on screen.
        clearTask?.cancel()
        clearTask = nil
        activeClearTickStart = nil
        let startsGroup = marks.isEmpty && motions.isEmpty
        if groupOpacity < 1 { groupOpacity = 1 }

        let now = Date()
        let mark = Mark(
            displayFrame: displayFrame,
            geometry: geometry,
            label: label,
            color: color,
            isFilledBox: isFilledBox,
            boxRect: boxRect,
            showsBackdropPlate: showsBackdropPlate,
            drawStartTime: now,
            usesDrawOnAnimation: !reduceMotion,
            progress: reduceMotion ? 1 : 0
        )
        marks.append(mark)

        if reduceMotion {
            if startsGroup {
                groupOpacity = 0
                DispatchQueue.main.async { [weak self] in
                    withAnimation(.linear(duration: Self.reducedMotionFadeInSeconds)) { self?.groupOpacity = 1 }
                }
            }
        } else {
            // One runloop turn later, so the view first renders progress 0 and
            // the change to 1 animates.
            let id = mark.id
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let index = self.marks.firstIndex(where: { $0.id == id }) {
                    self.marks[index].drawStartTime = Date()
                }
                withAnimation(.linear(duration: Self.drawOnSeconds)) { self.setProgress(1, for: id) }
            }
        }
    }

    /// Adds a continuous motion directive already mapped to display-local overlay points.
    func addMotion(
        kind: SketchMotionKind,
        overlayPoints: [CGPoint],
        color: SketchColor,
        durationSeconds: Double,
        displayFrame: CGRect
    ) {
        clearTask?.cancel()
        clearTask = nil
        activeClearTickStart = nil
        if groupOpacity < 1 { groupOpacity = 1 }

        let motion = Motion(
            displayFrame: displayFrame,
            kind: kind,
            overlayPoints: overlayPoints,
            color: color,
            durationSeconds: durationSeconds,
            startDate: Date()
        )
        motions.append(motion)
    }

    /// Computes the active pen tip in display-local coordinates for cursor-traces-stroke-tip,
    /// without publishing per-frame updates.
    func activeTip(
        for displayFrame: CGRect,
        at date: Date = Date(),
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> CGPoint? {
        guard !reduceMotion, !isPaused else { return nil }
        for mark in marks.reversed() where mark.displayFrame == displayFrame && mark.usesDrawOnAnimation {
            let elapsed = date.timeIntervalSince(mark.drawStartTime)
            guard elapsed >= 0, elapsed < Self.drawOnSeconds else { continue }
            let progress = min(1.0, max(0.0, elapsed / Self.drawOnSeconds))
            if let tip = SketchPathSampler.activeStrokeTip(in: mark.geometry, progress: progress) {
                return tip
            }
        }
        return nil
    }

    /// Pauses or resumes continuous motion animations and the hold-clear timer.
    func togglePause() {
        guard isShowing else { return }
        if !isPaused {
            isPaused = true
            let now = Date()
            pausedAt = now
            if let start = activeClearTickStart, let remaining = activeClearHoldRemaining {
                activeClearHoldRemaining = max(0, remaining - now.timeIntervalSince(start))
            }
            clearTask?.cancel()
            clearTask = nil
            activeClearTickStart = nil
        } else {
            let now = Date()
            if let pausedAt {
                let pausedInterval = now.timeIntervalSince(pausedAt)
                for index in motions.indices {
                    motions[index].startDate = motions[index].startDate.addingTimeInterval(pausedInterval)
                }
                for index in marks.indices {
                    marks[index].drawStartTime = marks[index].drawStartTime.addingTimeInterval(pausedInterval)
                }
            }
            pausedAt = nil
            isPaused = false
            if let remaining = activeClearHoldRemaining, let fade = activeClearFade {
                startClearTask(hold: remaining, fade: fade)
            }
        }
    }

    /// Resets all marks to `progress = 0` and replays draw-on sequentially with a 0.08 s stagger,
    /// while resetting motion `startDate`s.
    func replay(reduceMotion: Bool) {
        guard isShowing else { return }
        cancelReplayTasks()
        clearTask?.cancel()
        clearTask = nil
        activeClearTickStart = nil

        isPaused = false
        pausedAt = nil
        groupOpacity = 1

        let now = Date()
        for index in motions.indices {
            motions[index].startDate = now
        }

        if reduceMotion {
            for index in marks.indices {
                marks[index].usesDrawOnAnimation = false
                marks[index].drawStartTime = now
                marks[index].progress = 1
            }
        } else {
            replayGeneration &+= 1
            let generation = replayGeneration
            for index in marks.indices {
                marks[index].usesDrawOnAnimation = true
                marks[index].progress = 0
                marks[index].drawStartTime = now.addingTimeInterval(Double(index) * Self.replayStaggerSeconds)
            }
            for index in marks.indices {
                let id = marks[index].id
                if index == 0 {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.replayGeneration == generation, !self.isPaused else { return }
                        if let currentIndex = self.marks.firstIndex(where: { $0.id == id }) {
                            self.marks[currentIndex].drawStartTime = Date()
                        }
                        withAnimation(.linear(duration: Self.drawOnSeconds)) { self.setProgress(1, for: id) }
                    }
                } else {
                    let delay = Double(index) * Self.replayStaggerSeconds
                    let task = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        guard !Task.isCancelled, let self, self.replayGeneration == generation, !self.isPaused else { return }
                        if let currentIndex = self.marks.firstIndex(where: { $0.id == id }) {
                            self.marks[currentIndex].drawStartTime = Date()
                        }
                        withAnimation(.linear(duration: Self.drawOnSeconds)) { self.setProgress(1, for: id) }
                    }
                    replayTasks.append(task)
                }
            }
        }

        if let hold = lastScheduledHold, let fade = lastScheduledFade {
            activeClearHoldRemaining = hold
            activeClearFade = fade
            startClearTask(hold: hold, fade: fade)
        }
    }

    private func setProgress(_ value: Double, for id: UUID) {
        guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[index].progress = value
    }

    private func cancelReplayTasks() {
        replayGeneration &+= 1
        for task in replayTasks { task.cancel() }
        replayTasks.removeAll()
    }

    /// Speech has ended: hold, fade the group, clear. A later `add` or
    /// `clearNow` cancels it.
    func scheduleClear(hold: Double, fade: Double) {
        guard isShowing else { return }
        lastScheduledHold = hold
        lastScheduledFade = fade
        activeClearHoldRemaining = hold
        activeClearFade = fade
        guard !isPaused else { return }
        startClearTask(hold: hold, fade: fade)
    }

    private func startClearTask(hold: Double, fade: Double) {
        clearTask?.cancel()
        activeClearTickStart = Date()
        clearTask = Task { [weak self] in
            if hold > 0 {
                try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            }
            guard !Task.isCancelled, let self, !self.isPaused else { return }
            self.activeClearHoldRemaining = 0
            self.activeClearTickStart = nil
            withAnimation(.linear(duration: fade)) { self.groupOpacity = 0 }
            if fade > 0 {
                try? await Task.sleep(nanoseconds: UInt64(fade * 1_000_000_000))
            }
            guard !Task.isCancelled, !self.isPaused else { return }
            self.cancelReplayTasks()
            self.marks = []
            self.motions = []
            self.groupOpacity = 1
            self.isPaused = false
            self.pausedAt = nil
            self.activeDrawTip = nil
            self.activeClearHoldRemaining = nil
            self.activeClearFade = nil
            self.lastScheduledHold = nil
            self.lastScheduledFade = nil
            self.onAutoCleared?()
        }
    }

    /// Clears at once (the next key press, or a new turn).
    func clearNow() {
        cancelReplayTasks()
        clearTask?.cancel()
        clearTask = nil
        activeClearTickStart = nil
        activeClearHoldRemaining = nil
        activeClearFade = nil
        lastScheduledHold = nil
        lastScheduledFade = nil
        pausedAt = nil
        let hadState = isShowing || groupOpacity != 1 || isPaused || activeDrawTip != nil
        guard hadState else { return }
        marks = []
        motions = []
        groupOpacity = 1
        isPaused = false
        activeDrawTip = nil
    }
}
