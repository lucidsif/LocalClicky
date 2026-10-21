//
//  DraftRunPanel.swift
//  LocalClicky
//
//  The step card for an email draft run: a heading naming the draft, one line per step with a word
//  for its state (state never rests on colour alone), a Stop button while it works, and the closing
//  line. Like the media card it never activates LocalClicky and never takes the keyboard, and screen
//  captures skip it. It holds no message text and no page text, only the heading and the fixed lines.
//

import AppKit
import LocalBrainKit
import SwiftUI

@MainActor
final class DraftRunPanelModel: ObservableObject {
    struct Row: Identifiable {
        let id: Int
        let word: String
        let title: String
    }

    let request: EmailDraftRequest
    @Published fileprivate(set) var reachedStep = 0
    @Published fileprivate(set) var finalState: DraftRunState?
    @Published fileprivate(set) var finalLine: String?

    private static let plan: [DraftRunState] = [.understanding, .finding, .writing, .opening]

    init(request: EmailDraftRequest) { self.request = request }

    var heading: String { DraftNarration.cardTitle(for: request) }

    var rows: [Row] {
        Self.plan.enumerated().map { index, state in
            let word: String
            switch finalState {
            case .none: word = index < reachedStep ? "Done" : index == reachedStep ? "Doing" : "Next"
            case .some(.ready): word = "Done"
            case .some: word = index < reachedStep ? "Done" : index == reachedStep ? "Stopped" : "Skipped"
            }
            return Row(id: index, word: word,
                       title: DraftNarration.stepTitle(for: state, request: request, done: word == "Done"))
        }
    }

    fileprivate func update(_ state: DraftRunState, line: String) {
        switch state {
        case .understanding: reachedStep = 0
        case .finding: reachedStep = 1
        case .writing: reachedStep = 2
        case .opening: reachedStep = 3
        case .ready, .handoff, .stopped:
            finalState = state
            finalLine = line
        }
    }
}

@MainActor
final class DraftRunPanel {
    private static let width: CGFloat = 340
    private static let screenMargin: CGFloat = 16

    private let model: DraftRunPanelModel
    private let onStop: () -> Void
    private var cardPanel: AgentCardPanel?
    private var hostingView: NSHostingView<DraftRunPanelView>?

    init(request: EmailDraftRequest, onStop: @escaping () -> Void) {
        model = DraftRunPanelModel(request: request)
        self.onStop = onStop
    }

    func show(_ state: DraftRunState, line: String) {
        model.update(state, line: line)
        ensurePanel().orderFrontRegardless()
        fitToContent()
    }

    func hide() { cardPanel?.orderOut(nil) }

    private func ensurePanel() -> AgentCardPanel {
        if let cardPanel { return cardPanel }
        let view = DraftRunPanelView(model: model, onStop: { [weak self] in self?.onStop() })
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: Self.width, height: 200)
        let panel = AgentCardPanel(contentRect: hosting.frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = .none
        panel.contentView = hosting
        cardPanel = panel
        hostingView = hosting
        return panel
    }

    private func fitToContent() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.cardPanel, let hosting = self.hostingView else { return }
            let height = hosting.fittingSize.height
            let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
            panel.setFrame(NSRect(x: visible.maxX - Self.width - Self.screenMargin,
                                  y: visible.maxY - height - Self.screenMargin,
                                  width: Self.width, height: height), display: true)
        }
    }
}

private struct DraftRunPanelView: View {
    @ObservedObject var model: DraftRunPanelModel
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("Clicky")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Text(model.heading)
                    .font(.system(size: 13))
                    .foregroundColor(DS.Colors.textSecondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                ForEach(model.rows) { row in
                    HStack(spacing: DS.Spacing.sm) {
                        Text(row.word)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(row.word == "Doing" ? DS.Colors.accentText : DS.Colors.textSecondary)
                            .frame(width: 60, alignment: .leading)
                        Text(row.title)
                            .font(.system(size: 13))
                            .foregroundColor(DS.Colors.textPrimary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if let line = model.finalLine {
                Text(line)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.finalState == nil {
                Button("Stop", action: onStop)
                    .buttonStyle(DSTertiaryButtonStyle())
                    .accessibilityLabel("Stop")
            }
        }
        .padding(DS.Spacing.lg)
        .frame(width: 340, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge)
                .fill(DS.Colors.surface1)
                .overlay(RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 1))
        )
        .environment(\.colorScheme, .dark)
    }
}
