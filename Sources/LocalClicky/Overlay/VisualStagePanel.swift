//
//  VisualStagePanel.swift
//  LocalClicky
//
//  Floating non-activating dark-glass stage window for Phase 2 offline
//  SVG/CSS/Canvas2D visual explanations. Runs in an isolated WKWebView with
//  non-persistent storage, strict CSP, a WKContentRuleList network blocker,
//  and a navigation delegate that allows only `about:blank`.
//

import AppKit
import LocalBrainKit
import SwiftUI
import WebKit

final class VisualStageNSPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        sharingType = .none
        isOpaque = false
        backgroundColor = .clear
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hasShadow = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private enum VisualStageLayout {
    static let canvasSize2D = CGSize(width: 680, height: 400)
    static let canvasSize3D = CGSize(width: 820, height: 520)
    static let outerShadowPadding: CGFloat = 18
    static let estimatedChromeHeight: CGFloat = 100

    @MainActor
    static func resolvedCanvasSize(is3D: Bool, screen: NSScreen?) -> CGSize {
        let desired = is3D ? canvasSize3D : canvasSize2D
        let visibleFrame = AgentCardMargins.visibleFrame(for: screen)
        guard !visibleFrame.isEmpty else { return desired }
        let marginInset = AgentCardMargins.edgeMargin * 2
        let horizontalOverhead = (outerShadowPadding * 2) + marginInset
        let verticalOverhead = (outerShadowPadding * 2) + estimatedChromeHeight + marginInset
        let maxWidth = max(360, floor(visibleFrame.width - horizontalOverhead))
        let maxHeight = max(240, floor(visibleFrame.height - verticalOverhead))
        return CGSize(
            width: min(desired.width, maxWidth),
            height: min(desired.height, maxHeight)
        )
    }
}

/// Transparent AppKit drag handle placed behind the header bar's title region so
/// dragging the header repositions the floating panel while pointer drags inside
/// the WKWebView canvas pass straight through to interactive 3D/2D scenes.
private struct WindowTitlebarDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView {
        DragHandleNSView()
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}

    final class DragHandleNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

@MainActor
private final class VisualStageModel: ObservableObject {
    @Published var title: String = "Interactive Visual"
    @Published var is3D: Bool = false
    @Published var canvasSize: CGSize = VisualStageLayout.canvasSize2D
    @Published var isLoading: Bool = true
    @Published var htmlDocument: String = ""
    @Published var isPaused: Bool = false
    @Published var speed: Double = 1.0
    @Published var replayToken: Int = 0
    @Published var resetCameraToken: Int = 0
    @Published var compiledRuleList: WKContentRuleList?
}

private struct OfflineStageWebView: NSViewRepresentable {
    let htmlDocument: String
    let isPaused: Bool
    let speed: Double
    let replayToken: Int
    let resetCameraToken: Int
    let compiledRuleList: WKContentRuleList?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isPaused: isPaused,
            speed: speed,
            replayToken: replayToken,
            resetCameraToken: resetCameraToken
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        if let compiledRuleList {
            config.userContentController.add(compiledRuleList)
            context.coordinator.installedRuleList = true
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.underPageBackgroundColor = NSColor(red: 13.0 / 255.0, green: 19.0 / 255.0, blue: 30.0 / 255.0, alpha: 1.0)

        if compiledRuleList == nil {
            context.coordinator.compileRulesAndLoad(into: webView, htmlDocument: htmlDocument)
        } else {
            context.coordinator.loadIfChanged(htmlDocument, into: webView)
        }

        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if let compiledRuleList, !context.coordinator.installedRuleList {
            webView.configuration.userContentController.add(compiledRuleList)
            context.coordinator.installedRuleList = true
        }

        context.coordinator.desiredPaused = isPaused
        context.coordinator.desiredSpeed = speed

        guard !context.coordinator.isWaitingForRuleCompilation else {
            context.coordinator.pendingDocument = htmlDocument
            return
        }

        let didLoadNewDocument = context.coordinator.loadIfChanged(htmlDocument, into: webView)
        if didLoadNewDocument {
            context.coordinator.lastReplayToken = replayToken
            context.coordinator.lastResetCameraToken = resetCameraToken
            return
        }

        if context.coordinator.lastPaused != isPaused {
            context.coordinator.lastPaused = isPaused
            webView.evaluateJavaScript(
                "window.__lcControl?.setPaused(\(isPaused ? "true" : "false"));",
                completionHandler: nil
            )
        }

        if abs(context.coordinator.lastSpeed - speed) > 0.001 {
            context.coordinator.lastSpeed = speed
            webView.evaluateJavaScript(
                "window.__lcControl?.setSpeed(\(speed));",
                completionHandler: nil
            )
        }

        if context.coordinator.lastReplayToken != replayToken {
            context.coordinator.lastReplayToken = replayToken
            context.coordinator.reloadCurrentDocument(into: webView)
        }

        if context.coordinator.lastResetCameraToken != resetCameraToken {
            context.coordinator.lastResetCameraToken = resetCameraToken
            webView.evaluateJavaScript(
                "window.__lcControl?.resetCamera?.();",
                completionHandler: nil
            )
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loadedDocument: String = ""
        var pendingDocument: String = ""
        var installedRuleList = false
        var isWaitingForRuleCompilation = false
        var lastPaused: Bool
        var lastSpeed: Double
        var lastReplayToken: Int
        var lastResetCameraToken: Int
        var desiredPaused: Bool
        var desiredSpeed: Double

        init(isPaused: Bool, speed: Double, replayToken: Int, resetCameraToken: Int) {
            self.lastPaused = isPaused
            self.lastSpeed = speed
            self.lastReplayToken = replayToken
            self.lastResetCameraToken = resetCameraToken
            self.desiredPaused = isPaused
            self.desiredSpeed = speed
        }

        func compileRulesAndLoad(into webView: WKWebView, htmlDocument: String) {
            pendingDocument = htmlDocument
            guard let store = WKContentRuleListStore.default() else {
                loadIfChanged(pendingDocument, into: webView)
                return
            }
            isWaitingForRuleCompilation = true
            store.compileContentRuleList(
                forIdentifier: "localclicky-visual-stage-block-all",
                encodedContentRuleList: VisualStageSandbox.blockAllNetworkRuleListJSON
            ) { [weak self, weak webView] ruleList, _ in
                Task { @MainActor [weak self, weak webView] in
                    guard let self, let webView else { return }
                    self.isWaitingForRuleCompilation = false
                    if let ruleList, !self.installedRuleList {
                        webView.configuration.userContentController.add(ruleList)
                        self.installedRuleList = true
                    }
                    self.loadIfChanged(self.pendingDocument, into: webView)
                }
            }
        }

        @discardableResult
        func loadIfChanged(_ document: String, into webView: WKWebView) -> Bool {
            guard !document.isEmpty, document != loadedDocument else { return false }
            loadedDocument = document
            lastPaused = desiredPaused
            lastSpeed = desiredSpeed
            webView.loadHTMLString(document, baseURL: URL(string: "about:blank"))
            return true
        }

        func reloadCurrentDocument(into webView: WKWebView) {
            guard !loadedDocument.isEmpty else { return }
            lastPaused = desiredPaused
            lastSpeed = desiredSpeed
            webView.loadHTMLString(loadedDocument, baseURL: URL(string: "about:blank"))
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.request.url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            lastPaused = desiredPaused
            lastSpeed = desiredSpeed
            let js = "window.__lcControl?.setSpeed(\(desiredSpeed));window.__lcControl?.setPaused(\(desiredPaused ? "true" : "false"));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}

private struct VisualStageView: View {
    @ObservedObject var model: VisualStageModel
    let onClose: () -> Void

    private var stageBackground: Color {
        Color(red: 13.0 / 255.0, green: 19.0 / 255.0, blue: 30.0 / 255.0)
    }

    private var accentBlue: Color {
        Color(red: 88.0 / 255.0, green: 166.0 / 255.0, blue: 1.0)
    }

    private var offlineGreen: Color {
        Color(red: 92.0 / 255.0, green: 224.0 / 255.0, blue: 168.0 / 255.0)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(Color.white.opacity(0.08))
            stageContent
            Divider().background(Color.white.opacity(0.08))
            footerToolbar
        }
        .frame(width: model.canvasSize.width)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(stageBackground.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(accentBlue.opacity(0.28), lineWidth: 1.2)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Color.black.opacity(0.45), radius: 22, x: 0, y: 10)
        .padding(VisualStageLayout.outerShadowPadding)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(accentBlue)

                Text(model.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(Color(red: 232.0 / 255.0, green: 237.0 / 255.0, blue: 245.0 / 255.0))
                    .lineLimit(1)

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Circle()
                        .fill(offlineGreen)
                        .frame(width: 6, height: 6)
                    Text("100% Offline")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(offlineGreen)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(offlineGreen.opacity(0.12))
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(offlineGreen.opacity(0.26), lineWidth: 1)
                        )
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.leading, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .background(WindowTitlebarDragHandle())

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.72))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close visual stage (Esc)")
            .padding(.trailing, 14)
        }
    }

    @ViewBuilder
    private var stageContent: some View {
        if model.isLoading {
            ZStack {
                stageBackground
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(accentBlue)
                    Text(model.is3D ? "Building interactive 3D visual..." : "Building interactive visual...")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.75))
                }
            }
            .frame(width: model.canvasSize.width, height: model.canvasSize.height)
        } else {
            OfflineStageWebView(
                htmlDocument: model.htmlDocument,
                isPaused: model.isPaused,
                speed: model.speed,
                replayToken: model.replayToken,
                resetCameraToken: model.resetCameraToken,
                compiledRuleList: model.compiledRuleList
            )
            .frame(width: model.canvasSize.width, height: model.canvasSize.height)
        }
    }

    private var footerToolbar: some View {
        HStack(spacing: 8) {
            toolbarButton(
                title: model.isPaused ? "Play" : "Pause",
                systemImage: model.isPaused ? "play.fill" : "pause.fill",
                isActive: model.isPaused,
                disabled: model.isLoading
            ) {
                model.isPaused.toggle()
            }

            HStack(spacing: 4) {
                ForEach([0.5, 1.0, 2.0], id: \.self) { rate in
                    let isSelected = abs(model.speed - rate) < 0.01
                    Button {
                        model.speed = rate
                    } label: {
                        Text(rate == 0.5 ? "0.5×" : (rate == 1.0 ? "1×" : "2×"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(isSelected ? accentBlue : Color.white.opacity(0.8))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? accentBlue.opacity(0.18) : Color.white.opacity(0.08))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isLoading)
                }
            }

            toolbarButton(
                title: "Replay",
                systemImage: "arrow.counterclockwise",
                isActive: false,
                disabled: model.isLoading
            ) {
                model.replayToken += 1
            }

            if model.is3D {
                toolbarButton(
                    title: "Reset View",
                    systemImage: "viewfinder",
                    isActive: false,
                    disabled: model.isLoading
                ) {
                    model.resetCameraToken += 1
                }
                .help("Reset 3D camera view (or double-click canvas)")
            }

            Spacer(minLength: 4)

            if model.is3D {
                Text("Drag to rotate · Scroll to zoom")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(Color.white.opacity(0.55))
                    .lineLimit(1)
            }

            toolbarButton(
                title: "Esc",
                systemImage: "xmark",
                isActive: false,
                disabled: false,
                isSecondary: true,
                action: onClose
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func toolbarButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        disabled: Bool,
        isSecondary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(
                isActive
                    ? accentBlue
                    : (isSecondary ? Color.white.opacity(0.75) : Color.white.opacity(disabled ? 0.45 : 0.95))
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isActive
                            ? accentBlue.opacity(0.18)
                            : Color.white.opacity(isSecondary ? 0.07 : 0.11)
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

@MainActor
final class VisualStageWindowManager {
    private var panel: VisualStageNSPanel?
    private var hostingView: NSHostingView<VisualStageView>?
    private let model = VisualStageModel()
    private var isCompilingRules = false
    private var lastScreenFrame: CGRect?
    private var lastIs3D: Bool?
    private var lastCanvasSize: CGSize?

    var isShowing: Bool {
        panel?.isVisible == true
    }

    func showLoading(
        title: String,
        is3D: Bool = false,
        screen: NSScreen?,
        onClose: @escaping @MainActor () -> Void
    ) {
        precompileRuleListIfNeeded()
        model.title = title
        model.is3D = is3D
        model.canvasSize = VisualStageLayout.resolvedCanvasSize(is3D: is3D, screen: screen)
        model.isLoading = true
        model.htmlDocument = ""
        model.isPaused = false
        model.speed = 1.0
        model.replayToken = 0
        model.resetCameraToken = 0
        presentPanel(screen: screen, repositionIfScreenChanged: true, onClose: onClose)
    }

    func render(
        title: String,
        htmlBody: String,
        reduceMotion: Bool,
        is3D: Bool = false,
        screen: NSScreen?,
        onClose: @escaping @MainActor () -> Void
    ) {
        precompileRuleListIfNeeded()
        model.title = title
        model.is3D = is3D
        model.canvasSize = VisualStageLayout.resolvedCanvasSize(is3D: is3D, screen: screen)
        model.isPaused = reduceMotion
        model.speed = 1.0
        model.replayToken = 0
        model.resetCameraToken = 0
        model.htmlDocument = VisualStageSandbox.wrapOfflineDocument(
            body: htmlBody,
            reduceMotion: reduceMotion
        )
        model.isLoading = false
        presentPanel(screen: screen, repositionIfScreenChanged: false, onClose: onClose)
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        hostingView = nil
        lastScreenFrame = nil
        lastIs3D = nil
        lastCanvasSize = nil
        model.is3D = false
        model.canvasSize = VisualStageLayout.canvasSize2D
        model.isLoading = true
        model.htmlDocument = ""
        model.resetCameraToken = 0
    }

    private func precompileRuleListIfNeeded() {
        guard model.compiledRuleList == nil, !isCompilingRules,
              let store = WKContentRuleListStore.default() else { return }
        isCompilingRules = true
        store.compileContentRuleList(
            forIdentifier: "localclicky-visual-stage-block-all",
            encodedContentRuleList: VisualStageSandbox.blockAllNetworkRuleListJSON
        ) { [weak self] ruleList, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCompilingRules = false
                if let ruleList {
                    self.model.compiledRuleList = ruleList
                }
            }
        }
    }

    private func centeredOrigin(for size: CGSize, on screen: NSScreen?) -> CGPoint {
        let visibleFrame = AgentCardMargins.visibleFrame(for: screen)
        let desiredOrigin = CGPoint(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.midY - size.height / 2
        )
        return AgentCardMargins.clampedOrigin(desiredOrigin, size: size, in: visibleFrame)
    }

    private func presentPanel(
        screen: NSScreen?,
        repositionIfScreenChanged: Bool,
        onClose: @escaping @MainActor () -> Void
    ) {
        let rootView = VisualStageView(model: model, onClose: onClose)
        let screenFrame = screen?.frame

        if let panel, let hostingView {
            hostingView.rootView = rootView
            hostingView.layoutSubtreeIfNeeded()
            let desiredSize = hostingView.fittingSize
            let sizeChanged =
                abs(panel.frame.width - desiredSize.width) > 1
                || abs(panel.frame.height - desiredSize.height) > 1
                || lastIs3D != model.is3D
                || lastCanvasSize != model.canvasSize
            let screenChanged = repositionIfScreenChanged && screenFrame != lastScreenFrame

            if sizeChanged || screenChanged {
                let origin = centeredOrigin(for: desiredSize, on: screen)
                let targetFrame = CGRect(origin: origin, size: desiredSize)
                hostingView.frame = CGRect(origin: .zero, size: desiredSize)
                panel.setFrame(targetFrame, display: true)
                lastScreenFrame = screenFrame
                lastIs3D = model.is3D
                lastCanvasSize = model.canvasSize
            }
            panel.orderFrontRegardless()
            return
        }

        let hosting = NSHostingView(rootView: rootView)
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let clampedOrigin = centeredOrigin(for: size, on: screen)
        let frame = CGRect(origin: clampedOrigin, size: size)

        let newPanel = VisualStageNSPanel(contentRect: frame)
        hosting.frame = CGRect(origin: .zero, size: size)
        newPanel.contentView = hosting
        self.hostingView = hosting
        self.panel = newPanel
        self.lastScreenFrame = screenFrame
        self.lastIs3D = model.is3D
        self.lastCanvasSize = model.canvasSize
        newPanel.orderFrontRegardless()
    }
}
