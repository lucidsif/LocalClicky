//
//  CompanionPanelView.swift
//  leanring-buddy
//
//  The SwiftUI content hosted inside the menu bar panel. Shows the companion
//  voice status, push-to-talk shortcut, multi-backend selector, model creator,
//  drive mode settings, and diagnostics. Designed to feel like Loom's
//  recording panel — dark, rounded, minimal, and special.
//

import AVFoundation
import LocalBrainKit
import SwiftUI

@MainActor
final class PanelLayoutMetrics: ObservableObject {
    @Published var maxPanelHeight: CGFloat = 680
}

private struct BodyContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct FooterHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct CompanionPanelView: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var layoutMetrics = PanelLayoutMetrics()

    /// Measured natural height of the scrollable body, plus header/footer heights.
    @State private var bodyContentHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 44
    @State private var footerHeight: CGFloat = 44

    /// The model chosen in the "Add a model" dropdown (before hitting Download).
    /// Empty means "use the recommended/first fitting model".
    @State private var selectedDownloadModel: String = ""

    /// Presents the Model Creator / Role Profile sheet.
    @State private var showingModelCreator = false

    /// Expands the Diagnostics & Performance drawer.
    @State private var isDiagnosticsExpanded = false

    /// Expands the inline custom profiles list when profiles exist.
    @State private var showCustomProfilesList = false

    /// Bumped when non-Ollama UserDefaults-backed selections change so SwiftUI
    /// refreshes `MenuChip` labels immediately.
    @State private var selectionRevision = 0
    @State private var driveSelectionRevision = 0

    /// Editable backend configuration inputs.
    @State private var studioBrokerURLInput: String = ModelPreferences.studioBrokerURL
    @State private var mapleWorkingDirInput: String = ModelPreferences.mapleWorkingDirectory

    // Drive mode settings, bound directly to UserDefaults via ModelPreferences keys
    // so pickers and toggles reflect changes immediately.
    @AppStorage(ModelPreferences.driveModelKey) private var driveModel: String = DriveModelGuard.defaultModel
    @AppStorage(ModelPreferences.driveBackendKey) private var driveBackendRaw: String = InferenceBackend.ollama.rawValue
    @AppStorage(ModelPreferences.driveShortcutKey) private var driveShortcutRaw: String = BuddyPushToTalkShortcut.ShortcutOption.shiftControlSpace.rawValue
    @AppStorage(ModelPreferences.driveCardTimeoutKey) private var driveCardTimeout: Int = DriveSettings.defaultTimeoutChoice
    @AppStorage(ModelPreferences.driveSpeakEachStepKey) private var driveSpeakEachStep: Bool = true
    @AppStorage(ModelPreferences.maxScreenshotEdgeKey) private var maxScreenshotEdge: Int = ModelPreferences.defaultMaxScreenshotEdge

    private let screenshotEdgeChoices: [Int] = [1280, 1440, 1600, 0]

    private var maxScrollBodyHeight: CGFloat {
        let chromeHeight = headerHeight + footerHeight + 2
        return max(160, layoutMetrics.maxPanelHeight - chromeHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: HeaderHeightKey.self, value: proxy.size.height)
                })
            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.horizontal, DS.Spacing.lg)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    permissionsCopySection
                        .padding(.top, DS.Spacing.md)
                        .padding(.horizontal, DS.Spacing.lg)

                    if companionManager.allPermissionsGranted {
                        unifiedStatusHealthBar
                            .padding(.top, DS.Spacing.sm)
                            .padding(.horizontal, DS.Spacing.lg)

                        if companionManager.isDriving {
                            drivingStatusRow
                                .padding(.horizontal, DS.Spacing.lg)
                                .padding(.top, DS.Spacing.sm)
                        }

                        modelPickerRow
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)

                        backendAndModelsSection
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)

                        drawingSection
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)

                        driveModeSection
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)

                        if companionManager.activeBackend == .ollama {
                            modelDownloadSection
                                .padding(.horizontal, DS.Spacing.lg)
                                .padding(.top, DS.Spacing.sm)

                            localEngineStatusCard
                                .padding(.horizontal, DS.Spacing.lg)
                                .padding(.top, DS.Spacing.sm)

                            ollamaSetupButton
                                .padding(.horizontal, DS.Spacing.lg)
                        }

                        diagnosticsDrawer
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)
                    }

                    if !companionManager.allPermissionsGranted {
                        Spacer()
                            .frame(height: DS.Spacing.lg)

                        settingsSection
                            .padding(.horizontal, DS.Spacing.lg)
                    }

                    Spacer()
                        .frame(height: DS.Spacing.md)
                }
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: BodyContentHeightKey.self, value: proxy.size.height)
                })
            }
            .frame(height: bodyContentHeight > 0 ? min(bodyContentHeight, maxScrollBodyHeight) : nil)
            .frame(maxHeight: maxScrollBodyHeight)

            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.horizontal, DS.Spacing.lg)

            footerSection
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.vertical, DS.Spacing.md)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: FooterHeightKey.self, value: proxy.size.height)
                })
        }
        .frame(width: 320)
        .frame(maxHeight: layoutMetrics.maxPanelHeight)
        .background(panelBackground)
        .environment(\.colorScheme, .dark)
        .onPreferenceChange(BodyContentHeightKey.self) { bodyContentHeight = $0 }
        .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
        .onPreferenceChange(FooterHeightKey.self) { footerHeight = $0 }
        .onAppear {
            syncBackendInputsFromPreferences()
            if companionManager.providerCatalog.statuses.isEmpty {
                companionManager.refreshProviders()
            }
        }
        .sheet(isPresented: $showingModelCreator) {
            ModelCreatorSheet(
                companionManager: companionManager,
                initialBackend: companionManager.activeBackend
            ) {
                showingModelCreator = false
                selectionRevision += 1
                driveSelectionRevision += 1
            }
        }
    }

    // MARK: - Header

    private var panelHeader: some View {
        HStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: statusDotColor.opacity(0.6), radius: 4)

                Text("LocalClicky")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
            }

            Spacer()

            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)

            Button(action: {
                NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 20, height: 20)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(0.08))
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityLabel("Close panel")
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, 12)
    }

    // MARK: - Unified Status & Health Bar

    private var activeBackendStatus: ProviderStatus? {
        companionManager.providerCatalog.status(for: companionManager.activeBackend)
    }

    private var isActiveBackendReady: Bool {
        if let status = activeBackendStatus {
            return status.ready
        }
        if companionManager.activeBackend == .ollama {
            return companionManager.isLocalEngineReachable
        }
        return false
    }

    private var activeHealthModelLabel: String {
        _ = (selectionRevision, companionManager.selectionRevision)
        let role: ModelRole = (companionManager.selectedModel == CompanionManager.textModeID) ? .chat : .vision
        let backend = companionManager.activeBackend
        if let id = companionManager.selectedIdentifier(for: role, backend: backend), !id.isEmpty {
            return displayLabel(forIdentifier: id, backend: backend)
        }
        if backend == .ollama {
            return role == .chat ? companionManager.chatModelName : companionManager.visionModelName
        }
        return "No model"
    }

    private var unifiedStatusHealthBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                statusPill(
                    label: companionManager.activeBackend.shortName,
                    isHealthy: isActiveBackendReady
                )

                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(DS.Colors.blue400)
                    Text(activeHealthModelLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(DS.Colors.surface2)
                )
                .overlay(
                    Capsule()
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )

                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                statusPill(label: "Mic", isHealthy: companionManager.hasMicrophonePermission,
                           healthyValue: "Granted", unhealthyValue: "Not granted")
                statusPill(label: "Screen", isHealthy: companionManager.hasScreenRecordingPermission,
                           healthyValue: "Granted", unhealthyValue: "Not granted")
                statusPill(label: "AX", isHealthy: companionManager.hasAccessibilityPermission,
                           healthyValue: "Granted", unhealthyValue: "Not granted")
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 0.6)
        )
    }

    private func statusPill(
        label: String,
        isHealthy: Bool,
        healthyValue: String = "Ready",
        unhealthyValue: String = "Unavailable"
    ) -> some View {
        let color = isHealthy ? DS.Colors.success : DS.Colors.warning
        return HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(color)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(color.opacity(0.12))
        )
        .overlay(
            Capsule()
                .stroke(color.opacity(0.28), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(isHealthy ? healthyValue : unhealthyValue)
    }

    // MARK: - Permissions Copy

    @ViewBuilder
    private var permissionsCopySection: some View {
        if companionManager.allPermissionsGranted {
            Text("Hold \(BuddyPushToTalkShortcut.pushToTalkDisplayText) to talk.")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("This is LocalClicky.")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)

                Text("A buddy that lives next to your cursor, sees your screen, and points at things — running entirely on your Mac.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Fully local: no cloud, no API keys, no account. The screen is only captured when you press the hot key, and it never leaves this machine — everything runs through local models via Ollama.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.success)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Grant the permissions below to get started.")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Permissions

    private var settingsSection: some View {
        VStack(spacing: 2) {
            Text("PERMISSIONS")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 6)

            microphonePermissionRow
            accessibilityPermissionRow
            screenRecordingPermissionRow
        }
    }

    private var accessibilityPermissionRow: some View {
        let isGranted = companionManager.hasAccessibilityPermission
        return HStack {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isGranted ? DS.Colors.textTertiary : DS.Colors.warning)
                    .frame(width: 16)

                Text("Accessibility")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Spacer()

            if isGranted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                HStack(spacing: 6) {
                    Button(action: {
                        companionManager.requestAccessibilityPermission()
                    }) {
                        Text("Grant")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(DS.Colors.textOnAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(DS.Colors.accent))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()

                    Button(action: {
                        WindowPositionManager.revealAppInFinder()
                        WindowPositionManager.openAccessibilitySettings()
                    }) {
                        Text("Find App")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(DS.Colors.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().stroke(DS.Colors.borderSubtle, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var screenRecordingPermissionRow: some View {
        let isGranted = companionManager.hasScreenRecordingPermission
        return HStack {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.dashed.badge.record")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isGranted ? DS.Colors.textTertiary : DS.Colors.warning)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Screen Recording")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Text(isGranted
                         ? "Only takes a screenshot when you use the hotkey"
                         : "Quit and reopen after granting")
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }

            Spacer()

            if isGranted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                Button(action: {
                    companionManager.requestScreenRecordingPermission()
                }) {
                    Text("Grant")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(DS.Colors.accent))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .padding(.vertical, 6)
    }

    private var microphonePermissionRow: some View {
        let isGranted = companionManager.hasMicrophonePermission
        return HStack {
            HStack(spacing: 8) {
                Image(systemName: "mic")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isGranted ? DS.Colors.textTertiary : DS.Colors.warning)
                    .frame(width: 16)

                Text("Microphone")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }

            Spacer()

            if isGranted {
                HStack(spacing: 4) {
                    Circle()
                        .fill(DS.Colors.success)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.success)
                }
            } else {
                Button(action: {
                    let status = AVCaptureDevice.authorizationStatus(for: .audio)
                    if status == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    } else {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }) {
                    Text("Grant")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textOnAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(DS.Colors.accent))
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - Mode Picker

    private var modelPickerRow: some View {
        HStack {
            Text("Mode")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer()

            HStack(spacing: 0) {
                modelOptionButton(label: "Vision", modelID: CompanionManager.visionModeID)
                modelOptionButton(label: "Text", modelID: CompanionManager.textModeID)
            }
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
        }
        .padding(.vertical, 2)
    }

    private func modelOptionButton(label: String, modelID: String) -> some View {
        let isSelected = companionManager.selectedModel == modelID
        return Button(action: {
            companionManager.setSelectedModel(modelID)
        }) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(isSelected ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isSelected ? Color.white.opacity(0.1) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - Backend & Models

    private var backendAndModelsSection: some View {
        let backend = companionManager.activeBackend
        let backendStatus = companionManager.providerCatalog.status(for: backend)
        let backendProfiles = companionManager.customProfiles.filter { $0.backend == backend }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("BACKEND & MODELS")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundColor(DS.Colors.textTertiary)

                Spacer()

                if backend == .ollama && hasNonDefaultOllamaSelections {
                    Button("Reset") {
                        companionManager.resetModelsToDefaults()
                        syncBackendInputsFromPreferences()
                        selectionRevision += 1
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.blue400)
                    .pointerCursor()
                }

                Button(action: { companionManager.refreshProviders() }) {
                    if companionManager.isProbingProviders {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.65)
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(DS.Colors.textSecondary)
                    }
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .disabled(companionManager.isProbingProviders)
                .help("Refresh backend providers")
                .accessibilityLabel("Refresh backend providers")

                Button(action: { showingModelCreator = true }) {
                    Text("Create Model…")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(DS.Colors.blue400)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(DS.Colors.blue500.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }

            // Backend segmented picker
            Picker(
                "Backend",
                selection: Binding(
                    get: { companionManager.activeBackend },
                    set: { newBackend in
                        companionManager.setActiveBackend(newBackend)
                        selectionRevision += 1
                    }
                )
            ) {
                ForEach(InferenceBackend.allCases, id: \.self) { item in
                    Text(item.shortName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // Visible unready reason banner whenever the active backend is not ready
            if let status = backendStatus, !status.ready {
                unreadyReasonBanner(
                    backend: backend,
                    reason: status.reason ?? "Provider is currently unavailable."
                )
            }

            // Optional endpoint / workspace config for Studio Broker & T3 Maple
            if backend == .studioBroker {
                studioBrokerConfigRow
            } else if backend == .piMaple {
                mapleWorkingDirectoryConfigRow
            }

            // Role pickers (unified across Ollama and non-Ollama backends)
            if backend == .ollama {
                ollamaRoleDropdownRow(title: "Text", role: .chat, options: chatModelOptions)
                ollamaRoleDropdownRow(title: "Vision", role: .vision, options: visionModelOptions)
                ollamaRoleDropdownRow(title: "Pointing", role: .grounding, options: visionModelOptions)

                if companionManager.groundingFallsBackToVision {
                    Text("\(companionManager.groundingModelName) is not installed, so pointing uses the Vision model.")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                providerRoleDropdownRow(title: "Text", role: .chat, backend: backend)
                providerRoleDropdownRow(title: "Vision", role: .vision, backend: backend)
                providerRoleDropdownRow(title: "Pointing", role: .grounding, backend: backend)
            }

            // Custom profiles badge & quick delete
            if !companionManager.customProfiles.isEmpty {
                customProfilesBadgeBar(backendProfiles: backendProfiles)
            }

            if let storeError = companionManager.profileStoreError {
                Text(storeError)
                    .font(.system(size: 10))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func unreadyReasonBanner(backend: InferenceBackend, reason: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.warning)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(backend.displayName) not ready")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(DS.Colors.warningText)
                Text(reason)
                    .font(.system(size: 10))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.warning.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(DS.Colors.warning.opacity(0.30), lineWidth: 0.75)
        )
    }

    private func syncBackendInputsFromPreferences() {
        studioBrokerURLInput = ModelPreferences.studioBrokerURL
        mapleWorkingDirInput = ModelPreferences.mapleWorkingDirectory
    }

    private var studioBrokerConfigRow: some View {
        HStack(spacing: 6) {
            Text("URL")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
            TextField("http://127.0.0.1:8895/v1", text: $studioBrokerURLInput)
                .textFieldStyle(.plain)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(DS.Colors.textPrimary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.surface2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
                .accessibilityLabel("Studio Broker URL")
                .accessibilityValue(studioBrokerURLInput)
                .onSubmit {
                    companionManager.setStudioBrokerURL(studioBrokerURLInput)
                    syncBackendInputsFromPreferences()
                }
            Button("Apply") {
                companionManager.setStudioBrokerURL(studioBrokerURLInput)
                syncBackendInputsFromPreferences()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(DS.Colors.blue400)
            .pointerCursor()
        }
    }

    private var mapleWorkingDirectoryConfigRow: some View {
        HStack(spacing: 6) {
            Text("Dir")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
            TextField(ModelPreferences.defaultMapleWorkingDirectory, text: $mapleWorkingDirInput)
                .textFieldStyle(.plain)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(DS.Colors.textPrimary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.surface2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
                .accessibilityLabel("T3 Maple working directory")
                .accessibilityValue(mapleWorkingDirInput)
                .onSubmit {
                    companionManager.setMapleWorkingDirectory(mapleWorkingDirInput)
                    syncBackendInputsFromPreferences()
                }
            Button("Apply") {
                companionManager.setMapleWorkingDirectory(mapleWorkingDirInput)
                syncBackendInputsFromPreferences()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(DS.Colors.blue400)
            .pointerCursor()
        }
    }

    private func customProfilesBadgeBar(backendProfiles: [ModelProfile]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button(action: { showCustomProfilesList.toggle() }) {
                    HStack(spacing: 5) {
                        Image(systemName: showCustomProfilesList ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundColor(DS.Colors.textTertiary)
                        Text("Custom profiles (\(companionManager.customProfiles.count))")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(DS.Colors.textSecondary)
                        if !backendProfiles.isEmpty {
                            Text("\(backendProfiles.count) active")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(DS.Colors.blue400)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(DS.Colors.blue500.opacity(0.15)))
                        }
                    }
                }
                .buttonStyle(.plain)
                .pointerCursor()

                Spacer()
            }

            if showCustomProfilesList {
                VStack(spacing: 4) {
                    ForEach(companionManager.customProfiles) { profile in
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(profile.name)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(DS.Colors.textPrimary)
                                    .lineLimit(1)
                                Text("\(profile.backend.shortName) · \(profile.baseModelId)")
                                    .font(.system(size: 9))
                                    .foregroundColor(DS.Colors.textTertiary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(action: {
                                companionManager.deleteCustomProfile(id: profile.id)
                                selectionRevision += 1
                                driveSelectionRevision += 1
                            }) {
                                Image(systemName: "trash")
                                    .font(.system(size: 10))
                                    .foregroundColor(DS.Colors.destructiveText)
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .help("Delete \(profile.name)")
                            .accessibilityLabel("Delete \(profile.name) profile")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                .fill(DS.Colors.surface1)
                        )
                    }
                }
            }
        }
    }

    private var hasNonDefaultOllamaSelections: Bool {
        _ = (selectionRevision, companionManager.selectionRevision)
        return companionManager.chatModelName != LocalModels.defaultChatModel
            || companionManager.visionModelName != LocalModels.defaultVisionModel
            || companionManager.groundingModelName != LocalModels.defaultGroundingModel
            || ModelPreferences.selectedProfileID(for: .chat, backend: .ollama) != nil
            || ModelPreferences.selectedProfileID(for: .vision, backend: .ollama) != nil
            || ModelPreferences.selectedProfileID(for: .grounding, backend: .ollama) != nil
    }

    // MARK: - Drawing (ink style and shapes)

    private var drawingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("DRAWING")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(DS.Colors.textTertiary)
                .accessibilityAddTraits(.isHeader)

            InkStyleRow(inkTrail: companionManager.inkTrail)

            VStack(alignment: .leading, spacing: 3) {
                Toggle(isOn: Binding(
                    get: { companionManager.drawingEnabled },
                    set: { companionManager.setDrawingEnabled($0) }
                )) {
                    Text("Let Clicky draw (beta)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .toggleStyle(.switch)
                .tint(DS.Colors.accent)

                Text("Shapes are being tested. They may land in the wrong place.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Drive Mode

    private var driveBackend: InferenceBackend {
        InferenceBackend(rawValue: driveBackendRaw) ?? .ollama
    }

    private var driveShortcut: BuddyPushToTalkShortcut.ShortcutOption {
        BuddyPushToTalkShortcut.ShortcutOption(rawValue: driveShortcutRaw) ?? .shiftControlSpace
    }

    private var selectedDriveProfile: ModelProfile? {
        _ = driveSelectionRevision
        guard let profileID = ModelPreferences.selectedDriveProfileID(backend: driveBackend) else { return nil }
        return companionManager.customProfiles.first { $0.id == profileID && $0.backend == driveBackend }
    }

    private var effectiveDriveModelIdentifier: String {
        _ = driveSelectionRevision
        if let profile = selectedDriveProfile {
            return profile.id
        }
        if driveBackend == .ollama {
            return driveModel
        }
        if let stored = ModelPreferences.selectedDriveModel(for: driveBackend), !stored.isEmpty {
            return stored
        }
        return companionManager.providerCatalog.models(for: driveBackend, role: .vision).first?.id ?? ""
    }

    private var effectiveDriveDisplayLabel: String {
        _ = driveSelectionRevision
        if let profile = selectedDriveProfile {
            return "\(profile.name) (profile)"
        }
        if driveBackend == .ollama {
            return driveModel
        }
        let id = effectiveDriveModelIdentifier
        if id.isEmpty {
            return "Select vision model"
        }
        if let descriptor = companionManager.providerCatalog.status(for: driveBackend)?.models.first(where: { $0.id == id || $0.name == id }) {
            return descriptor.name
        }
        return id
    }

    private var driveVisionModelDescriptors: [InferenceModelDescriptor] {
        companionManager.providerCatalog.models(for: driveBackend, role: .vision)
    }

    private var driveVisionProfiles: [ModelProfile] {
        companionManager.customProfiles.filter { $0.backend == driveBackend && $0.supportsVision }
    }

    private var currentDriveRefusalReason: String? {
        _ = driveSelectionRevision
        let backend = driveBackend
        if let profile = selectedDriveProfile {
            return DriveModelGuard.refusalReason(
                model: profile.baseModelId,
                backend: backend,
                isVisionCapable: profile.supportsVision
            )
        }
        let modelId = effectiveDriveModelIdentifier
        if backend == .ollama {
            return DriveModelGuard.refusalReason(model: modelId, backend: .ollama, isVisionCapable: true)
        }
        let isVision = companionManager.providerCatalog.status(for: backend)?
            .models
            .first(where: { $0.id == modelId || $0.name == modelId })?
            .supportsVision ?? false
        return DriveModelGuard.refusalReason(model: modelId, backend: backend, isVisionCapable: isVision)
    }

    private var isDriveModelMissingInOllama: Bool {
        guard driveBackend == .ollama,
              companionManager.isLocalEngineReachable,
              !companionManager.installedModels.isEmpty else { return false }
        let installedNames = companionManager.installedModels.map(\.name)
        let targetModel = selectedDriveProfile?.baseModelId ?? driveModel
        return !OllamaClient.modelInstalled(targetModel, among: installedNames)
    }

    private var drivingStatusRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(DS.Colors.blue400)
                .frame(width: 7, height: 7)

            Text("Clicky is driving")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)

            Spacer()

            Button(action: { companionManager.stopDriveRun() }) {
                Text("Stop")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(DS.Colors.textOnAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(DS.Colors.destructive))
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
        )
    }

    private var driveModeSection: some View {
        let currentShortcut = driveShortcut
        let shortcutConflicts = currentShortcut.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
        return VStack(alignment: .leading, spacing: 6) {
            Text("DRIVE MODE")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(DS.Colors.textTertiary)
                .accessibilityAddTraits(.isHeader)

            // Drive backend picker
            HStack {
                Text("Drive backend")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(InferenceBackend.allCases, id: \.self) { backend in
                        Button(action: {
                            driveBackendRaw = backend.rawValue
                            driveSelectionRevision += 1
                        }) {
                            if backend == driveBackend {
                                Label(backend.displayName, systemImage: "checkmark")
                            } else {
                                Text(backend.displayName)
                            }
                        }
                    }
                } label: {
                    MenuChip(text: driveBackend.displayName)
                }
                .accessibilityLabel("Drive backend")
                .accessibilityValue(driveBackend.displayName)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 185, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 2)

            // Drive model picker
            HStack {
                Text("Drive model")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    if driveBackend == .ollama {
                        let installedDriveModels = companionManager.installedModels
                            .map(\.name)
                            .filter { DriveModelGuard.allows($0) }
                        let ollamaDriveChoices = Array(NSOrderedSet(array: DriveModelGuard.choices + installedDriveModels)) as? [String] ?? DriveModelGuard.choices
                        ForEach(ollamaDriveChoices, id: \.self) { choice in
                            Button(action: {
                                ModelPreferences.setSelectedDriveProfileID(nil, backend: .ollama)
                                driveModel = choice
                                driveSelectionRevision += 1
                            }) {
                                if choice == driveModel && selectedDriveProfile == nil {
                                    Label(choice, systemImage: "checkmark")
                                } else {
                                    Text(choice)
                                }
                            }
                        }
                        driveProfileMenuSection(for: .ollama)
                    } else {
                        if driveVisionModelDescriptors.isEmpty && driveVisionProfiles.isEmpty {
                            Text("No vision models available on \(driveBackend.displayName)")
                        } else {
                            ForEach(driveVisionModelDescriptors) { model in
                                Button(action: {
                                    ModelPreferences.setSelectedDriveProfileID(nil, backend: driveBackend)
                                    ModelPreferences.setSelectedDriveModel(model.id, for: driveBackend)
                                    driveSelectionRevision += 1
                                }) {
                                    if effectiveDriveModelIdentifier == model.id && selectedDriveProfile == nil {
                                        Label(model.name, systemImage: "checkmark")
                                    } else {
                                        Text(model.name)
                                    }
                                }
                            }
                            driveProfileMenuSection(for: driveBackend)
                        }
                    }
                } label: {
                    MenuChip(text: effectiveDriveDisplayLabel)
                }
                .accessibilityLabel("Drive model")
                .accessibilityValue(effectiveDriveDisplayLabel)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 185, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 2)

            if let refusalReason = currentDriveRefusalReason {
                Text(refusalReason)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(DS.Colors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isDriveModelMissingInOllama {
                Text("\(selectedDriveProfile?.baseModelId ?? driveModel) isn't pulled in Ollama yet.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("Drive shortcut")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(BuddyPushToTalkShortcut.ShortcutOption.allCases, id: \.self) { option in
                        let conflicts = option.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
                        Button(action: {
                            driveShortcutRaw = option.rawValue
                            companionManager.reloadDriveShortcut()
                        }) {
                            if option == currentShortcut {
                                Label(option.displayText, systemImage: "checkmark")
                            } else if conflicts {
                                Text("\(option.displayText)  ·  used by Talk")
                            } else {
                                Text(option.displayText)
                            }
                        }
                        .disabled(conflicts)
                    }
                } label: {
                    MenuChip(text: currentShortcut.displayText)
                }
                .accessibilityLabel("Drive shortcut")
                .accessibilityValue(currentShortcut.displayText)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 185, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 2)
            .onChange(of: driveShortcutRaw) { _, _ in
                companionManager.reloadDriveShortcut()
            }

            if shortcutConflicts {
                Text("Same keys as Talk (\(BuddyPushToTalkShortcut.pushToTalkDisplayText)) — choose another shortcut.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(DS.Colors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("Card timeout")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(DriveSettings.timeoutChoices, id: \.self) { choice in
                        Button(action: { driveCardTimeout = choice }) {
                            if choice == driveCardTimeout {
                                Label(DriveSettings.timeoutLabel(choice), systemImage: "checkmark")
                            } else {
                                Text(DriveSettings.timeoutLabel(choice))
                            }
                        }
                    }
                } label: {
                    MenuChip(text: DriveSettings.timeoutLabel(driveCardTimeout))
                }
                .accessibilityLabel("Card timeout")
                .accessibilityValue(DriveSettings.timeoutLabel(driveCardTimeout))
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 185, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 2)

            HStack {
                Text("Speak each step")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Toggle("", isOn: $driveSpeakEachStep)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(DS.Colors.accent)
                    .scaleEffect(0.8)
                    .accessibilityLabel("Speak each step")
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func driveProfileMenuSection(for backend: InferenceBackend) -> some View {
        if !driveVisionProfiles.isEmpty {
            Divider()
            ForEach(driveVisionProfiles) { profile in
                Button(action: {
                    ModelPreferences.setSelectedDriveProfileID(profile.id, backend: backend)
                    driveSelectionRevision += 1
                }) {
                    if selectedDriveProfile?.id == profile.id {
                        Label("\(profile.name) (profile)", systemImage: "checkmark")
                    } else {
                        Text("\(profile.name) (profile)")
                    }
                }
            }
        }
    }

    // MARK: - Role Dropdown Helpers

    private var chatModelOptions: [InstalledOllamaModel] {
        let capable = companionManager.chatCapableModelNames
        let all = companionManager.installedModels
        return capable.isEmpty ? all : all.filter { capable.contains($0.name) }
    }

    private var visionModelOptions: [InstalledOllamaModel] {
        let capable = companionManager.visionCapableModelNames
        return companionManager.installedModels.filter { capable.contains($0.name) }
    }

    private func displayLabel(forIdentifier identifier: String, backend: InferenceBackend) -> String {
        if ModelPreferences.isProfileIdentifier(identifier),
           let profile = companionManager.customProfiles.first(where: { $0.id == identifier && $0.backend == backend }) {
            return "\(profile.name) (profile)"
        }
        if let descriptor = companionManager.providerCatalog.status(for: backend)?.models.first(where: { $0.id == identifier || $0.name == identifier }) {
            return descriptor.name
        }
        return identifier
    }

    private func ollamaRoleDropdownRow(
        title: String,
        role: ModelRole,
        options: [InstalledOllamaModel]
    ) -> some View {
        _ = (selectionRevision, companionManager.selectionRevision)
        let currentIdentifier = companionManager.selectedIdentifier(for: role, backend: .ollama) ?? role.defaultModel
        let currentLabel = displayLabel(forIdentifier: currentIdentifier, backend: .ollama)
        let matchingProfiles = companionManager.customProfiles.filter {
            $0.backend == .ollama && $0.roles.contains(role)
        }

        return HStack {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer()

            Menu {
                if options.isEmpty && matchingProfiles.isEmpty {
                    Text("No compatible models found")
                } else {
                    ForEach(options, id: \.name) { model in
                        let suffix = companionManager.isRecommendedModel(model.name) ? "  ·  best for your mac" : ""
                        Button(action: {
                            companionManager.setSelection(model.name, for: role, backend: .ollama)
                            selectionRevision += 1
                        }) {
                            if model.name == currentIdentifier {
                                Label("\(model.name)  ·  \(model.sizeDescription)\(suffix)", systemImage: "checkmark")
                            } else {
                                Text("\(model.name)  ·  \(model.sizeDescription)\(suffix)")
                            }
                        }
                    }
                    if !matchingProfiles.isEmpty {
                        Divider()
                        ForEach(matchingProfiles) { profile in
                            Button(action: {
                                companionManager.setSelection(profile.id, for: role, backend: .ollama)
                                selectionRevision += 1
                            }) {
                                if profile.id == currentIdentifier {
                                    Label("\(profile.name) (profile)", systemImage: "checkmark")
                                } else {
                                    Text("\(profile.name) (profile)")
                                }
                            }
                        }
                    }
                }
            } label: {
                MenuChip(text: currentLabel)
            }
            .accessibilityLabel("\(title) model")
            .accessibilityValue(currentLabel)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: 185, alignment: .trailing)
            .pointerCursor()
        }
        .padding(.vertical, 2)
    }

    private func providerRoleDropdownRow(
        title: String,
        role: ModelRole,
        backend: InferenceBackend
    ) -> some View {
        _ = (selectionRevision, companionManager.selectionRevision)
        let discovered = companionManager.providerCatalog.models(for: backend, role: role)
        let matchingProfiles = companionManager.customProfiles.filter {
            $0.backend == backend && $0.roles.contains(role)
        }
        let currentIdentifier = companionManager.selectedIdentifier(for: role, backend: backend)
        let currentLabel = currentIdentifier.map { displayLabel(forIdentifier: $0, backend: backend) } ?? "None"

        return HStack {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer()

            Menu {
                if discovered.isEmpty && matchingProfiles.isEmpty {
                    Text("No compatible models on \(backend.displayName)")
                } else {
                    ForEach(discovered) { model in
                        Button(action: {
                            companionManager.setSelection(model.id, for: role, backend: backend)
                            selectionRevision += 1
                        }) {
                            if model.id == currentIdentifier {
                                Label(model.name, systemImage: "checkmark")
                            } else {
                                Text(model.name)
                            }
                        }
                    }
                    if !matchingProfiles.isEmpty {
                        Divider()
                        ForEach(matchingProfiles) { profile in
                            Button(action: {
                                companionManager.setSelection(profile.id, for: role, backend: backend)
                                selectionRevision += 1
                            }) {
                                if profile.id == currentIdentifier {
                                    Label("\(profile.name) (profile)", systemImage: "checkmark")
                                } else {
                                    Text("\(profile.name) (profile)")
                                }
                            }
                        }
                    }
                }
            } label: {
                MenuChip(text: currentLabel)
            }
            .accessibilityLabel("\(title) model")
            .accessibilityValue(currentLabel)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: 185, alignment: .trailing)
            .pointerCursor()
        }
        .padding(.vertical, 2)
    }

    // MARK: - Model Download (one-click, fit-gated)

    private var effectiveDownloadChoice: CatalogModel? {
        let models = companionManager.downloadableModels
        if let chosen = models.first(where: { $0.name == selectedDownloadModel }) { return chosen }
        return models.first(where: { companionManager.isRecommendedModel($0.name) }) ?? models.first
    }

    @ViewBuilder
    private var modelDownloadSection: some View {
        if companionManager.isLocalEngineReachable {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("ADD A MODEL")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(DS.Colors.textTertiary)
                    Spacer()
                    if companionManager.autotuneStatus.isInstalled {
                        Text("autotune ✓")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(DS.Colors.success)
                    }
                }

                if let downloading = companionManager.downloadingModelName {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(downloading)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(DS.Colors.textPrimary)
                            Spacer()
                            Text(companionManager.downloadStatusText ?? "")
                                .font(.system(size: 10))
                                .foregroundColor(DS.Colors.textTertiary)
                            Button("Cancel") { companionManager.cancelDownload() }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(DS.Colors.blue400)
                                .pointerCursor()
                        }
                        ProgressView(value: companionManager.downloadFraction)
                            .progressViewStyle(.linear)
                            .tint(DS.Colors.accent)
                    }
                } else if companionManager.downloadableModels.isEmpty {
                    Text("All models that fit this Mac are installed.")
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                } else {
                    downloadPickerRow
                }
            }
        }
    }

    private var downloadPickerRow: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(companionManager.downloadableModels, id: \.name) { model in
                    let best = companionManager.isRecommendedModel(model.name) ? "  ·  best" : ""
                    Button(action: { selectedDownloadModel = model.name }) {
                        Text(String(format: "%@  ·  %.1f GB%@", model.name, model.sizeGB, best))
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(effectiveDownloadChoice.map { String(format: "%@ · %.1f GB", $0.name, $0.sizeGB) } ?? "Choose a model")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(DS.Colors.borderSubtle, lineWidth: 0.5))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: 185, alignment: .leading)
            .pointerCursor()

            Spacer()

            Button(action: {
                if let choice = effectiveDownloadChoice { companionManager.downloadModel(choice.name) }
            }) {
                Text("Download")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(DS.Colors.textOnAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(DS.Colors.accent))
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .disabled(effectiveDownloadChoice == nil)
        }
    }

    // MARK: - Ollama setup (download / start)

    @ViewBuilder
    private var ollamaSetupButton: some View {
        if !companionManager.isLocalEngineReachable {
            VStack(alignment: .leading, spacing: 6) {
                Button(action: { companionManager.installOrStartOllama() }) {
                    HStack(spacing: 6) {
                        if companionManager.ollamaInstallInProgress {
                            ProgressView().controlSize(.small).scaleEffect(0.8)
                        } else {
                            Image(systemName: companionManager.isOllamaInstalled ? "play.fill" : "arrow.down.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(companionManager.isOllamaInstalled ? "Start Ollama" : "Download Ollama")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(DS.Colors.textOnAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous).fill(DS.Colors.accent))
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .disabled(companionManager.ollamaInstallInProgress)

                if let message = companionManager.ollamaInstallMessage {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 8)
        }
    }

    // MARK: - Local Engine Status

    private var localEngineStatusCard: some View {
        let reachable = companionManager.isLocalEngineReachable
        let missing = companionManager.missingLocalModels
        let allReady = reachable && missing.isEmpty

        let iconName = allReady ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
        let iconColor = allReady ? DS.Colors.success : DS.Colors.warning
        let title = allReady ? "Local engine ready" : (reachable ? "Models missing" : "Ollama not running")
        let detail: String = {
            if allReady { return "All on-device · nothing leaves your Mac" }
            if !reachable {
                return companionManager.isOllamaInstalled ? "Tap below to start it." : "Tap below to download it."
            }
            return "Missing: " + missing.joined(separator: ", ") + " — add it below."
        }()

        return Button(action: {
            companionManager.refreshLocalEngineStatus()
            companionManager.refreshInstalledModels()
            companionManager.refreshProviders()
        }) {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(iconColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundColor(DS.Colors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - Diagnostics & Performance Drawer

    private var diagnosticsDrawer: some View {
        _ = companionManager.selectionRevision
        return DisclosureGroup(isExpanded: $isDiagnosticsExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Button(action: { companionManager.runQuickLatencyPing() }) {
                        HStack(spacing: 5) {
                            if companionManager.isRunningLatencyPing {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.6)
                                    .frame(width: 11, height: 11)
                            } else {
                                Image(systemName: "bolt.horizontal.fill")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            Text(companionManager.isRunningLatencyPing ? "Pinging…" : "Ping Active Backend")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundColor(DS.Colors.blue400)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(DS.Colors.blue500.opacity(0.14))
                        )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .disabled(companionManager.isRunningLatencyPing)

                    Spacer(minLength: 0)

                    if let pingStatus = companionManager.lastPingStatus {
                        Text(pingStatus)
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(pingStatusColor(pingStatus))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                if let metrics = companionManager.lastTurnMetrics {
                    diagnosticRow("Last backend", value: metrics.backend.displayName)
                    diagnosticRow("Last model", value: metrics.modelId)
                    diagnosticRow("TTFT", value: metrics.ttftMs.map { String(format: "%.0f ms", $0) } ?? "—")
                    diagnosticRow("Throughput", value: metrics.tokensPerSecond.map { String(format: "%.1f tok/s", $0) } ?? "—")
                    diagnosticRow("Total time", value: String(format: "%.0f ms", metrics.totalMs))
                } else {
                    Text("No inference turns recorded yet.")
                        .font(.system(size: 10))
                        .foregroundColor(DS.Colors.textTertiary)
                }

                diagnosticRow(
                    "AX walk",
                    value: companionManager.lastAXWalkMs.map { String(format: "%.0f ms", $0) } ?? "—"
                )

                Divider()
                    .background(DS.Colors.borderSubtle)

                VStack(alignment: .leading, spacing: 5) {
                    workerRow(title: "T3 Pi", backend: .piT3, state: companionManager.piT3WorkerState)
                    workerRow(title: "T3 Maple", backend: .piMaple, state: companionManager.piMapleWorkerState)
                }

                HStack {
                    Text("Piper TTS")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                    Spacer()
                    statusPill(
                        label: companionManager.isUsingNeuralVoice ? "Neural (Piper)" : "Apple Fallback",
                        isHealthy: companionManager.isUsingNeuralVoice,
                        healthyValue: "Active",
                        unhealthyValue: "Fallback"
                    )
                }

                HStack {
                    Text("Max screenshot edge")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Spacer()

                    Menu {
                        ForEach(screenshotEdgeChoices, id: \.self) { edge in
                            Button(action: {
                                companionManager.setMaxScreenshotEdge(edge)
                            }) {
                                if edge == maxScreenshotEdge {
                                    Label(screenshotEdgeLabel(edge), systemImage: "checkmark")
                                } else {
                                    Text(screenshotEdgeLabel(edge))
                                }
                            }
                        }
                    } label: {
                        MenuChip(text: screenshotEdgeLabel(maxScreenshotEdge))
                    }
                    .accessibilityLabel("Max screenshot edge")
                    .accessibilityValue(screenshotEdgeLabel(maxScreenshotEdge))
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(maxWidth: 155, alignment: .trailing)
                    .pointerCursor()
                }

                if !companionManager.recentTurns.isEmpty {
                    Divider()
                        .background(DS.Colors.borderSubtle)

                    Text("RECENT TURNS")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundColor(DS.Colors.textTertiary)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(companionManager.recentTurns) { turn in
                            recentTurnRow(turn)
                        }
                    }
                }
            }
            .padding(.top, 6)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
        } label: {
            Text("Diagnostics & Performance")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(DS.Colors.textSecondary)
        }
        .tint(DS.Colors.textTertiary)
    }

    private func pingStatusColor(_ status: String) -> Color {
        if status.hasPrefix("Error") {
            return DS.Colors.destructiveText
        }
        if status.hasPrefix("OK") {
            return DS.Colors.success
        }
        return DS.Colors.textSecondary
    }

    private func workerRow(title: String, backend: InferenceBackend, state: PiWorkerState) -> some View {
        HStack(spacing: 6) {
            workerStateBadge(title: title, state: state)
            Spacer(minLength: 0)
            Button(action: { companionManager.restartPiWorker(for: backend) }) {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9, weight: .semibold))
                    Text("Restart")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundColor(DS.Colors.blue400)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(DS.Colors.blue500.opacity(0.12))
                )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .disabled(state == .starting)
        }
    }

    private func recentTurnRow(_ turn: RecentTurnSummary) -> some View {
        let dotColor = turn.succeeded ? DS.Colors.success : DS.Colors.destructiveText
        let latencyText: String = {
            guard turn.succeeded else { return "failed" }
            if let ttftMs = turn.ttftMs {
                return String(format: "%.0f ms", ttftMs)
            }
            return String(format: "%.0f ms", turn.totalMs)
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)

            Text(turn.backend.shortName)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(DS.Colors.textSecondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule()
                        .fill(DS.Colors.surface2)
                )

            Text("\(turn.label) · \(turn.modelId)")
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            Text(latencyText)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(turn.succeeded ? DS.Colors.textSecondary : DS.Colors.destructiveText)
                .lineLimit(1)
        }
    }

    private func diagnosticRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
            Spacer()
            Text(value)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func workerStateBadge(title: String, state: PiWorkerState) -> some View {
        let color: Color = {
            switch state {
            case .ready: return DS.Colors.success
            case .busy, .starting: return DS.Colors.blue400
            case .cold, .stopped: return DS.Colors.textTertiary
            case .crashed: return DS.Colors.destructiveText
            }
        }()
        return HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("\(title): \(state.rawValue)")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(DS.Colors.surface2)
        )
        .overlay(
            Capsule()
                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
        )
    }

    private func screenshotEdgeLabel(_ edge: Int) -> String {
        edge == 0 ? "Unscaled" : "\(edge) px"
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Button(action: {
                NSApp.terminate(nil)
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .medium))
                    Text("Quit LocalClicky")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
    }

    // MARK: - Visual Helpers

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(DS.Colors.background)
            .shadow(color: Color.black.opacity(0.5), radius: 20, x: 0, y: 10)
            .shadow(color: Color.black.opacity(0.3), radius: 4, x: 0, y: 2)
    }

    private var statusDotColor: Color {
        if !companionManager.isOverlayVisible {
            return DS.Colors.textTertiary
        }
        switch companionManager.voiceState {
        case .idle:
            return DS.Colors.success
        case .listening, .processing, .responding:
            return DS.Colors.blue400
        }
    }

    private var statusText: String {
        if !companionManager.allPermissionsGranted {
            return "Setup"
        }
        if !companionManager.isOverlayVisible {
            return "Ready"
        }
        switch companionManager.voiceState {
        case .idle:
            return "Active"
        case .listening:
            return "Listening"
        case .processing:
            return "Processing"
        case .responding:
            return "Responding"
        }
    }
}

/// The rounded chip a pop-up menu shows for its current choice.
private struct MenuChip: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(DS.Colors.textTertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
        )
    }
}

/// "Ink style": the four presets. It observes the trail model so the label
/// follows the choice, and the model re-resolves the style live when it changes.
private struct InkStyleRow: View {
    @ObservedObject var inkTrail: InkTrailModel

    var body: some View {
        HStack {
            Text("Ink style")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)

            Spacer()

            Menu {
                ForEach(InkPreset.allCases, id: \.self) { preset in
                    Button(action: { inkTrail.preset = preset }) {
                        if preset == inkTrail.preset {
                            Label(preset.displayName, systemImage: "checkmark")
                        } else {
                            Text(preset.displayName)
                        }
                    }
                }
            } label: {
                MenuChip(text: inkTrail.preset.displayName)
            }
            .accessibilityLabel("Ink style")
            .accessibilityValue(inkTrail.preset.displayName)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: 185, alignment: .trailing)
            .pointerCursor()
        }
        .padding(.vertical, 2)
    }
}
