//
//  ChatHistoryNotchWindow.swift
//  LocalClicky
//
//  Hey Clicky-style slim top-center Chat History notch HUD.
//  Rests dead-flush against the top-center display edge (`screen.frame.maxY`),
//  expands smoothly on hover or click into a scrollable dual text + voice conversation
//  drawer with 1-click copy, Copy All, Pin, Clear, and inline composer controls, stays
//  non-activating (`becomesKeyOnlyIfNeeded = true` so hover/scroll/buttons never steal
//  focus while clicking the text field focuses cleanly), and stays invisible to screen
//  shares (`sharingType = .none`).
//

import AppKit
import Combine
import LocalBrainKit
import SwiftUI

// MARK: - Observable State Model

@MainActor
public final class ChatHistoryNotchModel: ObservableObject {
    public enum StatusTone: Equatable {
        case idle
        case listening
        case thinking
        case speaking
        case live
    }

    @Published public var entries: [ChatHistoryEntry] = []
    @Published public var isExpanded: Bool = false
    @Published public var isPinned: Bool = false
    @Published public var isHovering: Bool = false
    @Published public var activeStatusText: String? = nil
    @Published public var statusTone: StatusTone = .idle
    @Published public var activeBackendLabel: String = ""
    @Published public var copiedEntryID: UUID? = nil
    @Published public var copiedUserEntryID: UUID? = nil
    @Published public var copiedAllRecently: Bool = false
    @Published public var composerText: String = ""
    @Published public var isComposerFocused: Bool = false
    @Published public var focusRequestToken: Int = 0
    @Published public var speakTypedReplies: Bool = false
    @Published public var isResponding: Bool = false
    @Published public var isListeningVoice: Bool = false

    public var onCopyEntry: (@MainActor (ChatHistoryEntry) -> Void)?
    public var onCopyUserText: (@MainActor (ChatHistoryEntry) -> Void)?
    public var onCopyAll: (@MainActor () -> Void)?
    public var onClearHistory: (@MainActor () -> Void)?
    public var onHoverChanged: (@MainActor (Bool) -> Void)?
    public var onTogglePin: (@MainActor () -> Void)?
    public var onSubmitText: (@MainActor (String) -> Void)?
    public var onStopResponding: (@MainActor () -> Void)?
    public var onToggleSpeakTypedReplies: (@MainActor () -> Void)?
    public var onToggleVoiceFromNotch: (@MainActor () -> Void)?
    public var onComposerFocusChanged: (@MainActor (Bool) -> Void)?
    public var onExplicitBlurComposer: (@MainActor () -> Void)?
    public var onClickCollapsedPill: (@MainActor () -> Void)?

    public init(
        entries: [ChatHistoryEntry] = [],
        isExpanded: Bool = false,
        isPinned: Bool = false,
        activeStatusText: String? = nil,
        statusTone: StatusTone = .idle,
        activeBackendLabel: String = ""
    ) {
        self.entries = entries
        self.isExpanded = isExpanded
        self.isPinned = isPinned
        self.activeStatusText = activeStatusText
        self.statusTone = statusTone
        self.activeBackendLabel = activeBackendLabel
    }
}

// MARK: - Palette & Formatting

private enum ChatHistoryNotchPalette {
    static let emerald = Color(hex: "#34D399")
    static let coral = Color(hex: "#F87171")
    static let violet = Color(hex: "#A78BFA")
    static let sky = Color(hex: "#38BDF8")
    static let idleSlateBlue = Color(hex: "#7DA6D8")
    static let glassFill = Color(red: 13.0 / 255.0, green: 18.0 / 255.0, blue: 28.0 / 255.0)
    static let composerFieldFill = Color(red: 10.0 / 255.0, green: 14.0 / 255.0, blue: 22.0 / 255.0)
    static let assistantCardFill = Color(red: 22.0 / 255.0, green: 29.0 / 255.0, blue: 43.0 / 255.0)
    static let userCardFill = DS.Colors.blue700.opacity(0.30)

    static func dotColor(for tone: ChatHistoryNotchModel.StatusTone) -> Color {
        switch tone {
        case .idle:
            return idleSlateBlue
        case .listening:
            return emerald
        case .thinking:
            return violet
        case .speaking:
            return sky
        case .live:
            return DS.Colors.blue400
        }
    }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

// MARK: - SwiftUI Notch View

public struct ChatHistoryNotchView: View {
    @ObservedObject public var model: ChatHistoryNotchModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var composerFieldFocused: Bool
    @State private var handledFocusRequestToken: Int = 0
    @State private var isConfirmingClear: Bool = false
    @State private var clearConfirmTask: Task<Void, Never>?

    public static let collapsedWidth: CGFloat = 176
    public static let collapsedHeight: CGFloat = 24
    public static let expandedWidth: CGFloat = 468
    public static let minExpandedHeight: CGFloat = 216
    public static let maxExpandedHeight: CGFloat = 480

    private static let bottomAnchorID = "chat-history-notch-bottom-anchor"
    private static let zeroLLMRouteLabels: Set<String> = ["Desktop", "Browser", "App", "Clipboard"]

    private var toneColor: Color {
        ChatHistoryNotchPalette.dotColor(for: model.statusTone)
    }

    private var collapsedStatusLabel: String {
        if let active = model.activeStatusText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !active.isEmpty {
            return active
        }
        if model.isHovering && model.entries.isEmpty {
            return "Ask or type…"
        }
        return "Chat"
    }

    private var isActiveTone: Bool {
        model.statusTone != .idle
    }

    public var body: some View {
        ZStack(alignment: .top) {
            if model.isExpanded {
                expandedDrawer
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            } else {
                collapsedPill
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.all)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.isExpanded)
        .onHover { hovering in
            model.onHoverChanged?(hovering)
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Collapsed Top-Center Pill

    private var collapsedPill: some View {
        let fillOpacity: Double = (model.isHovering || isActiveTone) ? 0.95 : 0.86
        let pillShape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 11,
            bottomTrailingRadius: 11,
            topTrailingRadius: 0,
            style: .continuous
        )

        return HStack(spacing: 6) {
            Circle()
                .fill(toneColor)
                .frame(width: 6.5, height: 6.5)
                .shadow(
                    color: isActiveTone ? toneColor.opacity(0.75) : .clear,
                    radius: isActiveTone ? 3.5 : 0
                )

            Text(collapsedStatusLabel)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(
                    isActiveTone ? DS.Colors.textPrimary : DS.Colors.textSecondary
                )
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 2)

            if !model.entries.isEmpty {
                Text("\(model.entries.count)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(DS.Colors.blue300)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(DS.Colors.blue500.opacity(0.20))
                    )
            }

            Image(systemName: model.isPinned ? "pin.fill" : "chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundColor(model.isPinned ? DS.Colors.blue400 : DS.Colors.textTertiary)
        }
        .padding(.horizontal, 11)
        .frame(width: Self.collapsedWidth, height: Self.collapsedHeight)
        .background(
            notchBackground(
                bottomRadius: 11,
                fillOpacity: fillOpacity,
                strokeColor: contrast == .increased
                    ? DS.Colors.borderStrong
                    : (isActiveTone ? toneColor.opacity(0.36) : Color.white.opacity(0.12)),
                strokeWidth: contrast == .increased ? 1.4 : 0.85
            )
        )
        .contentShape(pillShape)
        .onTapGesture {
            model.onClickCollapsedPill?()
        }
        .pointerCursor()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Chat history notch, \(collapsedStatusLabel)")
        .accessibilityValue(
            model.entries.isEmpty
                ? "No messages"
                : "\(model.entries.count) \(model.entries.count == 1 ? "message" : "messages")"
        )
    }

    // MARK: - Expanded Dropdown Drawer

    private var expandedDrawer: some View {
        let drawerShape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 14,
            bottomTrailingRadius: 14,
            topTrailingRadius: 0,
            style: .continuous
        )

        return VStack(alignment: .leading, spacing: 0) {
            drawerHeader

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.75)

            if model.entries.isEmpty {
                emptyStateView
            } else {
                messagesScrollView
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.75)

            composerBar
        }
        .frame(width: Self.expandedWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            notchBackground(
                bottomRadius: 14,
                fillOpacity: 0.95,
                strokeColor: contrast == .increased
                    ? DS.Colors.borderStrong
                    : Color.white.opacity(0.13),
                strokeWidth: contrast == .increased ? 1.5 : 0.9
            )
        )
        .clipShape(drawerShape)
        .contentShape(drawerShape)
        .onChange(of: model.isExpanded) { _, expanded in
            if !expanded {
                if composerFieldFocused {
                    composerFieldFocused = false
                }
                resetClearConfirmation()
            }
        }
        .onChange(of: model.entries.isEmpty) { _, isEmpty in
            if isEmpty {
                resetClearConfirmation()
            }
        }
        .onDisappear {
            resetClearConfirmation()
        }
    }

    private func notchBackground(
        bottomRadius: CGFloat,
        fillOpacity: Double,
        strokeColor: Color,
        strokeWidth: CGFloat
    ) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: 0,
            style: .continuous
        )
        // Extend the stroked border above y = 0 and clip to `shape` so no horizontal seam appears along the top bezel.
        return shape
            .fill(ChatHistoryNotchPalette.glassFill.opacity(fillOpacity))
            .overlay(
                shape
                    .strokeBorder(strokeColor, lineWidth: strokeWidth)
                    .padding(.top, -(strokeWidth + 2))
            )
            .clipShape(shape)
    }

    private func resetClearConfirmation() {
        clearConfirmTask?.cancel()
        clearConfirmTask = nil
        if isConfirmingClear {
            isConfirmingClear = false
        }
    }

    private func handleClearButtonTap() {
        guard !model.entries.isEmpty else { return }
        if isConfirmingClear {
            resetClearConfirmation()
            model.onClearHistory?()
            return
        }
        isConfirmingClear = true
        clearConfirmTask?.cancel()
        clearConfirmTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            clearConfirmTask = nil
            isConfirmingClear = false
        }
    }

    private var drawerHeader: some View {
        let backendLabel = model.activeBackendLabel.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(spacing: 7) {
            Circle()
                .fill(toneColor)
                .frame(width: 7, height: 7)
                .shadow(
                    color: isActiveTone ? toneColor.opacity(0.75) : .clear,
                    radius: isActiveTone ? 3.5 : 0
                )

            Text("Chat History")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)

            if !backendLabel.isEmpty {
                Text(backendLabel)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(DS.Colors.blue300)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(DS.Colors.blue500.opacity(0.18))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(DS.Colors.blue400.opacity(0.32), lineWidth: 0.6)
                            )
                    )
            }

            if let active = model.activeStatusText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !active.isEmpty {
                Text(active)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(toneColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            // Pin toggle button
            Button {
                model.onTogglePin?()
            } label: {
                Image(systemName: model.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(model.isPinned ? DS.Colors.blue400 : DS.Colors.textSecondary)
                    .frame(width: 24, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                model.isPinned
                                    ? DS.Colors.blue500.opacity(0.22)
                                    : Color.white.opacity(0.06)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(
                                        model.isPinned
                                            ? DS.Colors.blue400.opacity(0.42)
                                            : Color.white.opacity(0.08),
                                        lineWidth: 0.6
                                    )
                            )
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help(model.isPinned ? "Unpin drawer (collapse on mouse exit)" : "Pin drawer open")
            .accessibilityLabel(model.isPinned ? "Unpin chat history" : "Pin chat history")

            // Copy All button
            Button {
                model.onCopyAll?()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.copiedAllRecently ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(model.copiedAllRecently ? "Copied" : "Copy All")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundColor(
                    model.copiedAllRecently
                        ? ChatHistoryNotchPalette.emerald
                        : (model.entries.isEmpty ? DS.Colors.textTertiary : DS.Colors.textSecondary)
                )
                .padding(.horizontal, 7.5)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            model.copiedAllRecently
                                ? ChatHistoryNotchPalette.emerald.opacity(0.16)
                                : Color.white.opacity(0.06)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    model.copiedAllRecently
                                        ? ChatHistoryNotchPalette.emerald.opacity(0.40)
                                        : Color.white.opacity(0.08),
                                    lineWidth: 0.6
                                )
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(model.entries.isEmpty)
            .pointerCursor(isEnabled: !model.entries.isEmpty)
            .help("Copy entire chat history to clipboard")
            .accessibilityLabel("Copy all chat history")

            // 2-tap safe Clear button
            Button {
                handleClearButtonTap()
            } label: {
                Group {
                    if isConfirmingClear {
                        HStack(spacing: 3.5) {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Clear?")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundColor(ChatHistoryNotchPalette.coral)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(ChatHistoryNotchPalette.coral.opacity(0.18))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(ChatHistoryNotchPalette.coral.opacity(0.55), lineWidth: 0.75)
                                )
                        )
                    } else {
                        Image(systemName: "trash")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(
                                model.entries.isEmpty ? DS.Colors.textTertiary : DS.Colors.textSecondary
                            )
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.white.opacity(0.06))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(Color.white.opacity(0.08), lineWidth: 0.6)
                                    )
                            )
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isConfirmingClear)
            }
            .buttonStyle(.plain)
            .disabled(model.entries.isEmpty)
            .pointerCursor(isEnabled: !model.entries.isEmpty)
            .help(
                isConfirmingClear
                    ? "Click again to confirm clearing session chat history"
                    : "Clear session chat history"
            )
            .accessibilityLabel(isConfirmingClear ? "Confirm clear chat history" : "Clear chat history")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)

            Text("Ask by voice (Ctrl+Option) or type below — answers stream here.")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 20)
    }

    // MARK: - Bottom Dual Text + Voice Composer Bar

    private var canSubmitComposer: Bool {
        ChatHistoryStore.normalizeTypedInput(model.composerText) != nil
    }

    private func submitComposer() {
        guard let normalized = ChatHistoryStore.normalizeTypedInput(model.composerText) else {
            return
        }
        model.composerText = ""
        model.onSubmitText?(normalized)
    }

    private func blurComposer() {
        composerFieldFocused = false
        if model.isComposerFocused {
            model.isComposerFocused = false
        }
        if let onExplicitBlur = model.onExplicitBlurComposer {
            onExplicitBlur()
        } else {
            model.onComposerFocusChanged?(false)
        }
    }

    private var composerBar: some View {
        let fieldShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return HStack(alignment: .bottom, spacing: 7) {
            // 1. Voice mic trigger (left)
            Button {
                model.onToggleVoiceFromNotch?()
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(
                        model.isListeningVoice
                            ? ChatHistoryNotchPalette.emerald
                            : DS.Colors.textSecondary
                    )
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(
                                model.isListeningVoice
                                    ? ChatHistoryNotchPalette.emerald.opacity(0.20)
                                    : Color.white.opacity(0.06)
                            )
                            .overlay(
                                Circle()
                                    .stroke(
                                        model.isListeningVoice
                                            ? ChatHistoryNotchPalette.emerald.opacity(0.55)
                                            : Color.white.opacity(0.09),
                                        lineWidth: 0.75
                                    )
                            )
                    )
                    .shadow(
                        color: model.isListeningVoice
                            ? ChatHistoryNotchPalette.emerald.opacity(0.45)
                            : .clear,
                        radius: model.isListeningVoice ? 5 : 0
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help("Start or stop voice input (Ctrl+Option)")
            .accessibilityLabel(model.isListeningVoice ? "Stop voice input" : "Start voice input")

            // 2. Multiline text input field (center)
            TextField("Message LocalClicky…", text: $model.composerText, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textPrimary)
                .focused($composerFieldFocused)
                .onSubmit {
                    submitComposer()
                }
                .onExitCommand {
                    blurComposer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    fieldShape
                        .fill(ChatHistoryNotchPalette.composerFieldFill)
                        .overlay(
                            fieldShape
                                .stroke(
                                    composerFieldFocused
                                        ? DS.Colors.blue400.opacity(contrast == .increased ? 0.95 : 0.70)
                                        : (contrast == .increased
                                            ? DS.Colors.borderStrong
                                            : Color.white.opacity(0.11)),
                                    lineWidth: composerFieldFocused ? 1.1 : 0.75
                                )
                        )
                )
                .shadow(
                    color: composerFieldFocused ? DS.Colors.blue500.opacity(0.22) : .clear,
                    radius: composerFieldFocused ? 4 : 0
                )

            // 3. Speak-aloud toggle (right, next to Send)
            Button {
                model.onToggleSpeakTypedReplies?()
            } label: {
                Image(systemName: model.speakTypedReplies ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(
                        model.speakTypedReplies
                            ? ChatHistoryNotchPalette.sky
                            : DS.Colors.textTertiary
                    )
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                model.speakTypedReplies
                                    ? ChatHistoryNotchPalette.sky.opacity(0.16)
                                    : Color.white.opacity(0.05)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(
                                        model.speakTypedReplies
                                            ? ChatHistoryNotchPalette.sky.opacity(0.38)
                                            : Color.white.opacity(0.08),
                                        lineWidth: 0.65
                                    )
                            )
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help(
                model.speakTypedReplies
                    ? "Typed replies speak aloud (click for silent)"
                    : "Typed replies silent (click to speak aloud)"
            )
            .accessibilityLabel(
                model.speakTypedReplies ? "Mute typed replies" : "Speak typed replies aloud"
            )

            // 4. Send / Stop button (far right)
            if model.isResponding {
                Button {
                    model.onStopResponding?()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(ChatHistoryNotchPalette.coral)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Stop generating")
                .accessibilityLabel("Stop generating")
            } else {
                Button {
                    submitComposer()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(
                            canSubmitComposer
                                ? DS.Colors.blue400
                                : DS.Colors.textTertiary.opacity(0.45)
                        )
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .disabled(!canSubmitComposer)
                .pointerCursor(isEnabled: canSubmitComposer)
                .help("Send message (Return)")
                .accessibilityLabel("Send message")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .onAppear {
            if model.focusRequestToken != handledFocusRequestToken {
                handledFocusRequestToken = model.focusRequestToken
                DispatchQueue.main.async {
                    composerFieldFocused = true
                }
            }
        }
        .onChange(of: composerFieldFocused) { _, focused in
            if model.isComposerFocused != focused {
                model.isComposerFocused = focused
            }
            model.onComposerFocusChanged?(focused)
        }
        .onChange(of: model.isComposerFocused) { _, focused in
            if composerFieldFocused != focused {
                composerFieldFocused = focused
            }
        }
        .onChange(of: model.focusRequestToken) { _, newValue in
            handledFocusRequestToken = newValue
            DispatchQueue.main.async {
                composerFieldFocused = true
            }
        }
    }

    private var messagesScrollView: some View {
        let lastEntryTextCount = model.entries.last?.assistantText.count ?? 0
        let lastEntryID = model.entries.last?.id

        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(model.entries) { entry in
                        turnView(for: entry)
                            .id(entry.id)
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorID)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .onAppear {
                scrollToBottom(proxy: proxy, animated: false)
            }
            .onChange(of: model.isExpanded) { _, expanded in
                if expanded {
                    scrollToBottom(proxy: proxy, animated: false)
                }
            }
            .onChange(of: model.entries.count) { _, _ in
                scrollToBottom(proxy: proxy, animated: !reduceMotion)
            }
            .onChange(of: lastEntryID) { _, _ in
                scrollToBottom(proxy: proxy, animated: !reduceMotion)
            }
            .onChange(of: lastEntryTextCount) { _, _ in
                scrollToBottom(proxy: proxy, animated: false)
            }
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        }
    }

    // MARK: - Turn Row (User + Assistant Bubbles)

    private func turnView(for entry: ChatHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            userBubble(for: entry)
            assistantBubble(for: entry)
        }
    }

    private func userSourceLabel(for entry: ChatHistoryEntry) -> String {
        switch entry.inputSource {
        case .liveCompanion:
            return "You · Live"
        case .text:
            return "You · Typed"
        case .voice:
            return "You"
        }
    }

    private func userBubble(for entry: ChatHistoryEntry) -> some View {
        let isCopied = model.copiedUserEntryID == entry.id

        return HStack(spacing: 0) {
            Spacer(minLength: 48)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(userSourceLabel(for: entry))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(DS.Colors.blue300)

                    Spacer(minLength: 6)

                    Button {
                        if let onCopyUserText = model.onCopyUserText {
                            onCopyUserText(entry)
                        } else {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(entry.userText, forType: .string)
                        }
                    } label: {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(
                                isCopied ? ChatHistoryNotchPalette.emerald : DS.Colors.blue300.opacity(0.75)
                            )
                            .frame(width: 18, height: 16)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help("Copy your message")
                    .accessibilityLabel("Copy your message")
                }

                Text(entry.userText)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ChatHistoryNotchPalette.userCardFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(DS.Colors.blue400.opacity(0.28), lineWidth: 0.7)
                    )
            )
        }
    }

    private func isZeroLLMFastPath(for entry: ChatHistoryEntry) -> Bool {
        let route = entry.routeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.zeroLLMRouteLabels.contains(route)
    }

    private func assistantBubble(for entry: ChatHistoryEntry) -> some View {
        let isCopied = model.copiedEntryID == entry.id
        let isZeroLLM = isZeroLLMFastPath(for: entry)
        let badgeText = routeAndBackendBadge(for: entry)
        let formattedTime = ChatHistoryNotchPalette.timeFormatter.string(from: entry.timestamp)
        let hasReplyText = !entry.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text("LocalClicky")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(DS.Colors.textSecondary)

                    if isZeroLLM {
                        Text("⚡ Local · 0 LLM")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(ChatHistoryNotchPalette.emerald)
                            .lineLimit(1)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(ChatHistoryNotchPalette.emerald.opacity(0.15))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .stroke(ChatHistoryNotchPalette.emerald.opacity(0.32), lineWidth: 0.6)
                                    )
                            )
                    } else if !badgeText.isEmpty {
                        Text(badgeText)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(DS.Colors.blue300)
                            .lineLimit(1)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(DS.Colors.blue500.opacity(0.15))
                            )
                    }

                    if let latencyMs = entry.latencyMs, latencyMs > 0 {
                        Text("\(latencyMs) ms")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(DS.Colors.textTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.white.opacity(0.06))
                            )
                    }

                    Text(formattedTime)
                        .font(.system(size: 9, weight: .regular, design: .monospaced))
                        .foregroundColor(DS.Colors.textTertiary)

                    Spacer(minLength: 4)

                    if hasReplyText {
                        Button {
                            model.onCopyEntry?(entry)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 9, weight: .semibold))
                                if isCopied {
                                    Text("Copied")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                            }
                            .foregroundColor(
                                isCopied
                                    ? ChatHistoryNotchPalette.emerald
                                    : DS.Colors.textTertiary
                            )
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(
                                        isCopied
                                            ? ChatHistoryNotchPalette.emerald.opacity(0.14)
                                            : Color.white.opacity(0.05)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .help("Copy reply")
                        .accessibilityLabel("Copy reply")
                    }
                }

                if hasReplyText {
                    Text(entry.assistantText)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if entry.isStreaming {
                    HStack(spacing: 6) {
                        if !hasReplyText {
                            Text("Thinking")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(ChatHistoryNotchPalette.violet)
                        }
                        StreamingPulseDots(color: ChatHistoryNotchPalette.violet, reduceMotion: reduceMotion)
                    }
                    .padding(.top, hasReplyText ? 2 : 0)
                }
            }
            .padding(.horizontal, 10.5)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ChatHistoryNotchPalette.assistantCardFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(
                                entry.isStreaming
                                    ? ChatHistoryNotchPalette.violet.opacity(0.36)
                                    : Color.white.opacity(0.09),
                                lineWidth: 0.75
                            )
                    )
            )

            Spacer(minLength: 20)
        }
    }

    private func routeAndBackendBadge(for entry: ChatHistoryEntry) -> String {
        let backend = entry.backendShortName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let route = entry.routeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (backend.isEmpty, route.isEmpty) {
        case (false, false):
            return "\(backend) · \(route)"
        case (false, true):
            return backend
        case (true, false):
            return route
        case (true, true):
            return ""
        }
    }
}

// MARK: - Streaming Pulse Dots

private struct StreamingPulseDots: View {
    let color: Color
    let reduceMotion: Bool

    @State private var phase: Int = 0
    private let timer = Timer.publish(every: 0.32, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 3.5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(color)
                    .frame(width: 4.5, height: 4.5)
                    .opacity(reduceMotion ? 0.8 : (phase == index ? 1.0 : 0.30))
                    .scaleEffect(reduceMotion ? 1.0 : (phase == index ? 1.18 : 0.88))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: phase)
            }
        }
        .onReceive(timer) { _ in
            guard !reduceMotion else { return }
            phase = (phase + 1) % 3
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Non-Activating Borderless NSPanel + ActiveAlways Hover Container

public final class ChatHistoryNotchPanel: NSPanel {
    public var onEscape: (() -> Void)?

    public init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        sharingType = .none
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        ignoresMouseEvents = false
        isMovableByWindowBackground = false
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    public override func cancelOperation(_ sender: Any?) {
        if let onEscape {
            onEscape()
        } else {
            super.cancelOperation(sender)
        }
    }
}

private final class NotchHoverContainerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }
}

// MARK: - Window Controller

@MainActor
public final class ChatHistoryNotchWindowController {
    public init() {}
    private static let collapsedWindowHeight: CGFloat = ChatHistoryNotchView.collapsedHeight
    private static let hoverOpenDelayNanoseconds: UInt64 = 70_000_000
    private static let hoverCloseGraceNanoseconds: UInt64 = 340_000_000

    private var panel: ChatHistoryNotchPanel?
    private var containerView: NotchHoverContainerView?
    private var hostingView: NSHostingView<ChatHistoryNotchView>?
    private weak var observedModel: ChatHistoryNotchModel?
    private weak var anchoredScreen: NSScreen?

    private var entriesCountCancellable: AnyCancellable?
    private var expandedCancellable: AnyCancellable?
    private var composerFocusedCancellable: AnyCancellable?
    private var respondingCancellable: AnyCancellable?
    private var screenObserver: NSObjectProtocol?
    private var resignKeyObserver: NSObjectProtocol?

    private var hoverOpenTask: Task<Void, Never>?
    private var hoverCloseTask: Task<Void, Never>?
    private var isPointerHovering: Bool = false
    private var previousFrontmostApp: NSRunningApplication?

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    deinit {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = resignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func show(model: ChatHistoryNotchModel) {
        bindCallbacks(on: model)
        let rootView = ChatHistoryNotchView(model: model)

        if let panel, let hostingView {
            hostingView.rootView = rootView
            observeModelIfNeeded(model)
            positionPanel()
            panel.orderFrontRegardless()
            return
        }

        let initialScreen = resolveTargetScreen(for: model)
        anchoredScreen = initialScreen
        let initialFrame = computedPanelFrame(for: model, on: initialScreen)

        let newPanel = ChatHistoryNotchPanel(contentRect: initialFrame)
        newPanel.onEscape = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleExplicitBlurComposer()
            }
        }
        let container = NotchHoverContainerView(frame: CGRect(origin: .zero, size: initialFrame.size))
        container.autoresizingMask = [.width, .height]
        container.onHoverChanged = { [weak self] hovering in
            Task { @MainActor [weak self] in
                self?.handleHoverChanged(hovering)
            }
        }

        let hosting = NSHostingView(rootView: rootView)
        hosting.safeAreaRegions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)

        newPanel.contentView = container
        newPanel.setFrame(initialFrame, display: true)

        self.panel = newPanel
        self.containerView = container
        self.hostingView = hosting
        observeModelIfNeeded(model)
        installScreenChangeObserverIfNeeded()
        installResignKeyObserver(for: newPanel)
        newPanel.orderFrontRegardless()
    }

    public func hide() {
        hoverOpenTask?.cancel()
        hoverOpenTask = nil
        hoverCloseTask?.cancel()
        hoverCloseTask = nil
        isPointerHovering = false

        entriesCountCancellable?.cancel()
        entriesCountCancellable = nil
        expandedCancellable?.cancel()
        expandedCancellable = nil
        composerFocusedCancellable?.cancel()
        composerFocusedCancellable = nil
        respondingCancellable?.cancel()
        respondingCancellable = nil

        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        if let observer = resignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
            resignKeyObserver = nil
        }

        observedModel?.isHovering = false
        observedModel?.isComposerFocused = false
        observedModel?.isExpanded = false
        observedModel = nil
        anchoredScreen = nil
        previousFrontmostApp = nil

        if panel?.isKeyWindow == true {
            panel?.resignKey()
        }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        containerView = nil
        hostingView = nil
    }

    public func refreshLayout() {
        positionPanel()
    }

    /// Expands the notch drawer (when visible) so a freshly submitted typed turn
    /// stays visible while its reply streams in.
    public func expandForActiveResponse() {
        guard let model = observedModel, isVisible else { return }
        hoverCloseTask?.cancel()
        hoverCloseTask = nil
        hoverOpenTask?.cancel()
        hoverOpenTask = nil
        if !model.isExpanded {
            anchoredScreen = resolveTargetScreen(for: model)
            model.isExpanded = true
            positionPanel()
        }
    }

    // MARK: - Hover, Focus & Pin State Machine

    private func shouldStayExpanded(for model: ChatHistoryNotchModel) -> Bool {
        model.isPinned
            || model.isComposerFocused
            || !model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || model.isResponding
    }

    private func bindCallbacks(on model: ChatHistoryNotchModel) {
        model.onHoverChanged = { [weak self] hovering in
            self?.handleHoverChanged(hovering)
        }
        model.onTogglePin = { [weak self] in
            self?.togglePin()
        }
        model.onComposerFocusChanged = { [weak self] focused in
            self?.handleComposerFocusChanged(focused)
        }
        model.onExplicitBlurComposer = { [weak self] in
            self?.handleExplicitBlurComposer()
        }
        model.onClickCollapsedPill = { [weak self] in
            self?.handleClickCollapsedPill()
        }
    }

    private func observeModelIfNeeded(_ model: ChatHistoryNotchModel) {
        guard observedModel !== model else { return }
        observedModel = model
        entriesCountCancellable?.cancel()
        expandedCancellable?.cancel()
        composerFocusedCancellable?.cancel()
        respondingCancellable?.cancel()

        entriesCountCancellable = model.$entries
            .map(\.count)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.positionPanel()
            }

        expandedCancellable = model.$isExpanded
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.positionPanel()
            }

        composerFocusedCancellable = model.$isComposerFocused
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] focused in
                self?.handleComposerFocusChanged(focused)
            }

        respondingCancellable = model.$isResponding
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] responding in
                guard let self, let model = self.observedModel else { return }
                if responding {
                    self.hoverCloseTask?.cancel()
                    self.hoverCloseTask = nil
                } else if model.isExpanded, !self.shouldStayExpanded(for: model), !self.isMouseInsidePanel() {
                    self.scheduleGraceClose()
                }
            }
    }

    private func installScreenChangeObserverIfNeeded() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshLayout()
            }
        }
    }

    private func installResignKeyObserver(for targetPanel: ChatHistoryNotchPanel) {
        if let observer = resignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
            resignKeyObserver = nil
        }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: targetPanel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let model = self.observedModel else { return }
                self.previousFrontmostApp = nil
                if model.isComposerFocused {
                    model.isComposerFocused = false
                }
                if model.isExpanded, !self.shouldStayExpanded(for: model), !self.isMouseInsidePanel() {
                    self.scheduleGraceClose()
                }
            }
        }
    }

    private func captureFrontmostAppBeforeKey() {
        let ownPid = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPid,
           !front.isTerminated {
            previousFrontmostApp = front
        }
    }

    private func handleExplicitBlurComposer() {
        guard let model = observedModel else { return }
        if model.isComposerFocused {
            model.isComposerFocused = false
        }
        let appToRestore = previousFrontmostApp
        previousFrontmostApp = nil
        if panel?.isKeyWindow == true {
            panel?.resignKey()
        }
        if let appToRestore, !appToRestore.isTerminated {
            appToRestore.activate(options: [])
        }
        if model.isExpanded, !shouldStayExpanded(for: model), !isMouseInsidePanel() {
            scheduleGraceClose()
        }
    }

    private func handleComposerFocusChanged(_ focused: Bool) {
        guard let model = observedModel else { return }
        if focused {
            hoverCloseTask?.cancel()
            hoverCloseTask = nil
            hoverOpenTask?.cancel()
            hoverOpenTask = nil
            if !model.isExpanded {
                anchoredScreen = resolveTargetScreen(for: model)
                model.isExpanded = true
                positionPanel()
            }
            captureFrontmostAppBeforeKey()
            panel?.makeKey()
        } else {
            if panel?.isKeyWindow == true {
                panel?.resignKey()
            }
            if model.isExpanded, !shouldStayExpanded(for: model), !isMouseInsidePanel() {
                scheduleGraceClose()
            }
        }
    }

    private func handleClickCollapsedPill() {
        guard let model = observedModel else { return }
        hoverCloseTask?.cancel()
        hoverCloseTask = nil
        hoverOpenTask?.cancel()
        hoverOpenTask = nil
        if !model.isExpanded {
            anchoredScreen = resolveTargetScreen(for: model)
            model.isExpanded = true
            positionPanel()
        }
        panel?.orderFrontRegardless()
        captureFrontmostAppBeforeKey()
        panel?.makeKey()
        model.focusRequestToken &+= 1
    }

    private func handleHoverChanged(_ hovering: Bool) {
        guard let model = observedModel else { return }

        if hovering {
            isPointerHovering = true
            if !model.isHovering {
                model.isHovering = true
            }
            hoverCloseTask?.cancel()
            hoverCloseTask = nil

            guard !model.isExpanded, hoverOpenTask == nil else { return }
            hoverOpenTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: Self.hoverOpenDelayNanoseconds)
                guard let self, !Task.isCancelled else { return }
                self.hoverOpenTask = nil
                guard self.isPointerHovering, let model = self.observedModel else { return }
                if !model.isExpanded {
                    self.anchoredScreen = self.resolveTargetScreen(for: model)
                    model.isExpanded = true
                    self.positionPanel()
                }
            }
        } else {
            // During a top-center expand/collapse frame resize, AppKit can emit a transient
            // mouseExited even while the cursor remains inside the panel bounds.
            if isMouseInsidePanel() {
                return
            }
            isPointerHovering = false
            if model.isHovering {
                model.isHovering = false
            }
            hoverOpenTask?.cancel()
            hoverOpenTask = nil

            guard model.isExpanded, !shouldStayExpanded(for: model) else { return }
            scheduleGraceClose()
        }
    }

    private func togglePin() {
        guard let model = observedModel else { return }
        model.isPinned.toggle()
        if model.isPinned {
            hoverCloseTask?.cancel()
            hoverCloseTask = nil
            hoverOpenTask?.cancel()
            hoverOpenTask = nil
            if !model.isExpanded {
                anchoredScreen = resolveTargetScreen(for: model)
                model.isExpanded = true
            }
            positionPanel()
        } else if !shouldStayExpanded(for: model), !isMouseInsidePanel() {
            scheduleGraceClose()
        }
    }

    private func scheduleGraceClose() {
        guard let model = observedModel, !shouldStayExpanded(for: model) else { return }
        hoverCloseTask?.cancel()
        hoverCloseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.hoverCloseGraceNanoseconds)
            guard let self, !Task.isCancelled else { return }
            self.hoverCloseTask = nil
            guard let model = self.observedModel, !self.shouldStayExpanded(for: model) else { return }
            if self.isMouseInsidePanel() {
                self.isPointerHovering = true
                if !model.isHovering { model.isHovering = true }
                return
            }
            if model.isExpanded {
                if self.panel?.isKeyWindow == true {
                    self.panel?.resignKey()
                }
                model.isExpanded = false
                self.positionPanel()
            }
        }
    }

    private func isMouseInsidePanel() -> Bool {
        guard let panel, panel.isVisible else { return false }
        return NSMouseInRect(NSEvent.mouseLocation, panel.frame, false)
    }

    // MARK: - Flush Top-Center Positioning

    private func positionPanel() {
        guard let panel, let model = observedModel else { return }
        let screen = resolveTargetScreen(for: model)
        anchoredScreen = screen
        let targetFrame = computedPanelFrame(for: model, on: screen)

        let currentFrame = panel.frame
        let changed =
            abs(currentFrame.origin.x - targetFrame.origin.x) > 0.5
            || abs(currentFrame.origin.y - targetFrame.origin.y) > 0.5
            || abs(currentFrame.size.width - targetFrame.size.width) > 0.5
            || abs(currentFrame.size.height - targetFrame.size.height) > 0.5
        guard changed else { return }

        panel.setFrame(targetFrame, display: true)
        containerView?.frame = CGRect(origin: .zero, size: targetFrame.size)
        hostingView?.frame = CGRect(origin: .zero, size: targetFrame.size)
    }

    private func resolveTargetScreen(for model: ChatHistoryNotchModel) -> NSScreen? {
        // Keep the anchored monitor locked while expanded or actively held open so the drawer never jumps.
        if (model.isExpanded || shouldStayExpanded(for: model)),
           let anchored = anchoredScreen,
           NSScreen.screens.contains(where: { $0 == anchored }) {
            return anchored
        }
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func computedPanelFrame(for model: ChatHistoryNotchModel, on screen: NSScreen?) -> CGRect {
        guard let screen else {
            let width = model.isExpanded ? ChatHistoryNotchView.expandedWidth : ChatHistoryNotchView.collapsedWidth
            let height = model.isExpanded ? ChatHistoryNotchView.minExpandedHeight : Self.collapsedWindowHeight
            return CGRect(x: 0, y: 0, width: width, height: height)
        }
        let bounds = screen.frame
        let width = model.isExpanded ? ChatHistoryNotchView.expandedWidth : ChatHistoryNotchView.collapsedWidth
        let height = computedHeight(for: model, maxAvailableHeight: screen.visibleFrame.height)
        let x = round(bounds.midX - width / 2.0)
        let y = round(bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func computedHeight(for model: ChatHistoryNotchModel, maxAvailableHeight: CGFloat) -> CGFloat {
        guard model.isExpanded else {
            return Self.collapsedWindowHeight
        }
        let upperCap = max(
            ChatHistoryNotchView.minExpandedHeight,
            min(ChatHistoryNotchView.maxExpandedHeight, floor(maxAvailableHeight - 24))
        )
        let desired: CGFloat
        switch model.entries.count {
        case 0:
            desired = 216
        case 1:
            desired = 296
        case 2:
            desired = 388
        default:
            desired = ChatHistoryNotchView.maxExpandedHeight
        }
        return min(upperCap, max(ChatHistoryNotchView.minExpandedHeight, desired))
    }
}
