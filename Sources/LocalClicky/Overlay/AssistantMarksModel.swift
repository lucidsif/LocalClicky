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
        let handDrawn: Bool
        var drawStartTime: Date
        var drawDuration: Double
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

    var onAutoCleared: (() -> Void)?

    var isShowing: Bool { !marks.isEmpty || !motions.isEmpty }

    private var clearTask: Task<Void, Never>?
    private var replayTasks: [Task<Void, Never>] = []
    private var drawCompletionTasks: [UUID: Task<Void, Never>] = [:]
    private var replayGeneration: Int = 0
    private var lastScheduledDrawEnd: Date?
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
        showsBackdropPlate: Bool = false,
        handDrawn: Bool = false
    ) {
        // A new mark during a pending or running fade keeps the group on screen.
        clearTask?.cancel()
        clearTask = nil
        activeClearTickStart = nil
        let startsGroup = marks.isEmpty && motions.isEmpty
        if groupOpacity < 1 { groupOpacity = 1 }

        let now = Date()
        let drawDuration = SketchDrawPacing.duration(for: geometry, handDrawn: handDrawn)
        let startTime = reduceMotion
            ? now
            : SketchDrawPacing.scheduledStart(after: lastScheduledDrawEnd, now: now, handDrawn: handDrawn)

        let mark = Mark(
            displayFrame: displayFrame,
            geometry: geometry,
            label: label,
            color: color,
            isFilledBox: isFilledBox,
            boxRect: boxRect,
            showsBackdropPlate: showsBackdropPlate,
            handDrawn: handDrawn,
            drawStartTime: startTime,
            drawDuration: drawDuration,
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
        } else if handDrawn {
            let endTime = startTime.addingTimeInterval(drawDuration)
            lastScheduledDrawEnd = endTime
            if !isPaused {
                scheduleDrawCompletion(
                    for: mark.id,
                    endTime: endTime,
                    isHandDrawn: true,
                    generation: replayGeneration
                )
            }
        } else {
            // One runloop turn later, so the view first renders progress 0 and
            // the change to 1 animates.
            let id = mark.id
            let generation = replayGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.replayGeneration == generation else { return }
                let actualStart = Date()
                if let index = self.marks.firstIndex(where: { $0.id == id }) {
                    self.marks[index].drawStartTime = actualStart
                }
                withAnimation(.linear(duration: Self.drawOnSeconds)) { self.setProgress(1, for: id) }
                if !self.isPaused {
                    self.scheduleDrawCompletion(
                        for: id,
                        endTime: actualStart.addingTimeInterval(drawDuration),
                        isHandDrawn: false,
                        generation: generation
                    )
                }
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

    /// Time-driven draw progress in `0...1` for a mark at `date`, applying human pen pacing
    /// for hand-drawn conceptual sketches and linear progress for quick screen marks.
    func markDrawProgress(for mark: Mark, at date: Date, reduceMotion: Bool) -> Double {
        if reduceMotion || !mark.usesDrawOnAnimation {
            return 1.0
        }
        let effectiveDate = pausedAt ?? date
        let elapsed = effectiveDate.timeIntervalSince(mark.drawStartTime)
        if elapsed <= 0 {
            return 0.0
        }
        if elapsed >= mark.drawDuration {
            return 1.0
        }
        let linear = elapsed / max(0.001, mark.drawDuration)
        return mark.handDrawn ? SketchDrawPacing.humanPenProgress(linear: linear) : linear
    }

    /// True while any mark on `displayFrame` is still actively drawing on screen.
    func hasActiveDrawAnimations(
        for displayFrame: CGRect,
        at date: Date = Date(),
        reduceMotion: Bool = false
    ) -> Bool {
        guard !reduceMotion else { return false }
        let effectiveDate = pausedAt ?? date
        return marks.contains { mark in
            guard mark.displayFrame == displayFrame, mark.usesDrawOnAnimation else { return false }
            if mark.progress < 1 {
                return true
            }
            return effectiveDate < mark.drawStartTime.addingTimeInterval(mark.drawDuration)
        }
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
            let duration = max(0.001, mark.drawDuration)
            let elapsed = date.timeIntervalSince(mark.drawStartTime)
            guard elapsed >= 0, elapsed < duration else { continue }
            let linear = min(1.0, max(0.0, elapsed / duration))
            let eased = mark.handDrawn ? SketchDrawPacing.humanPenProgress(linear: linear) : linear
            if let tip = SketchPathSampler.activeStrokeTip(in: mark.geometry, progress: eased) {
                return tip
            }
        }
        return nil
    }

    /// Pauses or resumes continuous motion animations, hand-drawn draw-on, and the hold-clear timer.
    func togglePause() {
        guard isShowing else { return }
        if !isPaused {
            isPaused = true
            let now = Date()
            pausedAt = now
            cancelDrawCompletionTasks()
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
                if let scheduledEnd = lastScheduledDrawEnd {
                    lastScheduledDrawEnd = scheduledEnd.addingTimeInterval(pausedInterval)
                }
            }
            pausedAt = nil
            isPaused = false
            let generation = replayGeneration
            for mark in marks where mark.usesDrawOnAnimation {
                let endTime = mark.drawStartTime.addingTimeInterval(mark.drawDuration)
                if mark.handDrawn && mark.progress < 1 {
                    scheduleDrawCompletion(for: mark.id, endTime: endTime, isHandDrawn: true, generation: generation)
                } else if !mark.handDrawn && now < endTime {
                    scheduleDrawCompletion(for: mark.id, endTime: endTime, isHandDrawn: false, generation: generation)
                }
            }
            if let remaining = activeClearHoldRemaining, let fade = activeClearFade {
                startClearTask(hold: remaining, fade: fade)
            }
        }
    }

    /// Resets all marks to `progress = 0` and replays draw-on sequentially (with human pen pacing
    /// for hand-drawn marks and a 0.08 s stagger for standard marks), while resetting motion `startDate`s.
    func replay(reduceMotion: Bool) {
        guard isShowing else { return }
        cancelReplayTasks()
        cancelDrawCompletionTasks()
        clearTask?.cancel()
        clearTask = nil
        activeClearTickStart = nil

        isPaused = false
        pausedAt = nil
        lastScheduledDrawEnd = nil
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
            var handDrawnCursor: Date?
            var standardIndex = 0

            for index in marks.indices {
                marks[index].usesDrawOnAnimation = true
                marks[index].progress = 0
                let id = marks[index].id
                let duration = marks[index].drawDuration

                if marks[index].handDrawn {
                    let start = handDrawnCursor.map { $0.addingTimeInterval(SketchDrawPacing.penLiftSeconds) } ?? now
                    let end = start.addingTimeInterval(duration)
                    marks[index].drawStartTime = start
                    handDrawnCursor = end
                    lastScheduledDrawEnd = end
                    scheduleDrawCompletion(
                        for: id,
                        endTime: end,
                        isHandDrawn: true,
                        generation: generation
                    )
                } else {
                    let delay = Double(standardIndex) * Self.replayStaggerSeconds
                    standardIndex += 1
                    marks[index].drawStartTime = now.addingTimeInterval(delay)
                    if delay == 0 {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.replayGeneration == generation, !self.isPaused else { return }
                            let actualStart = Date()
                            if let currentIndex = self.marks.firstIndex(where: { $0.id == id }) {
                                self.marks[currentIndex].drawStartTime = actualStart
                            }
                            withAnimation(.linear(duration: Self.drawOnSeconds)) { self.setProgress(1, for: id) }
                            self.scheduleDrawCompletion(
                                for: id,
                                endTime: actualStart.addingTimeInterval(duration),
                                isHandDrawn: false,
                                generation: generation
                            )
                        }
                    } else {
                        let task = Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                            guard !Task.isCancelled, let self, self.replayGeneration == generation, !self.isPaused else { return }
                            let actualStart = Date()
                            if let currentIndex = self.marks.firstIndex(where: { $0.id == id }) {
                                self.marks[currentIndex].drawStartTime = actualStart
                            }
                            withAnimation(.linear(duration: Self.drawOnSeconds)) { self.setProgress(1, for: id) }
                            self.scheduleDrawCompletion(
                                for: id,
                                endTime: actualStart.addingTimeInterval(duration),
                                isHandDrawn: false,
                                generation: generation
                            )
                        }
                        replayTasks.append(task)
                    }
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

    private func scheduleDrawCompletion(for id: UUID, endTime: Date, isHandDrawn: Bool, generation: Int) {
        drawCompletionTasks[id]?.cancel()
        // Add a tiny 20 ms settle margin so `Date() >= endTime` when SwiftUI re-evaluates
        // `hasActiveDrawAnimations` and pauses the TimelineView cleanly at 0 CPU.
        let delay = max(0, endTime.timeIntervalSinceNow) + 0.02
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.replayGeneration == generation, !self.isPaused else { return }
            self.drawCompletionTasks.removeValue(forKey: id)
            if isHandDrawn {
                self.setProgress(1, for: id)
            } else {
                self.objectWillChange.send()
            }
        }
        drawCompletionTasks[id] = task
    }

    private func cancelDrawCompletionTasks() {
        for task in drawCompletionTasks.values { task.cancel() }
        drawCompletionTasks.removeAll()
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
            self.cancelDrawCompletionTasks()
            self.marks = []
            self.motions = []
            self.groupOpacity = 1
            self.isPaused = false
            self.pausedAt = nil
            self.lastScheduledDrawEnd = nil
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
        cancelDrawCompletionTasks()
        clearTask?.cancel()
        clearTask = nil
        activeClearTickStart = nil
        activeClearHoldRemaining = nil
        activeClearFade = nil
        lastScheduledHold = nil
        lastScheduledFade = nil
        lastScheduledDrawEnd = nil
        pausedAt = nil
        let hadState = isShowing || groupOpacity != 1 || isPaused
        guard hadState else { return }
        marks = []
        motions = []
        groupOpacity = 1
        isPaused = false
    }
}
