//
//  DraftAgentRun.swift
//  LocalClicky
//
//  One "open an email draft" run in the app: the DraftRunWorld that DraftRunDriver drives. It shows
//  the step card, speaks (or, with VoiceOver on, announces) the fixed lines, calls the draft model
//  through the same gateway client chat uses, and opens the compose link in its app in the background.
//
//  It sends nothing: the only thing it does to a mail app is open a link. It presses nothing, moves no
//  pointer and posts no key events. The message and the address stay out of the debug log; the TEMP
//  `draft` event carries counts and names only.
//

import AppKit
import LocalBrainKit

@MainActor
final class DraftAgentRun: DraftRunWorld {
    private static let finalCardSeconds = 6.0

    private let request: EmailDraftRequest
    private let speak: (String) async -> Void
    private let client: OllamaClient
    private let model: String
    private let keepAlive: String
    private let contextWindow: Int
    private lazy var panel = DraftRunPanel(request: request, onStop: { [weak self] in self?.interrupt() })

    private var task: Task<Void, Never>?
    private var stopFlag = false
    private(set) var isActive = false

    init(request: EmailDraftRequest, client: OllamaClient, model: String, keepAlive: String, contextWindow: Int,
         speak: @escaping (String) async -> Void) {
        self.request = request
        self.client = client
        self.model = model
        self.keepAlive = keepAlive
        self.contextWindow = contextWindow
        self.speak = speak
    }

    func start(onFinish: @escaping @MainActor (DraftRunState) -> Void) {
        isActive = true
        task = Task {
            let final = await DraftRunDriver(request: request, gmailAccountIndex: ModelPreferences.gmailAccountIndex,
                                             world: self).run()
            isActive = false
            onFinish(final)
            try? await Task.sleep(nanoseconds: UInt64(Self.finalCardSeconds * 1_000_000_000))
            if !Task.isCancelled { panel.hide() }
        }
    }

    /// A talk press or the card's Stop: the driver reads this between steps.
    func interrupt() {
        guard isActive else { return }
        stopFlag = true
    }

    /// Closes the card of a finished run at once, so a new run does not draw over it.
    func dismiss() {
        guard !isActive else { return }
        task?.cancel()
        panel.hide()
    }

    // MARK: - DraftRunWorld

    func show(_ state: DraftRunState, line: String) async {
        panel.show(state, line: line)
        if NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: line,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        } else if DraftNarration.isSpoken(state, request: request) {
            // The user is already talking to Clicky after a talk press; speech now would reach the microphone.
            if state == .stopped { return }
            await speak(line)
        }
    }

    func say(_ line: String) async {
        if NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: line,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        } else {
            await speak(line)
        }
    }

    func makeGenerator() -> DraftWriter.Generate {
        let client = client, model = model, keepAlive = keepAlive, contextWindow = contextWindow
        return { system, user in
            let result = try await client.streamChat(
                model: model, messages: [.system(system), .user(user)], temperature: 0.4, maxTokens: 600,
                keepAlive: keepAlive, contextWindow: contextWindow, onText: { _ in })
            return result.text
        }
    }

    func open(_ opening: ComposeTarget.Opening) async -> Bool {
        await BrowserActionExecutor.openInApp(url: opening.url, bundleIdentifier: opening.bundleIdentifier, activates: false)
    }

    func isStopRequested() -> Bool { stopFlag }

    func now() -> Double { ProcessInfo.processInfo.systemUptime }

    func finished(_ summary: DraftRunSummary) {
        // TEMP debug logger (remove at project end)
        TempAppDebugLog.append("draft", summary.logFields)
    }
}
