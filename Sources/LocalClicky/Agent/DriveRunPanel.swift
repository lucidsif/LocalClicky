//
//  DriveRunPanel.swift
//  LocalClicky
//
//  The card for a drive run: a list of steps, the question while one is asked, and the end card a run
//  leaves behind. Modelled on AgentRunPanel, with the changes from the accessibility review:
//
//  - A nonactivating panel that is the key window only while a question is up. Progress, refusal and
//    end cards never take key. Return, Enter and Escape answer through CardKeyGuard (no repeats, nothing
//    in the first 400 ms, nothing that was already down), so a stray Return cannot say yes.
//  - The question is one VoiceOver element (action, target, reason, timeout). VoiceOver focus is never
//    moved by a step change; rows are appended with stable ids and keep their text.
//  - After an answer the user's app gets key status back without a click.
//  - The card sits in the corner that does not cover the element a step acts on, never appears in
//    screen captures, shows a 2 pt focus ring on its buttons, and draws a stronger edge under Increase
//    Contrast. It uses no tertiary text colour and no text-only button.
//

import AppKit
import LocalBrainKit
import SwiftUI

/// A panel that can become key only while a question is up, and routes the answer keys through the guard.
final class DriveCardPanel: NSPanel {
    var allowsKey = false
    var onAnswer: ((ConsentAnswer) -> Void)?
    private var keyGuard: CardKeyGuard?
    override var canBecomeKey: Bool { allowsKey }

    override func becomeKey() {
        super.becomeKey()
        guard allowsKey else { return }
        let down = Set(CardKeyGuard.answerKeyCodes.filter {
            CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0))
        })
        keyGuard = CardKeyGuard(becameKeyAt: ProcessInfo.processInfo.systemUptime, keysDown: down)
    }

    override func keyDown(with event: NSEvent) {
        guard allowsKey, CardKeyGuard.answerKeyCodes.contains(event.keyCode) else { return super.keyDown(with: event) }
        route(event.keyCode, isRepeat: event.isARepeat)
    }

    override func keyUp(with event: NSEvent) {
        keyGuard?.keyUp(event.keyCode)
        super.keyUp(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        guard allowsKey else { return super.cancelOperation(sender) }
        route(CardKeyGuard.escapeKeyCode, isRepeat: false)
    }

    private func route(_ keyCode: UInt16, isRepeat: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if let answer = keyGuard?.answer(keyCode: keyCode, isRepeat: isRepeat, at: now) { onAnswer?(answer) }
    }
}

@MainActor
final class DriveCardModel: ObservableObject {
    struct EndCard: Equatable {
        let title: String
        let body: String
    }

    @Published fileprivate(set) var task = ""
    @Published fileprivate(set) var steps = DriveStepList(total: AgentCaps.drive.maxSteps)
    @Published fileprivate(set) var stopNote = ""
    /// The question; non-nil exactly while it is up.
    @Published fileprivate(set) var card: AgentCard?
    /// Timestamp when the active consent card was shown (for the live countdown bar).
    @Published fileprivate(set) var consentAskedAt: Date?
    /// Whether the card names Return and Escape; false when it could not take the keyboard.
    @Published fileprivate(set) var showsKeyHints = true
    @Published fileprivate(set) var end: EndCard?

    // Live run telemetry
    @Published var isDryRun: Bool = false
    @Published var stepCountLabel: String?
    @Published var batchProgressLabel: String?
    @Published var phaseStatus: String?
    @Published var executionModeBadge: String?
    @Published var activeSkillName: String?

    fileprivate func setProgress(task: String, steps: DriveStepList, stopNote: String) {
        self.task = task
        self.steps = steps
        self.stopNote = stopNote
    }
    fileprivate func setCard(_ card: AgentCard?) {
        self.card = card
        self.consentAskedAt = card != nil ? Date() : nil
    }
    fileprivate func setKeyHints(_ shown: Bool) { showsKeyHints = shown }
    fileprivate func setEnd(_ end: EndCard?) { self.end = end }
}

@MainActor
final class DriveRunPanel {
    private static let width: CGFloat = 340
    private static let screenMargin: CGFloat = AgentCardMargins.edgeMargin

    private let model = DriveCardModel()
    private let onAnswer: (ConsentAnswer) -> Void
    private let onStop: () -> Void
    private let onClose: () -> Void
    private var cardPanel: DriveCardPanel?
    private var hostingView: NSHostingView<DriveCardView>?
    /// The element the current step acts on, in AppKit global points, and the screen to sit on.
    private var avoiding: CGRect?
    private var anchorScreen: NSScreen?

    init(onAnswer: @escaping (ConsentAnswer) -> Void, onStop: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.onAnswer = onAnswer
        self.onStop = onStop
        self.onClose = onClose
    }

    /// Sets run-level telemetry metadata at start (dry-run state, execution mode, active skill).
    func setRunMetadata(isDryRun: Bool, executionModeBadge: String?, activeSkillName: String?) {
        model.isDryRun = isDryRun
        model.executionModeBadge = executionModeBadge
        model.activeSkillName = activeSkillName
        model.stepCountLabel = nil
        model.batchProgressLabel = nil
        model.phaseStatus = nil
        if cardPanel?.isVisible == true { fitToContent() }
    }

    func setStepCountLabel(_ label: String?) {
        guard model.stepCountLabel != label else { return }
        model.stepCountLabel = label
        if cardPanel?.isVisible == true { fitToContent() }
    }

    func setBatchProgressLabel(_ label: String?) {
        guard model.batchProgressLabel != label else { return }
        model.batchProgressLabel = label
        if cardPanel?.isVisible == true { fitToContent() }
    }

    func setPhaseStatus(_ status: String?) {
        guard model.phaseStatus != status else { return }
        model.phaseStatus = status
        if cardPanel?.isVisible == true { fitToContent() }
    }

    func setExecutionModeBadge(_ badge: String?) {
        guard model.executionModeBadge != badge else { return }
        model.executionModeBadge = badge
        if cardPanel?.isVisible == true { fitToContent() }
    }

    func setActiveSkillName(_ name: String?) {
        guard model.activeSkillName != name else { return }
        model.activeSkillName = name
        if cardPanel?.isVisible == true { fitToContent() }
    }

    /// Updates the steps and puts the card on screen without taking focus. `target` is the element the
    /// step acts on in Core Graphics global points; the card moves to a corner that does not cover it.
    func showProgress(task: String, steps: DriveStepList, stopNote: String, targetCGFrame: CGRect?, screen: NSScreen?) {
        model.setEnd(nil)
        model.setProgress(task: task, steps: steps, stopNote: stopNote)
        avoiding = targetCGFrame.map(Self.appKitRect)
        anchorScreen = screen
        let panel = ensurePanel()
        applyFrameSync()
        panel.orderFrontRegardless()
        fitToContent()
    }

    /// Shows the question and makes the card the key window, without activating the app.
    func beginAsking(_ card: AgentCard) {
        model.setCard(card)
        let panel = ensurePanel()
        panel.allowsKey = true
        applyFrameSync()
        panel.makeKeyAndOrderFront(nil)
        fitToContent()
    }

    /// Whether the card really is the key window now. A nonactivating panel can silently fail to become
    /// key, and then Return would go to the user's app, so the key hint and the spoken line name Return
    /// only when this is true. Checks once more after a moment before saying no.
    func confirmKeyboardAnswers() async -> Bool {
        var isKey = cardPanel?.isKeyWindow ?? false
        if !isKey {
            try? await Task.sleep(nanoseconds: 100_000_000)
            isKey = cardPanel?.isKeyWindow ?? false
        }
        model.setKeyHints(isKey)
        return isKey
    }

    /// Takes the question down and gives key status back to the app the user was in, without a click.
    func endAsking(restoring app: NSRunningApplication?) {
        model.setCard(nil)
        guard let panel = cardPanel else { return }
        panel.allowsKey = false
        panel.resignKey()
        panel.orderOut(nil)
        applyFrameSync()
        panel.orderFrontRegardless()
        if let app, !app.isTerminated { app.activate(options: []) }
        fitToContent()
    }

    /// The card a run leaves behind. It stays until closed or the next run starts.
    func showEnd(title: String, body: String, steps: DriveStepList) {
        model.setCard(nil)
        model.phaseStatus = nil
        model.batchProgressLabel = nil
        model.setProgress(task: model.task, steps: steps, stopNote: "")
        model.setEnd(DriveCardModel.EndCard(title: title, body: body))
        avoiding = nil
        let panel = ensurePanel()
        applyFrameSync()
        panel.orderFrontRegardless()
        fitToContent()
    }

    func hide() {
        cardPanel?.orderOut(nil)
    }

    private func ensurePanel() -> DriveCardPanel {
        if let cardPanel { return cardPanel }
        let view = DriveCardView(model: model,
                                 onYes: { [weak self] in self?.onAnswer(.yes) },
                                 onNo: { [weak self] in self?.onAnswer(.no) },
                                 onStop: { [weak self] in self?.onStop() },
                                 onClose: { [weak self] in self?.onClose() })
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: Self.width, height: 240)
        hosting.layoutSubtreeIfNeeded()
        let initialSize = CGSize(width: Self.width, height: max(1, hosting.fittingSize.height))
        let initialVisible = AgentCardMargins.visibleFrame(for: anchorScreen)
        let initialCorner = CardPlacement.corner(cardSize: initialSize, in: initialVisible, margin: Self.screenMargin, avoiding: avoiding)
        let initialFrame = AgentCardMargins.safeFrame(for: initialCorner, cardSize: initialSize, in: initialVisible, margin: Self.screenMargin)
        let panel = DriveCardPanel(contentRect: initialFrame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Screenshots, and so the model, never see the card.
        panel.sharingType = .none
        panel.onAnswer = { [weak self] in self?.onAnswer($0) }
        panel.contentView = hosting
        panel.setFrame(initialFrame, display: false)
        cardPanel = panel
        hostingView = hosting
        return panel
    }

    private func applyFrameSync() {
        guard let panel = cardPanel, let hosting = hostingView else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = CGSize(width: Self.width, height: max(1, hosting.fittingSize.height))
        let visible = AgentCardMargins.visibleFrame(for: anchorScreen)
        let corner = CardPlacement.corner(cardSize: size, in: visible, margin: Self.screenMargin, avoiding: avoiding)
        let frame = AgentCardMargins.safeFrame(for: corner, cardSize: size, in: visible, margin: Self.screenMargin)
        panel.setFrame(frame, display: true)
    }

    /// Sizes the card to its content and puts it in a corner that does not cover the target.
    /// SwiftUI lays out on the next turn of the run loop, so this measures then.
    private func fitToContent() {
        DispatchQueue.main.async { [weak self] in
            self?.applyFrameSync()
        }
    }

    /// A Core Graphics global rectangle (top-left origin) as an AppKit one, flipped on the primary screen.
    private static func appKitRect(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

// MARK: - View

private struct DriveCardView: View {
    @ObservedObject var model: DriveCardModel
    let onYes: () -> Void
    let onNo: () -> Void
    let onStop: () -> Void
    let onClose: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @AccessibilityFocusState private var questionFocused: Bool

    private var hasTelemetryRow: Bool {
        model.executionModeBadge != nil
            || model.stepCountLabel != nil
            || model.batchProgressLabel != nil
            || model.activeSkillName != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                HStack(alignment: .center, spacing: 6) {
                    Text(model.isDryRun ? "Clicky is previewing" : "Clicky is driving")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)

                    if model.isDryRun {
                        Text("DRY-RUN · NO CLICKS")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(DS.Colors.warning)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(DS.Colors.warning.opacity(0.16))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .stroke(DS.Colors.warning.opacity(0.45), lineWidth: 0.75)
                                    )
                            )
                    }
                }

                if hasTelemetryRow || model.phaseStatus != nil {
                    telemetryStrip
                        .padding(.top, 2)
                }

                if !model.task.isEmpty {
                    Text(model.task)
                        .font(.system(size: 13))
                        .foregroundColor(DS.Colors.textSecondary)
                        .lineLimit(3)
                        .padding(.top, hasTelemetryRow || model.phaseStatus != nil ? 2 : 0)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if let end = model.end {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text(end.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(end.body)
                        .font(.system(size: 13))
                        .foregroundColor(DS.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }

            if !model.steps.rows.isEmpty { stepList }

            if let card = model.card { question(card) }

            if model.end != nil {
                CardButton(title: "Close", label: "Close", primary: false, action: onClose)
            } else {
                if model.card == nil, !model.stopNote.isEmpty {
                    Text(model.stopNote)
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                CardButton(title: "Stop", label: "Stop", primary: false, action: onStop)
            }
        }
        .padding(DS.Spacing.lg)
        .frame(width: 340, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge)
                .fill(DS.Colors.surface1)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge)
                        .stroke(
                            contrast == .increased
                                ? DS.Colors.borderStrong
                                : (model.isDryRun
                                    ? DS.Colors.warning.opacity(0.42)
                                    : DS.Colors.borderSubtle),
                            lineWidth: contrast == .increased ? 2 : 1
                        )
                )
        )
        .environment(\.colorScheme, .dark)
    }

    private var telemetryStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            if hasTelemetryRow {
                HStack(spacing: 5) {
                    if let modeBadge = model.executionModeBadge {
                        telemetryChip(
                            modeBadge,
                            color: executionModeChipColor(for: modeBadge),
                            monospaced: false
                        )
                    }
                    if let stepLabel = model.stepCountLabel {
                        telemetryChip(
                            stepLabel,
                            color: DS.Colors.textSecondary,
                            monospaced: true
                        )
                    }
                    if let batchLabel = model.batchProgressLabel {
                        telemetryChip(
                            batchLabel,
                            color: DS.Colors.info,
                            monospaced: true
                        )
                    }
                    if let skillName = model.activeSkillName {
                        telemetryChip(
                            skillName,
                            color: DS.Colors.blue300,
                            monospaced: false
                        )
                    }
                }
            }

            if let phase = model.phaseStatus, !phase.isEmpty {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                        .frame(width: 11, height: 11)
                    Text(phase)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(DS.Colors.info)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(DS.Colors.blue500.opacity(0.14))
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(DS.Colors.blue400.opacity(0.30), lineWidth: 0.6)
                        )
                )
            }
        }
    }

    private func executionModeChipColor(for badge: String) -> Color {
        switch badge {
        case "Dry-Run":
            return DS.Colors.warning
        case "Background AX":
            return DS.Colors.success
        case "Foreground":
            return DS.Colors.blue300
        default:
            return DS.Colors.textSecondary
        }
    }

    private func telemetryChip(_ text: String, color: Color, monospaced: Bool) -> some View {
        Text(text)
            .font(
                monospaced
                    ? .system(size: 9.5, weight: .semibold, design: .monospaced)
                    : .system(size: 9.5, weight: .semibold)
            )
            .foregroundColor(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(0.13))
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(color.opacity(0.28), lineWidth: 0.6)
                    )
            )
    }

    /// Rows are appended and never rewritten; the list scrolls to keep the newest in view. Nothing here
    /// moves VoiceOver focus.
    private var stepList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    ForEach(model.steps.rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.sm) {
                            Text(row.state.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(row.state == .doing ? DS.Colors.accentText : DS.Colors.textSecondary)
                                .frame(width: 84, alignment: .leading)
                            Text(row.text)
                                .font(.system(size: 13))
                                .foregroundColor(DS.Colors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .id(row.id)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(model.steps.label(row))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
            .onChange(of: model.steps.rows.count) { _, _ in
                if let last = model.steps.rows.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Steps")
    }

    private func question(_ card: AgentCard) -> some View {
        let isRiskPrompt = card.kind == .risk
        let accentColor = isRiskPrompt ? DS.Colors.warning : DS.Colors.blue400

        return VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                HStack(spacing: 6) {
                    Image(systemName: isRiskPrompt ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(accentColor)
                    Text(DriveNarration.title(card))
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundColor(DS.Colors.textPrimary)
                }

                Text(DriveNarration.detail(card))
                    .font(.system(size: 13))
                    .foregroundColor(DS.Colors.textPrimary)

                if !card.timeoutSeconds.isFinite {
                    Text(DriveNarration.timeoutLine(seconds: card.timeoutSeconds))
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // One element: action, target, reason and timeout, said once.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(DriveNarration.voiceOverLabel(card))
            .accessibilityFocused($questionFocused)

            if card.timeoutSeconds.isFinite, card.timeoutSeconds > 0 {
                consentCountdownBar(
                    totalSeconds: card.timeoutSeconds,
                    startedAt: model.consentAskedAt ?? Date(),
                    accentColor: accentColor
                )
            }

            HStack(spacing: DS.Spacing.sm) {
                CardButton(
                    title: model.showsKeyHints ? "Yes (Return)" : "Yes",
                    label: DriveNarration.yesLabel(card),
                    primary: true,
                    action: onYes
                )
                CardButton(
                    title: model.showsKeyHints ? "No (Esc)" : "No",
                    label: DriveNarration.noLabel(card),
                    primary: false,
                    action: onNo
                )
            }
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .fill(accentColor.opacity(0.11))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                        .stroke(
                            accentColor.opacity(contrast == .increased ? 0.85 : 0.45),
                            lineWidth: contrast == .increased ? 1.5 : 1
                        )
                )
        )
        .onAppear { questionFocused = true }
    }

    private func consentCountdownBar(
        totalSeconds: Double,
        startedAt: Date,
        accentColor: Color
    ) -> some View {
        TimelineView(.periodic(from: startedAt, by: 0.25)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            let remaining = max(0, totalSeconds - elapsed)
            let fraction = max(0, min(1, remaining / totalSeconds))
            let remainingSeconds = Int(ceil(remaining))
            let barColor = remaining <= 5 ? DS.Colors.warning : accentColor

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("No answer in \(remainingSeconds)s counts as no")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(remaining <= 5 ? DS.Colors.warning : DS.Colors.textSecondary)
                    Spacer(minLength: 4)
                    Text("\(remainingSeconds)s")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(barColor)
                }

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.10))
                        Capsule(style: .continuous)
                            .fill(barColor)
                            .frame(width: max(0, geometry.size.width * fraction))
                    }
                }
                .frame(height: 4)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A button with a 2 pt blue ring while it has keyboard focus (Full Keyboard Access). Its accessible
/// name starts with the visible word.
private struct CardButton: View {
    let title: String
    let label: String
    let primary: Bool
    let action: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        styled
            .pointerCursor()
            .focused($focused)
            .overlay(Capsule().stroke(DS.Colors.blue400, lineWidth: 2).padding(-4).opacity(focused ? 1 : 0))
            .accessibilityLabel(label)
    }

    @ViewBuilder private var styled: some View {
        if primary {
            Button(action: action) { Text(title) }.buttonStyle(DSPrimaryButtonStyle(isFullWidth: false))
        } else {
            Button(action: action) { Text(title) }.buttonStyle(DSOutlinedButtonStyle(isFullWidth: false))
        }
    }
}
