//
//  CompanionPanelView.swift
//  leanring-buddy
//
//  The SwiftUI content hosted inside the menu bar panel. Shows the companion
//  voice status, push-to-talk shortcut, multi-backend selector, model creator,
//  drive mode settings, and diagnostics. Designed to feel like Loom's
//  recording panel — dark, rounded, minimal, and special.
//

import ClickyChromeKit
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

    /// Presents the New Model Profile sheet.
    @State private var showingModelCreator = false

    /// Expands the Diagnostics & Performance drawer.
    @State private var isDiagnosticsExpanded = false

    /// Persisted collapsible drawers for secondary sections (de-bloat).
    @AppStorage("localClicky.panel.voiceExpanded") private var isVoiceExpanded: Bool = false
    @AppStorage("localClicky.panel.advocateExpanded") private var isAdvocateExpanded: Bool = false
    @AppStorage("localClicky.panel.driveExpanded") private var isDriveExpanded: Bool = false
    @AppStorage("localClicky.panel.overlayWebExpanded") private var isOverlayWebExpanded: Bool = false

    /// Cached count of user-installed SKILL.md folders under Application Support/LocalClicky/app-skills.
    @State private var customAppSkillCount: Int = 0

    /// Expands the inline custom profiles list when profiles exist.
    @State private var showCustomProfilesList = false

    /// Bumped when UserDefaults-backed selections change so SwiftUI
    /// refreshes `MenuChip` labels immediately.
    @State private var selectionRevision = 0
    @State private var driveSelectionRevision = 0
    @State private var driveTrustRevision = 0

    /// Editable backend configuration inputs.
    @State private var studioBrokerURLInput: String = ModelPreferences.studioBrokerURL
    @State private var mapleWorkingDirInput: String = ModelPreferences.mapleWorkingDirectory
    @State private var speechServerURLInput: String = ModelPreferences.speechServerURL

    /// Inline custom ally voice enrollment input (Advocate "Our Side Voices").
    @State private var isAddingCustomAllyVoice: Bool = false
    @State private var customAllyVoiceName: String = ""

    // Computer Use (Drive) settings, bound directly to UserDefaults via ModelPreferences keys
    // so pickers and toggles reflect changes immediately.
    @AppStorage(ModelPreferences.driveBackendKey) private var driveBackendRaw: String = InferenceBackend.defaultBackend.rawValue
    @AppStorage(ModelPreferences.driveCardTimeoutKey) private var driveCardTimeout: Int = DriveSettings.defaultTimeoutChoice
    @AppStorage(ModelPreferences.driveSpeakEachStepKey) private var driveSpeakEachStep: Bool = true
    @AppStorage(ModelPreferences.driveDryRunKey) private var driveDryRun: Bool = false
    @AppStorage(ModelPreferences.interlockSensitivityKey) private var interlockSensitivityRaw: String = InterlockSensitivity.standard.rawValue
    @AppStorage(ModelPreferences.maxScreenshotEdgeKey) private var maxScreenshotEdge: Int = ModelPreferences.defaultMaxScreenshotEdge
    @AppStorage(ModelPreferences.autoFailoverToMapleKey) private var autoFailoverToMaple: Bool = true
    @AppStorage(ModelPreferences.autoWebSearchOnPageGapKey) private var autoWebSearchOnPageGap: Bool = false

    private let screenshotEdgeChoices: [Int] = [1024, 1280, 1440, 1600, 0]

    private var maxScrollBodyHeight: CGFloat {
        let chromeHeight = headerHeight + footerHeight + 2
        return max(160, layoutMetrics.maxPanelHeight - chromeHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                panelHeader
                if let activity = companionManager.liveActivityStatus {
                    liveActivityStrip(activity)
                }
            }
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

                        voiceLanguageDrawer
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)

                        advocateDrawer
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)

                        driveModeDrawer
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)

                        overlayWebDrawer
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.top, DS.Spacing.sm)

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
        .frame(width: 348)
        .frame(maxHeight: layoutMetrics.maxPanelHeight)
        .background(panelBackground)
        .environment(\.colorScheme, .dark)
        .onPreferenceChange(BodyContentHeightKey.self) { bodyContentHeight = $0 }
        .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
        .onPreferenceChange(FooterHeightKey.self) { footerHeight = $0 }
        .onAppear {
            syncBackendInputsFromPreferences()
            refreshCustomAppSkillCount()
            if companionManager.isAdvocateActive {
                isAdvocateExpanded = true
            }
            if companionManager.isDriving {
                isDriveExpanded = true
            }
            if companionManager.isLiveCompanionActive {
                isVoiceExpanded = true
            }
            if companionManager.providerCatalog.statuses.isEmpty {
                companionManager.refreshProviders()
            }
        }
        .onChange(of: companionManager.isAdvocateActive) { _, isActive in
            if isActive {
                isAdvocateExpanded = true
            }
        }
        .onChange(of: companionManager.isDriving) { _, isDriving in
            if isDriving {
                isDriveExpanded = true
            }
        }
        .onChange(of: companionManager.isLiveCompanionActive) { _, isActive in
            if isActive {
                isVoiceExpanded = true
            }
        }
        .onChange(of: isDriveExpanded) { _, expanded in
            if expanded {
                refreshCustomAppSkillCount()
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

    private func liveActivityStrip(_ activity: TurnActivityStatus) -> some View {
        let amber = Color(red: 0.98, green: 0.72, blue: 0.24)
        let fallbackOrange = Color(red: 0.98, green: 0.56, blue: 0.24)
        let accentColor: Color = activity.isNetworkCall
            ? amber
            : (activity.kind == .pageFallback ? fallbackOrange : DS.Colors.blue400)
        let badgeColor: Color = activity.isNetworkCall ? amber : DS.Colors.blue400

        return HStack(spacing: 6) {
            Image(systemName: activity.iconName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(accentColor)

            Text(activity.text)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Text(activity.isNetworkCall ? "WEB" : "LOCAL")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(badgeColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(badgeColor.opacity(0.18))
                )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(accentColor.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(accentColor.opacity(0.32), lineWidth: 0.75)
                )
        )
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.bottom, 8)
    }

    // MARK: - Unified Status & Health Bar

    private var readyEnginesCount: Int {
        InferenceBackend.allCases.filter {
            companionManager.providerCatalog.status(for: $0)?.ready == true
        }.count
    }

    private var activeHealthRole: ModelRole {
        (companionManager.selectedModel == CompanionManager.textModeID) ? .chat : .vision
    }

    private var activeHealthBackend: InferenceBackend {
        _ = (selectionRevision, companionManager.selectionRevision)
        return companionManager.roleBackend(for: activeHealthRole)
    }

    private var isActiveHealthBackendReady: Bool {
        companionManager.providerCatalog.status(for: activeHealthBackend)?.ready ?? false
    }

    private var activeHealthModelLabel: String {
        _ = (selectionRevision, companionManager.selectionRevision)
        let role = activeHealthRole
        let backend = activeHealthBackend
        if let id = companionManager.selectedIdentifier(for: role, backend: backend), !id.isEmpty {
            return displayLabel(forIdentifier: id, backend: backend)
        }
        if role == .vision,
           let chatId = companionManager.selectedIdentifier(for: .chat, backend: backend),
           !chatId.isEmpty {
            return displayLabel(forIdentifier: chatId, backend: backend)
        }
        return "No model"
    }

    private var unifiedStatusHealthBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                statusPill(
                    label: activeHealthBackend.shortName,
                    isHealthy: isActiveHealthBackendReady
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

                Text("\(readyEnginesCount)/\(InferenceBackend.allCases.count) ready")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(DS.Colors.textTertiary)
            }

            HStack(spacing: 6) {
                statusPill(label: "Mic", isHealthy: companionManager.hasMicrophonePermission,
                           healthyValue: "Granted", unhealthyValue: "Not granted")
                statusPill(label: "Screen", isHealthy: companionManager.hasScreenRecordingPermission,
                           healthyValue: "Granted", unhealthyValue: "Not granted")
                statusPill(label: "AX", isHealthy: companionManager.hasAccessibilityPermission,
                           healthyValue: "Granted", unhealthyValue: "Not granted")
                if driveDryRun {
                    dryRunBadgePill
                }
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

    private var dryRunBadgePill: some View {
        HStack(spacing: 3) {
            Image(systemName: "eye")
                .font(.system(size: 8.5, weight: .bold))
            Text("DRY-RUN")
                .font(.system(size: 9, weight: .bold, design: .rounded))
        }
        .foregroundColor(DS.Colors.hudAmber)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(
            Capsule()
                .fill(DS.Colors.hudAmber.opacity(0.16))
        )
        .overlay(
            Capsule()
                .stroke(DS.Colors.hudAmber.opacity(0.42), lineWidth: 0.6)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Dry-run mode enabled")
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
            let talkPrompt = companionManager.dictationTriggerMode == .tapToToggle
                ? "Tap \(BuddyPushToTalkShortcut.pushToTalkDisplayText) to start or stop talking."
                : "Hold \(BuddyPushToTalkShortcut.pushToTalkDisplayText) to talk."
            Text(talkPrompt)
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

                Text("Fully local: no cloud, no API keys, no account. The screen is only captured when you press the hot key, and it never leaves this machine — everything runs through your local engines (Studio Broker, T3 Pi, or T3 Maple).")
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

    // MARK: - Engines & Models

    private var selectedActiveBackendsInUse: [InferenceBackend] {
        _ = (selectionRevision, driveSelectionRevision, companionManager.selectionRevision)
        var ordered: [InferenceBackend] = [companionManager.activeBackend]
        for role in ModelRole.allCases {
            let roleBackend = companionManager.roleBackend(for: role)
            if !ordered.contains(roleBackend) {
                ordered.append(roleBackend)
            }
        }
        if !ordered.contains(driveBackend) {
            ordered.append(driveBackend)
        }
        if let adv = companionManager.advocateBackendOverride, !ordered.contains(adv) {
            ordered.append(adv)
        }
        return ordered
    }

    private var backendAndModelsSection: some View {
        _ = (selectionRevision, driveSelectionRevision, companionManager.selectionRevision)
        let defaultBackend = companionManager.activeBackend
        let inUseBackends = selectedActiveBackendsInUse
        let unreadyBackends = inUseBackends.compactMap { backend -> (InferenceBackend, String)? in
            guard let status = companionManager.providerCatalog.status(for: backend), !status.ready else {
                return nil
            }
            return (backend, status.reason ?? "Provider is currently unavailable.")
        }
        let backendProfiles = companionManager.customProfiles.filter {
            inUseBackends.contains($0.backend)
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("ENGINES & MODELS")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundColor(DS.Colors.textTertiary)

                Spacer()

                if companionManager.hasRoleBackendOverrides {
                    Button("Reset to default") {
                        companionManager.clearRoleBackendOverrides()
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
                .help("Refresh engines")
                .accessibilityLabel("Refresh engines")

                Button(action: { showingModelCreator = true }) {
                    Text("New Profile…")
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

            // 1-click Runtime Deployment Mode preset (100% Local | 100% Maple | Hybrid)
            VStack(alignment: .leading, spacing: 3) {
                Picker(
                    "Runtime Mode",
                    selection: Binding(
                        get: { companionManager.currentDeploymentMode },
                        set: { newMode in
                            companionManager.applyDeploymentMode(newMode)
                            autoFailoverToMaple = ModelPreferences.autoFailoverToMaple
                            driveBackendRaw = ModelPreferences.driveBackend.rawValue
                            selectionRevision += 1
                            driveSelectionRevision += 1
                        }
                    )
                ) {
                    ForEach(RuntimeDeploymentMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Runtime deployment mode")

                Text(companionManager.currentDeploymentMode.subtitle)
                    .font(.system(size: 10))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)
            }

            // Default Engine segmented picker
            Picker(
                "Default Engine",
                selection: Binding(
                    get: { companionManager.activeBackend },
                    set: { newBackend in
                        companionManager.setActiveBackend(newBackend)
                        driveBackendRaw = ModelPreferences.driveBackend.rawValue
                        selectionRevision += 1
                        driveSelectionRevision += 1
                    }
                )
            ) {
                ForEach(InferenceBackend.allCases, id: \.self) { item in
                    Text(item.shortName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            quickSetupRow

            if inUseBackends.contains(.studioBroker) || inUseBackends.contains(.piT3) {
                mapleFailoverToggleRow
            } else if companionManager.activeBackend == .piMaple {
                Text("Strict Maple mode: Studio and T3 Pi are never called.")
                    .font(.system(size: 9.5))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Visible unready reason banner for any selected engine that is unready
            ForEach(unreadyBackends, id: \.0) { item in
                unreadyReasonBanner(backend: item.0, reason: item.1)
            }

            // Inline endpoint / workspace config when Studio Broker or T3 Maple is selected
            if inUseBackends.contains(.studioBroker) {
                studioBrokerConfigRow
            }
            if inUseBackends.contains(.piMaple) {
                mapleWorkingDirectoryConfigRow
            }

            // Per-Role Engine + Model Pickers
            perRoleEngineAndModelRow(title: "Text", role: .chat, defaultBackend: defaultBackend)
            perRoleEngineAndModelRow(title: "Vision", role: .vision, defaultBackend: defaultBackend)
            perRoleEngineAndModelRow(title: "Pointing", role: .grounding, defaultBackend: defaultBackend)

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

    private var quickSetupRow: some View {
        let isStudioBestActive = companionManager.activeBackend == .studioBroker
            && !companionManager.hasRoleBackendOverrides
            && driveBackend == .studioBroker
        let isMapleOnlyActive = companionManager.activeBackend == .piMaple
            && !companionManager.hasRoleBackendOverrides
            && driveBackend == .piMaple
        let isPiT3Active = companionManager.activeBackend == .piT3
            && !companionManager.hasRoleBackendOverrides
            && driveBackend == .piT3

        return HStack(spacing: 5) {
            Text("Quick:")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(DS.Colors.textTertiary)

            quickPresetButton(
                title: "Studio",
                tooltip: "Studio Fast+Deep — Gemma 4 Vision + Qwen4 35B Text, Pointing & Drive (default)",
                isActive: isStudioBestActive
            ) {
                companionManager.applyStudioBestPreset()
                driveBackendRaw = ModelPreferences.driveBackend.rawValue
                selectionRevision += 1
                driveSelectionRevision += 1
            }

            quickPresetButton(
                title: "T3 Pi",
                tooltip: "Use T3 Pi for Text, Vision, Pointing & Drive",
                isActive: isPiT3Active
            ) {
                companionManager.applyPiT3Preset()
                driveBackendRaw = ModelPreferences.driveBackend.rawValue
                selectionRevision += 1
                driveSelectionRevision += 1
            }

            quickPresetButton(
                title: "Maple",
                tooltip: "Strict Maple-only mode — never calls Studio Broker or T3 Pi",
                isActive: isMapleOnlyActive
            ) {
                companionManager.applyMapleOnlyPreset()
                driveBackendRaw = ModelPreferences.driveBackend.rawValue
                selectionRevision += 1
                driveSelectionRevision += 1
            }

            Spacer(minLength: 0)
        }
    }

    private var mapleFailoverToggleRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: $autoFailoverToMaple) {
                Text("Auto-fallback to Maple when busy")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(DS.Colors.accent)

            Text("Only uses Maple if Studio or T3 Pi is offline or stalls (>6s).")
                .font(.system(size: 9.5))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func quickPresetButton(
        title: String,
        tooltip: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(isActive ? DS.Colors.blue400 : DS.Colors.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(isActive ? DS.Colors.blue500.opacity(0.22) : DS.Colors.surface2)
                )
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(tooltip)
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
        speechServerURLInput = ModelPreferences.speechServerURL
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

    // MARK: - Collapsible Section Drawers

    private var voiceLanguageSummaryChip: String {
        switch companionManager.spokenLanguageMode {
        case .auto: return "EN+BN"
        case .english: return "EN"
        case .bengali: return "বাংলা"
        }
    }

    private var voiceLanguageDrawer: some View {
        let isLive = companionManager.isLiveCompanionActive
        let summary = isLive ? "Live · \(voiceLanguageSummaryChip)" : voiceLanguageSummaryChip
        let tint: Color = isLive ? DS.Colors.hudSky : DS.Colors.textSecondary
        return panelDrawer(
            title: "Voice & Language",
            summary: summary,
            summaryTint: tint,
            isHighlighted: isLive,
            isExpanded: $isVoiceExpanded
        ) {
            voiceLanguageSection

            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.vertical, 2)

            liveCompanionSection
        }
    }

    private var advocateDrawer: some View {
        let isActive = companionManager.isAdvocateActive
        let mode = companionManager.advocateBrief.mode
        let summary = isActive ? "Active · \(mode.shortLabel)" : "Off"
        let tint: Color = isActive
            ? (mode == .answerCue ? DS.Colors.hudViolet : DS.Colors.hudEmerald)
            : DS.Colors.textTertiary
        return panelDrawer(
            title: "Silent Advocate & Answer Cue",
            summary: summary,
            summaryTint: tint,
            isHighlighted: isActive,
            isExpanded: $isAdvocateExpanded
        ) {
            conversationalAdvocateSection
        }
    }

    private var driveModeDrawer: some View {
        let summary: String
        let tint: Color
        let highlighted: Bool
        if companionManager.isDriving {
            summary = driveDryRun ? "Driving · Dry-run" : "Driving"
            tint = driveDryRun ? DS.Colors.hudAmber : DS.Colors.blue400
            highlighted = true
        } else if driveDryRun {
            summary = "Dry-run"
            tint = DS.Colors.hudAmber
            highlighted = true
        } else if currentDriveExecutionMode != nil {
            summary = "Ready"
            tint = DS.Colors.success
            highlighted = false
        } else {
            summary = "Setup"
            tint = DS.Colors.warningText
            highlighted = true
        }

        return panelDrawer(
            title: "Computer Use (Drive)",
            summary: summary,
            summaryTint: tint,
            isHighlighted: highlighted,
            isExpanded: $isDriveExpanded
        ) {
            driveModeSection
        }
    }

    private var overlayWebDrawer: some View {
        let summary: String = {
            if autoWebSearchOnPageGap {
                return companionManager.showChatHistoryNotch ? "Notch · Web" : "Web Auto"
            }
            return companionManager.showChatHistoryNotch ? "Notch · Local" : "Local"
        }()
        let tint: Color = autoWebSearchOnPageGap ? DS.Colors.hudAmber : DS.Colors.textSecondary
        return panelDrawer(
            title: "Overlay & Web",
            summary: summary,
            summaryTint: tint,
            isHighlighted: autoWebSearchOnPageGap,
            isExpanded: $isOverlayWebExpanded
        ) {
            drawingSection

            Divider()
                .background(DS.Colors.borderSubtle)
                .padding(.vertical, 2)

            browserWebSection
        }
    }

    private func panelDrawer<Content: View>(
        title: String,
        summary: String,
        summaryTint: Color = DS.Colors.textSecondary,
        isHighlighted: Bool = false,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                content()
            }
            .padding(.top, 7)
            .padding(.horizontal, 10)
            .padding(.bottom, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(summary)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(summaryTint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(isHighlighted ? summaryTint.opacity(0.14) : DS.Colors.surface2)
                    )
                    .overlay(
                        Capsule()
                            .stroke(isHighlighted ? summaryTint.opacity(0.32) : DS.Colors.borderSubtle, lineWidth: 0.5)
                    )
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.wrappedValue.toggle()
                }
            }
            .pointerCursor()
        }
        .tint(DS.Colors.textTertiary)
    }

    // MARK: - Overlay & Drawing (chat history notch, ink style, and shapes)

    private var drawingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Toggle(isOn: Binding(
                    get: { companionManager.showChatHistoryNotch },
                    set: { companionManager.setShowChatHistoryNotch($0) }
                )) {
                    Text("Top-center chat history notch")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(DS.Colors.accent)

                Text("Hover top-center below the menu bar to browse and copy recent replies.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            InkStyleRow(inkTrail: companionManager.inkTrail)

            VStack(alignment: .leading, spacing: 3) {
                Toggle(isOn: Binding(
                    get: { companionManager.drawingEnabled },
                    set: { companionManager.setDrawingEnabled($0) }
                )) {
                    Text("Let Clicky draw (beta)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(DS.Colors.accent)

                Text("Shapes are being tested. They may land in the wrong place.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Browser & Web Enrichment

    private var browserWebSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Toggle(isOn: $autoWebSearchOnPageGap) {
                    Text("Auto web search on page questions")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(DS.Colors.accent)

                Text("Off by default (100% local). Checks the web only if an open browser page lacks live info.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Voice & Language

    private var voiceLanguageSection: some View {
        _ = companionManager.voiceEngineRevision
        let mode = companionManager.spokenLanguageMode
        let sttPref = companionManager.voiceSTTPreference
        let ttsPref = companionManager.voiceTTSPreference
        let allowsSpeechServer = sttPref.effectiveAllowsStudioSpeechServer(activeBackend: companionManager.activeBackend)
            || ttsPref.effectiveAllowsStudioSpeechServer(activeBackend: companionManager.activeBackend)
        let serverHealthy = companionManager.isSpeechServerHealthy
        let ttsBengaliReady = companionManager.isBengaliTTSAvailable
        let needsBengaliSTTWarning = mode == .bengali
            && !companionManager.isBengaliSTTInstalled
            && !serverHealthy

        return VStack(alignment: .leading, spacing: 6) {
            // Dictation trigger mode (Hold vs Tap toggle)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Dictation mode")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Spacer()

                    Picker(
                        "Dictation mode",
                        selection: Binding(
                            get: { companionManager.dictationTriggerMode },
                            set: { companionManager.setDictationTriggerMode($0) }
                        )
                    ) {
                        ForEach(DictationTriggerMode.allCases, id: \.self) { trigger in
                            Text(trigger.shortLabel).tag(trigger)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 148)
                    .accessibilityLabel("Dictation mode")
                }

                Text("\(BuddyPushToTalkShortcut.pushToTalkDisplayText): \(companionManager.dictationTriggerMode.hintText)")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 1)

            // Spoken language picker
            HStack {
                Text("Spoken language")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(SpokenLanguageMode.allCases, id: \.self) { option in
                        Button(action: {
                            companionManager.setSpokenLanguageMode(option)
                        }) {
                            if option == mode {
                                Label(option.displayName, systemImage: "checkmark")
                            } else {
                                Text(option.displayName)
                            }
                        }
                    }
                } label: {
                    MenuChip(text: mode.displayName)
                }
                .accessibilityLabel("Spoken language")
                .accessibilityValue(mode.displayName)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 165, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 1)

            if needsBengaliSTTWarning {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.warning)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bengali mic needs Whisper")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(DS.Colors.warningText)
                        Text("Apple Speech is English-only. Run ./scripts/fetch-bengali-voice.sh for offline Bengali recognition.")
                            .font(.system(size: 9.5))
                            .foregroundColor(DS.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.warning.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .stroke(DS.Colors.warning.opacity(0.32), lineWidth: 0.75)
                )
            }

            // STT engine picker
            HStack {
                Text("STT engine")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(VoiceSTTPreference.allCases, id: \.self) { option in
                        Button(action: {
                            companionManager.setVoiceSTTPreference(option)
                        }) {
                            if option == sttPref {
                                Label(option.shortLabel, systemImage: "checkmark")
                            } else {
                                Text(option.shortLabel)
                            }
                        }
                    }
                } label: {
                    MenuChip(text: sttPref.shortLabel)
                }
                .accessibilityLabel("STT engine")
                .accessibilityValue(sttPref.shortLabel)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 175, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 1)

            // TTS engine picker
            HStack {
                Text("TTS engine")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(VoiceTTSPreference.allCases, id: \.self) { option in
                        Button(action: {
                            companionManager.setVoiceTTSPreference(option)
                        }) {
                            if option == ttsPref {
                                Label(option.shortLabel, systemImage: "checkmark")
                            } else {
                                Text(option.shortLabel)
                            }
                        }
                    }
                } label: {
                    MenuChip(text: ttsPref.shortLabel)
                }
                .accessibilityLabel("TTS engine")
                .accessibilityValue(ttsPref.shortLabel)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 175, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 1)

            if allowsSpeechServer {
                // Compact Speech Server row with status dot, editable loopback URL, and Reload
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(serverHealthy ? DS.Colors.success : DS.Colors.warning)
                                .frame(width: 6, height: 6)
                            Text("Speech server")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(DS.Colors.textSecondary)
                            Text(serverHealthy ? "Ready" : "Offline")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(serverHealthy ? DS.Colors.success : DS.Colors.warningText)
                        }

                        Spacer()

                        Button(action: {
                            companionManager.setSpeechServerURL(speechServerURLInput)
                            speechServerURLInput = companionManager.speechServerURL
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 9, weight: .semibold))
                                Text("Reload")
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundColor(DS.Colors.blue400)
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .help("Apply Speech Server URL and reload voice engines")
                        .accessibilityLabel("Reload voice engines")
                    }

                    TextField("http://127.0.0.1:8301", text: $speechServerURLInput)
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
                        .accessibilityLabel("Speech server URL")
                        .accessibilityValue(speechServerURLInput)
                        .onSubmit {
                            companionManager.setSpeechServerURL(speechServerURLInput)
                            speechServerURLInput = companionManager.speechServerURL
                        }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.surface1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
            } else {
                // Zero Mac Studio load indicator when both STT & TTS stay on-device CPU/Apple
                let zeroStudioBadgeText: String = (
                    companionManager.activeBackend == .piMaple
                        && (sttPref == .auto || ttsPref == .auto)
                )
                    ? "Maple mode · 0% Studio load · on-device CPU"
                    : "0% Studio GPU load · CPU/local only"
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(DS.Colors.success)
                            .frame(width: 6, height: 6)
                        Text(zeroStudioBadgeText)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(DS.Colors.success)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(DS.Colors.success.opacity(0.12))
                    )
                    .overlay(
                        Capsule()
                            .stroke(DS.Colors.success.opacity(0.28), lineWidth: 0.5)
                    )

                    Spacer(minLength: 4)

                    Button(action: { companionManager.refreshVoiceEngines() }) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Reload")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(DS.Colors.blue400)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help("Reload on-device CPU voices and STT")
                    .accessibilityLabel("Reload voice engines")
                }
            }

            // Active voice & STT summary
            VStack(alignment: .leading, spacing: 3) {
                voiceEngineStatusRow(
                    label: "Mic",
                    detail: companionManager.activeSTTDescription,
                    isReady: true
                )
                voiceEngineStatusRow(
                    label: "EN",
                    detail: companionManager.activeEnglishVoiceDescription,
                    isReady: true
                )
                voiceEngineStatusRow(
                    label: "BN",
                    detail: ttsBengaliReady
                        ? companionManager.bengaliTTSDescription
                        : "Text fallback · run scripts/fetch-bengali-voice.sh",
                    isReady: ttsBengaliReady
                )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
        }
    }

    // MARK: - Live Companion (Hands-Free Voice + Screen Watching)

    private var liveCompanionSection: some View {
        let isActive = companionManager.isLiveCompanionActive
        let currentShortcut = companionManager.liveCompanionShortcut
        let shortcutConflictsTalk = currentShortcut.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
        let shortcutConflictsAdvocate = currentShortcut.conflicts(with: companionManager.advocateShortcut)
        let sky = DS.Colors.hudSky
        let coral = DS.Colors.hudCoral

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("LIVE COMPANION · HANDS-FREE")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundColor(DS.Colors.textTertiary)
                    .accessibilityAddTraits(.isHeader)

                Spacer()

                Text(currentShortcut.displayText)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(DS.Colors.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(DS.Colors.surface2)
                    )
                    .overlay(
                        Capsule()
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                    )
            }

            // Primary Start / Stop Live Companion button
            Button(action: { companionManager.toggleLiveCompanionMode() }) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(isActive ? coral : sky)
                        .frame(width: 7, height: 7)
                        .shadow(color: (isActive ? coral : sky).opacity(0.6), radius: 3)

                    Text(isActive ? "Stop Live Companion" : "Start Live Companion")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)

                    Spacer()

                    if companionManager.liveCompanionCallsUsed > 0 {
                        let calls = companionManager.liveCompanionCallsUsed
                        Text("\(calls) \(calls == 1 ? "call" : "calls")")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundColor(DS.Colors.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.08))
                            )
                    }

                    Image(systemName: isActive ? "stop.fill" : "waveform.and.mic")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isActive ? coral : sky)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .fill((isActive ? coral : sky).opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .stroke((isActive ? coral : sky).opacity(0.40), lineWidth: 0.8)
                )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityLabel(isActive ? "Stop Live Companion" : "Start Live Companion")

            // Conflict-aware toggle shortcut picker
            HStack {
                Text("Toggle shortcut")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(BuddyPushToTalkShortcut.ShortcutOption.allCases, id: \.self) { option in
                        let conflictsTalk = option.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
                        let conflictsAdvocate = option.conflicts(with: companionManager.advocateShortcut)
                        let conflicts = conflictsTalk || conflictsAdvocate
                        Button(action: {
                            companionManager.setLiveCompanionShortcut(option)
                        }) {
                            if option == currentShortcut {
                                Label(option.displayText, systemImage: "checkmark")
                            } else if conflictsTalk {
                                Text("\(option.displayText)  ·  used by Talk")
                            } else if conflictsAdvocate {
                                Text("\(option.displayText)  ·  used by Advocate")
                            } else {
                                Text(option.displayText)
                            }
                        }
                        .disabled(conflicts)
                    }
                } label: {
                    MenuChip(text: currentShortcut.displayText)
                }
                .accessibilityLabel("Live Companion toggle shortcut")
                .accessibilityValue(currentShortcut.displayText)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 185, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 1)

            if shortcutConflictsTalk || shortcutConflictsAdvocate {
                let conflictTarget = shortcutConflictsTalk ? "Talk" : "Advocate"
                Text("Conflicts with \(conflictTarget) — choose another shortcut.")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Watch screen on each question toggle
            VStack(alignment: .leading, spacing: 3) {
                Toggle(isOn: Binding(
                    get: { companionManager.liveCompanionWatchScreen },
                    set: { companionManager.setLiveCompanionWatchScreen($0) }
                )) {
                    Text("Watch screen on each question")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(DS.Colors.accent)

                Text("0 calls while silent · reads Safari/screen only when you speak")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Conversational Advocate (Silent)

    private var advocateEngineLabel: String {
        if let override = companionManager.advocateBackendOverride {
            return override.displayName
        }
        return "Follow Chat"
    }

    private var conversationalAdvocateSection: some View {
        let isActive = companionManager.isAdvocateActive
        let brief = companionManager.advocateBrief
        let currentShortcut = companionManager.advocateShortcut
        let shortcutConflictsTalk = currentShortcut.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
        let shortcutConflictsLive = currentShortcut.conflicts(with: companionManager.liveCompanionShortcut)
        let emerald = DS.Colors.hudEmerald
        let violet = DS.Colors.hudViolet
        let coral = DS.Colors.hudCoral
        let idleAccent = brief.mode == .answerCue ? violet : emerald
        let buttonTitle = brief.mode == .answerCue
            ? (isActive ? "Stop Silent Answer Cue" : "Start Silent Answer Cue")
            : (isActive ? "Stop Silent Advocate" : "Start Silent Advocate")
        let buttonIcon = isActive
            ? "stop.fill"
            : (brief.mode == .answerCue ? "sparkles" : "ear.badge.waveform")

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("Audio-only · Hidden on screen share")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)

                Spacer()

                Text(currentShortcut.displayText)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(DS.Colors.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(DS.Colors.surface2)
                    )
                    .overlay(
                        Capsule()
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                    )
            }

            // Primary Start / Stop toggle button
            Button(action: { companionManager.toggleAdvocateMode() }) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(isActive ? coral : idleAccent)
                        .frame(width: 7, height: 7)
                        .shadow(color: (isActive ? coral : idleAccent).opacity(0.6), radius: 3)

                    Text(buttonTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)

                    Spacer()

                    Image(systemName: buttonIcon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isActive ? coral : idleAccent)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .fill((isActive ? coral : idleAccent).opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .stroke((isActive ? coral : idleAccent).opacity(0.40), lineWidth: 0.8)
                )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityLabel(buttonTitle)

            // Mode segmented picker (Coach | Answer | Both)
            VStack(alignment: .leading, spacing: 3) {
                Picker(
                    "Advocate mode",
                    selection: Binding(
                        get: { companionManager.advocateBrief.mode },
                        set: { companionManager.setAdvocateMode($0) }
                    )
                ) {
                    ForEach(AdvocateMode.allCases, id: \.self) { option in
                        Text(option.shortLabel).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Advocate mode")

                Text(brief.mode.subtitle)
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Virtual-call hardware separation toggle (ScreenCaptureKit system audio)
            VStack(alignment: .leading, spacing: 3) {
                Toggle(isOn: Binding(
                    get: { companionManager.advocateBrief.captureSystemAudio },
                    set: { companionManager.setAdvocateCaptureSystemAudio($0) }
                )) {
                    Text("Capture call audio (Zoom / Meet)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(DS.Colors.accent)
                .accessibilityLabel("Capture call audio for Zoom or Meet")

                Text("Hardware-separates Mic (You) vs Call Audio (Them), even on headphones.")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                if brief.captureSystemAudio && !companionManager.hasScreenRecordingPermission {
                    Text("Grant Screen Recording permission above to capture call audio.")
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundColor(DS.Colors.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Your Voice Profile (3-phrase local neural / acoustic voiceprint enrollment)
            userVoiceProfileCard(emerald: emerald, coral: coral)

            // Compact Solo test mode toggle for desk role-play testing
            VStack(alignment: .leading, spacing: 2) {
                Toggle(isOn: Binding(
                    get: { companionManager.advocateBrief.speakerMode == .alwaysCounterparty },
                    set: { isSolo in
                        companionManager.setAdvocateSpeakerMode(isSolo ? .alwaysCounterparty : .autoFirstIsUser)
                    }
                )) {
                    Text("Solo test mode (All = Them)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(DS.Colors.accent)
                .accessibilityLabel("Solo test mode, treat all speech as counterparty")

                Text("Treats all speech as the other speaker for solo desk role-play testing.")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Toggle shortcut picker
            HStack {
                Text("Toggle shortcut")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(BuddyPushToTalkShortcut.ShortcutOption.allCases, id: \.self) { option in
                        let conflictsTalk = option.conflicts(with: BuddyPushToTalkShortcut.currentShortcutOption)
                        let conflictsLive = option.conflicts(with: companionManager.liveCompanionShortcut)
                        let conflicts = conflictsTalk || conflictsLive
                        Button(action: {
                            companionManager.setAdvocateShortcut(option)
                        }) {
                            if option == currentShortcut {
                                Label(option.displayText, systemImage: "checkmark")
                            } else if conflictsTalk {
                                Text("\(option.displayText)  ·  used by Talk")
                            } else if conflictsLive {
                                Text("\(option.displayText)  ·  used by Live")
                            } else {
                                Text(option.displayText)
                            }
                        }
                        .disabled(conflicts)
                    }
                } label: {
                    MenuChip(text: currentShortcut.displayText)
                }
                .accessibilityLabel("Advocate toggle shortcut")
                .accessibilityValue(currentShortcut.displayText)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 185, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 1)

            if shortcutConflictsTalk || shortcutConflictsLive {
                let conflictTarget = shortcutConflictsTalk ? "Talk" : "Live Companion"
                Text("Conflicts with \(conflictTarget) — choose another shortcut.")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Advocate engine picker
            HStack {
                Text("Advocate engine")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    Button(action: { companionManager.setAdvocateBackendOverride(nil) }) {
                        if companionManager.advocateBackendOverride == nil {
                            Label("Follow Chat", systemImage: "checkmark")
                        } else {
                            Text("Follow Chat")
                        }
                    }
                    Divider()
                    ForEach(InferenceBackend.allCases, id: \.self) { backend in
                        Button(action: { companionManager.setAdvocateBackendOverride(backend) }) {
                            if companionManager.advocateBackendOverride == backend {
                                Label(backend.displayName, systemImage: "checkmark")
                            } else {
                                Text(backend.displayName)
                            }
                        }
                    }
                } label: {
                    MenuChip(text: advocateEngineLabel)
                }
                .accessibilityLabel("Advocate engine")
                .accessibilityValue(advocateEngineLabel)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 175, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 1)

            // Preset picker
            HStack {
                Text("Preset")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(AdvocatePreset.allCases, id: \.self) { preset in
                        Button(action: { companionManager.applyAdvocatePreset(preset) }) {
                            if preset == brief.preset {
                                Label(preset.displayName, systemImage: "checkmark")
                            } else {
                                Text(preset.displayName)
                            }
                        }
                    }
                } label: {
                    MenuChip(text: brief.preset.displayName)
                }
                .accessibilityLabel("Advocate preset")
                .accessibilityValue(brief.preset.displayName)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 185, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 1)

            // Compact pre-brief inputs: Who / Situation, Goal / Context, Callout language
            VStack(alignment: .leading, spacing: 5) {
                Text("Who / Situation")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                TextField(
                    brief.preset.counterpartyPlaceholder,
                    text: Binding(
                        get: { companionManager.advocateBrief.counterparty },
                        set: { newValue in
                            var updated = companionManager.advocateBrief
                            updated.counterparty = newValue
                            companionManager.setAdvocateBrief(updated)
                        }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.surface2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
                .accessibilityLabel("Who or situation")

                Text("Goal / Context")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .padding(.top, 2)
                TextField(
                    "What should Advocate watch for?",
                    text: Binding(
                        get: { companionManager.advocateBrief.goal },
                        set: { newValue in
                            var updated = companionManager.advocateBrief
                            updated.goal = newValue
                            companionManager.setAdvocateBrief(updated)
                        }
                    ),
                    axis: .vertical
                )
                .lineLimit(2...3)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.surface2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
                .accessibilityLabel("Goal or context")

                Text("Personal facts (local, optional)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .padding(.top, 2)
                TextField(
                    "e.g., Worked at Acme 2021–2024; Penicillin allergy; BP meds…",
                    text: Binding(
                        get: { companionManager.personalQuickFacts },
                        set: { companionManager.setPersonalQuickFacts($0) }
                    ),
                    axis: .vertical
                )
                .lineLimit(2...4)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.surface2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
                .accessibilityLabel("Personal facts, local and optional")

                Text("Stays 100% local on this Mac. Used silently for personal Q&A (never fabricated if missing).")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Text("Callout language")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Spacer()

                    Picker(
                        "Callout language",
                        selection: Binding(
                            get: { companionManager.advocateBrief.calloutLanguage },
                            set: { newLang in
                                var updated = companionManager.advocateBrief
                                updated.calloutLanguage = newLang
                                companionManager.setAdvocateBrief(updated)
                            }
                        )
                    ) {
                        ForEach(SpokenLanguageMode.allCases, id: \.self) { option in
                            Text(option.shortLabel).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 148)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )

            // Tracked Claims Ledger (when non-empty)
            if !companionManager.advocateClaimsLedger.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Tracked Claims (\(companionManager.advocateClaimsLedger.count))")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(DS.Colors.textSecondary)

                        Spacer()

                        Button("Clear") {
                            companionManager.clearAdvocateSession()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(DS.Colors.blue400)
                        .pointerCursor()
                        .accessibilityLabel("Clear Advocate session")
                    }

                    ForEach(Array(companionManager.advocateClaimsLedger.enumerated()), id: \.offset) { index, claim in
                        HStack(alignment: .top, spacing: 5) {
                            Text("\(index + 1).")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(DS.Colors.textTertiary)
                            Text(claim)
                                .font(.system(size: 10, weight: .regular))
                                .foregroundColor(DS.Colors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.surface1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
            }
        }
    }

    @ViewBuilder
    private func userVoiceProfileCard(emerald: Color, coral: Color) -> some View {
        let allies = companionManager.enrolledAllyVoiceprints
        let hasPrimary = allies.contains(where: \.isPrimaryUser)
        let hasWife = allies.contains(where: {
            $0.name.compare("Wife", options: .caseInsensitive) == .orderedSame
        })
        let canAddMore = allies.count < SpeakerVoiceTracker.maxEnrolledAllies

        VStack(alignment: .leading, spacing: 6) {
            if companionManager.isEnrollingUserVoice {
                let enrollingName = companionManager.enrollingVoiceName
                let prompts = SpeakerVoiceTracker.enrollmentPrompts(
                    for: enrollingName,
                    isPrimaryUser: companionManager.enrollingIsPrimaryUser
                )
                let total = max(1, prompts.count)
                let step = companionManager.voiceEnrollmentStep
                let currentIndex = min(max(0, step), max(0, prompts.count - 1))
                let promptText = prompts.isEmpty ? "" : prompts[currentIndex]
                let clampedLevel = min(max(companionManager.voiceEnrollmentAudioLevel, 0.04), 1.0)

                HStack(spacing: 6) {
                    Circle()
                        .fill(emerald)
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: emerald.opacity(0.65), radius: 3)

                    Text("Training \(enrollingName) · Phrase \(min(step + 1, total)) of \(total)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)

                    Spacer()

                    Button("Cancel") {
                        companionManager.cancelUserVoiceEnrollment()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(coral)
                    .pointerCursor()
                    .accessibilityLabel("Cancel voice training")
                }

                if !promptText.isEmpty {
                    Text("“\(promptText)”")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                .fill(DS.Colors.surface2)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                .stroke(emerald.opacity(0.35), lineWidth: 0.7)
                        )
                }

                // Compact animated audio-level meter bar
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(DS.Colors.surface2)
                        Capsule(style: .continuous)
                            .fill(emerald)
                            .frame(width: max(6, proxy.size.width * clampedLevel))
                            .animation(.linear(duration: 0.08), value: clampedLevel)
                    }
                }
                .frame(height: 5)
                .accessibilityHidden(true)

                if let status = companionManager.voiceEnrollmentStatus, !status.isEmpty {
                    Text(status)
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                // Header
                HStack(spacing: 6) {
                    Image(systemName: "person.2.wave.2")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(emerald)

                    Text("Our Side Voices (You + Wife / Allies)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if !allies.isEmpty {
                        Text("\(allies.count)/\(SpeakerVoiceTracker.maxEnrolledAllies)")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(emerald)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(emerald.opacity(0.14))
                            )
                    } else if let modelName = companionManager.neuralSpeakerIDModelName {
                        Text(modelName)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(emerald)
                    }
                }

                // Compact rows for each enrolled Our Side voice
                if !allies.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(allies) { ally in
                            let engineTag = ally.profile.hasNeuralEmbedding ? "Neural" : "Acoustic"
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(emerald)

                                Text(ally.name)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(DS.Colors.textPrimary)
                                    .lineLimit(1)

                                Text(engineTag)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(ally.profile.hasNeuralEmbedding ? emerald : DS.Colors.textTertiary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(ally.profile.hasNeuralEmbedding ? emerald.opacity(0.14) : DS.Colors.surface2)
                                    )

                                Spacer(minLength: 4)

                                Button("Retrain") {
                                    isAddingCustomAllyVoice = false
                                    companionManager.startAllyVoiceEnrollment(
                                        name: ally.name,
                                        isPrimaryUser: ally.isPrimaryUser,
                                        replacingID: ally.id
                                    )
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(DS.Colors.blue400)
                                .pointerCursor()
                                .accessibilityLabel("Retrain \(ally.name) voice")

                                Button {
                                    companionManager.removeEnrolledAllyVoiceprint(id: ally.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundColor(DS.Colors.textTertiary)
                                        .frame(width: 16, height: 16)
                                        .background(Circle().fill(DS.Colors.surface2))
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .pointerCursor()
                                .help("Remove \(ally.name) voice")
                                .accessibilityLabel("Remove \(ally.name) voice")
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4.5)
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                    .fill(DS.Colors.surface2.opacity(0.75))
                            )
                        }
                    }
                }

                // Prominent primary enrollment button when "Me" is not enrolled yet
                if !hasPrimary {
                    Button(action: {
                        isAddingCustomAllyVoice = false
                        companionManager.startUserVoiceEnrollment()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "person.wave.2")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(emerald)

                            Text("Train My Voice (3 phrases)")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(DS.Colors.textPrimary)

                            Spacer()

                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(DS.Colors.textTertiary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                .fill(DS.Colors.surface2)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                .stroke(emerald.opacity(0.32), lineWidth: 0.7)
                        )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .accessibilityLabel("Train my voice with 3 short phrases")
                }

                // Quick ally enrollment row ("+ Train Wife" / "+ Add Other" / "+ Add Ally Voice")
                if canAddMore {
                    HStack(spacing: 6) {
                        if !hasWife {
                            Button {
                                isAddingCustomAllyVoice = false
                                companionManager.startAllyVoiceEnrollment(
                                    name: "Wife",
                                    isPrimaryUser: false
                                )
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 9, weight: .bold))
                                    Text("Train Wife")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundColor(emerald)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                        .fill(emerald.opacity(0.12))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                                .stroke(emerald.opacity(0.32), lineWidth: 0.7)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .accessibilityLabel("Train Wife voice with 3 short phrases")
                        }

                        Button {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                isAddingCustomAllyVoice.toggle()
                                if !isAddingCustomAllyVoice {
                                    customAllyVoiceName = ""
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isAddingCustomAllyVoice ? "chevron.up" : "plus")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(!hasWife ? "Add Other" : "Add Ally Voice")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundColor(DS.Colors.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                    .fill(DS.Colors.surface2)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.6)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .accessibilityLabel(!hasWife ? "Add another ally voice" : "Add ally voice")

                        Spacer(minLength: 0)
                    }

                    if isAddingCustomAllyVoice {
                        let trimmedCustom = customAllyVoiceName.trimmingCharacters(in: .whitespacesAndNewlines)
                        HStack(spacing: 6) {
                            TextField("Name, e.g. Partner", text: $customAllyVoiceName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 10.5))
                                .foregroundColor(DS.Colors.textPrimary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                        .fill(DS.Colors.surface2)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                        .stroke(emerald.opacity(0.32), lineWidth: 0.7)
                                )
                                .onSubmit {
                                    guard !trimmedCustom.isEmpty else { return }
                                    let targetName = trimmedCustom
                                    customAllyVoiceName = ""
                                    isAddingCustomAllyVoice = false
                                    companionManager.startAllyVoiceEnrollment(
                                        name: targetName,
                                        isPrimaryUser: false
                                    )
                                }

                            Button("Train") {
                                guard !trimmedCustom.isEmpty else { return }
                                let targetName = trimmedCustom
                                customAllyVoiceName = ""
                                isAddingCustomAllyVoice = false
                                companionManager.startAllyVoiceEnrollment(
                                    name: targetName,
                                    isPrimaryUser: false
                                )
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(trimmedCustom.isEmpty ? DS.Colors.textTertiary : .white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                    .fill(trimmedCustom.isEmpty ? DS.Colors.surface2 : emerald.opacity(0.85))
                            )
                            .disabled(trimmedCustom.isEmpty)
                            .pointerCursor()
                            .accessibilityLabel("Start training custom ally voice")
                        }
                    }
                }

                Text("All trained voices are protected as Our Side (0 LLM calls) in rooms & Zoom/Meet calls.")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                if !companionManager.isNeuralSpeakerIDInstalled {
                    Text("Acoustic fallback mode · For neural ID: ./scripts/fetch-bengali-voice.sh --speaker-id-only")
                        .font(.system(size: 9.2, weight: .regular))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !allies.isEmpty && !companionManager.hasTrainedNeuralVoiceprint {
                    Text("Neural Speaker ID (\(companionManager.neuralSpeakerIDModelName ?? "CAM++ Neural")) is installed — tap Retrain to upgrade.")
                        .font(.system(size: 9.2, weight: .regular))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let status = companionManager.voiceEnrollmentStatus, !status.isEmpty {
                    Text(status)
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                .stroke(
                    companionManager.isEnrollingUserVoice ? emerald.opacity(0.42) : DS.Colors.borderSubtle,
                    lineWidth: companionManager.isEnrollingUserVoice ? 0.8 : 0.5
                )
        )
    }

    private func voiceEngineStatusRow(label: String, detail: String, isReady: Bool) -> some View {
        let dotColor = isReady ? DS.Colors.success : DS.Colors.warning
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 3 }
            Text("\(label):")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: true, vertical: false)
            Text(detail)
                .font(.system(size: 10, weight: .regular))
                .foregroundColor(isReady ? DS.Colors.textSecondary : DS.Colors.warningText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(detail)
    }

    // MARK: - Drive Mode

    private var driveBackend: InferenceBackend {
        _ = (driveSelectionRevision, companionManager.selectionRevision)
        guard UserDefaults.standard.string(forKey: ModelPreferences.driveBackendKey) != nil else {
            return companionManager.activeBackend
        }
        return InferenceBackend(rawValue: driveBackendRaw) ?? companionManager.activeBackend
    }

    private var selectedDriveProfile: ModelProfile? {
        _ = driveSelectionRevision
        guard let profileID = ModelPreferences.selectedDriveProfileID(backend: driveBackend) else { return nil }
        return companionManager.customProfiles.first { $0.id == profileID && $0.backend == driveBackend }
    }

    private var effectiveDriveModelIdentifier: String {
        _ = (driveSelectionRevision, companionManager.selectionRevision)
        if let profile = selectedDriveProfile {
            return profile.id
        }
        return companionManager.resolvedDriveModelId(backend: driveBackend, profile: nil)
    }

    private var effectiveDriveDisplayLabel: String {
        _ = driveSelectionRevision
        if let profile = selectedDriveProfile {
            let grounderSuffix = LocalModels.isDedicatedGroundingModel(profile.baseModelId) ? " · Grounder" : ""
            return "\(profile.name) (profile)\(grounderSuffix)"
        }
        let id = effectiveDriveModelIdentifier
        if id.isEmpty {
            return "Select model"
        }
        let grounderSuffix = LocalModels.isDedicatedGroundingModel(id) ? " · Grounder" : ""
        if let descriptor = companionManager.providerCatalog.status(for: driveBackend)?.models.first(where: { $0.id == id || $0.name == id }) {
            return "\(descriptor.name)\(grounderSuffix)"
        }
        return "\(id)\(grounderSuffix)"
    }

    private var driveVisionModelDescriptors: [InferenceModelDescriptor] {
        companionManager.providerCatalog.models(for: driveBackend, role: .vision)
    }

    private var driveTextOnlyModelDescriptors: [InferenceModelDescriptor] {
        companionManager.providerCatalog.models(for: driveBackend).filter { !$0.supportsVision }
    }

    private var driveProfiles: [ModelProfile] {
        companionManager.customProfiles.filter { $0.backend == driveBackend }
    }

    private var currentDriveExecutionMode: DriveExecutionMode? {
        _ = driveSelectionRevision
        let backend = driveBackend
        let axGranted = companionManager.hasAccessibilityPermission
        if let profile = selectedDriveProfile {
            return DriveModelGuard.executionMode(
                model: profile.baseModelId,
                backend: backend,
                profile: profile,
                isVisionCapable: profile.supportsVision,
                accessibilityAvailable: axGranted
            )
        }
        let modelId = effectiveDriveModelIdentifier
        let isVision = companionManager.providerCatalog.status(for: backend)?
            .models
            .first(where: { $0.id == modelId || $0.name == modelId })?
            .supportsVision ?? false
        return DriveModelGuard.executionMode(
            model: modelId,
            backend: backend,
            profile: nil,
            isVisionCapable: isVision,
            accessibilityAvailable: axGranted
        )
    }

    private var currentDriveRefusalReason: String? {
        _ = driveSelectionRevision
        guard currentDriveExecutionMode == nil else { return nil }
        let hasModels = !(companionManager.providerCatalog.status(for: driveBackend)?.models.isEmpty ?? true)
            || !driveProfiles.isEmpty
        return DriveModelGuard.computerUseRefusalReason(
            for: driveBackend,
            hasModels: hasModels,
            accessibilityAvailable: companionManager.hasAccessibilityPermission
        )
    }

    private var drivingStatusRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(driveDryRun ? DS.Colors.hudAmber : DS.Colors.blue400)
                .frame(width: 7, height: 7)

            Text("Clicky is driving")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)

            if driveDryRun {
                dryRunBadgePill
            }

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
                .fill(driveDryRun ? DS.Colors.hudAmber.opacity(0.08) : Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(driveDryRun ? DS.Colors.hudAmber.opacity(0.38) : DS.Colors.borderSubtle, lineWidth: 0.6)
        )
    }

    private var interlockSensitivity: InterlockSensitivity {
        InterlockSensitivity(rawValue: interlockSensitivityRaw) ?? .standard
    }

    private var appSkillsDirectoryURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("LocalClicky/app-skills", isDirectory: true)
    }

    private func refreshCustomAppSkillCount() {
        guard let dir = appSkillsDirectoryURL else {
            customAppSkillCount = 0
            return
        }
        customAppSkillCount = AppSkillRegistry.loadUserSkills(from: dir).count
    }

    private func openAppSkillsFolder() {
        guard let dir = appSkillsDirectoryURL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        refreshCustomAppSkillCount()
        NSWorkspace.shared.open(dir)
    }

    private var driveModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Say \"do this for me\" or \"open Safari and …\"")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("Talk & Live")
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundColor(DS.Colors.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(DS.Colors.surface2)
                    )
                    .overlay(
                        Capsule()
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                    )
            }

            // Drive backend picker
            HStack {
                Text("Drive backend")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(InferenceBackend.allCases, id: \.self) { backend in
                        Button(action: {
                            driveBackendRaw = backend.rawValue
                            driveSelectionRevision += 1
                            if companionManager.providerCatalog.status(for: backend)?.ready != true {
                                companionManager.refreshProviders()
                            }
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
                .frame(maxWidth: 195, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 2)

            // Drive model picker
            HStack {
                Text("Drive model")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    if driveVisionModelDescriptors.isEmpty && driveTextOnlyModelDescriptors.isEmpty && driveProfiles.isEmpty {
                        Text("No models available on \(driveBackend.displayName)")
                    } else {
                        ForEach(driveVisionModelDescriptors) { model in
                            Button(action: {
                                ModelPreferences.setSelectedDriveProfileID(nil, backend: driveBackend)
                                ModelPreferences.setSelectedDriveModel(model.id, for: driveBackend)
                                driveSelectionRevision += 1
                            }) {
                                let grounderSuffix = LocalModels.isDedicatedGroundingModel(model.id) ? " · Grounder" : ""
                                let label = "\(model.name)  ·  Vision + AX\(grounderSuffix)"
                                if effectiveDriveModelIdentifier == model.id && selectedDriveProfile == nil {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                        if !driveVisionModelDescriptors.isEmpty && !driveTextOnlyModelDescriptors.isEmpty {
                            Divider()
                        }
                        ForEach(driveTextOnlyModelDescriptors) { model in
                            Button(action: {
                                ModelPreferences.setSelectedDriveProfileID(nil, backend: driveBackend)
                                ModelPreferences.setSelectedDriveModel(model.id, for: driveBackend)
                                driveSelectionRevision += 1
                            }) {
                                let grounderSuffix = LocalModels.isDedicatedGroundingModel(model.id) ? " · Grounder" : ""
                                let label = "\(model.name)  ·  AX-Only · No Screenshot\(grounderSuffix)"
                                if effectiveDriveModelIdentifier == model.id && selectedDriveProfile == nil {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                        driveProfileMenuSection(for: driveBackend)
                    }
                } label: {
                    MenuChip(text: effectiveDriveDisplayLabel)
                }
                .accessibilityLabel("Drive model")
                .accessibilityValue(effectiveDriveDisplayLabel)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 195, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 2)

            if let refusalReason = currentDriveRefusalReason {
                Text(refusalReason)
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(DS.Colors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if currentDriveExecutionMode == .accessibilityOnly {
                HStack(spacing: 5) {
                    Image(systemName: "accessibility")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(DS.Colors.blue400)
                    Text("AX-only Computer Use (no screenshots)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(Color.white.opacity(0.06))
                )
                .overlay(
                    Capsule().stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                )
            }

            HStack {
                Text("Card timeout")
                    .font(.system(size: 12.5, weight: .medium))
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
                .frame(maxWidth: 195, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 2)

            HStack {
                Text("Speak each step")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Toggle("", isOn: $driveSpeakEachStep)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .tint(DS.Colors.accent)
                    .accessibilityLabel("Speak each step")
            }
            .padding(.vertical, 2)

            HStack {
                Text("Takeover sensitivity")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Spacer()

                Menu {
                    ForEach(InterlockSensitivity.allCases, id: \.self) { level in
                        Button(action: { interlockSensitivityRaw = level.rawValue }) {
                            if level == interlockSensitivity {
                                Label(level.displayName, systemImage: "checkmark")
                            } else {
                                Text(level.displayName)
                            }
                        }
                    }
                } label: {
                    MenuChip(text: interlockSensitivity.displayName)
                }
                .accessibilityLabel("Takeover sensitivity")
                .accessibilityValue(interlockSensitivity.displayName)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 195, alignment: .trailing)
                .pointerCursor()
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Dry-run (plan only)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Spacer()

                    Toggle("", isOn: $driveDryRun)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .tint(driveDryRun ? DS.Colors.hudAmber : DS.Colors.accent)
                        .accessibilityLabel("Dry-run (plan only)")
                }

                Text("Plans and previews steps without clicking or typing.")
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundColor(driveDryRun ? DS.Colors.hudAmber : DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)

            // Compact 1-line App Skills inventory + Finder shortcut
            HStack(spacing: 6) {
                Text("App Skills")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)

                Text("\(AppSkillRegistry.builtInSkills.count) built-in · \(customAppSkillCount) custom")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button(action: openAppSkillsFolder) {
                    Text("Open Folder")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(DS.Colors.blue400)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Open ~/Library/Application Support/LocalClicky/app-skills in Finder")
                .accessibilityLabel("Open App Skills folder in Finder")
            }
            .padding(.top, 2)

            let trustedEntries = trustedDriveEntries
            if !trustedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("Trusted apps")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(DS.Colors.textSecondary)

                        Spacer(minLength: 4)

                        if trustedEntries.count > 1 {
                            Button(action: {
                                var policy = ModelPreferences.driveTrustPolicy
                                policy.clear()
                                ModelPreferences.driveTrustPolicy = policy
                                driveTrustRevision += 1
                            }) {
                                Text("Clear all")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(DS.Colors.textTertiary)
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .accessibilityLabel("Clear all trusted apps")
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(trustedEntries) { entry in
                                HStack(spacing: 4) {
                                    Image(systemName: entry.isHost ? "globe" : "checkmark.shield")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundColor(DS.Colors.success)
                                    Text(entry.displayName)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(DS.Colors.textPrimary)
                                        .lineLimit(1)
                                    Button(action: {
                                        var policy = ModelPreferences.driveTrustPolicy
                                        if entry.isHost {
                                            policy.revoke(host: entry.rawKey)
                                        } else {
                                            policy.revoke(bundleID: entry.rawKey)
                                        }
                                        ModelPreferences.driveTrustPolicy = policy
                                        driveTrustRevision += 1
                                    }) {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundColor(DS.Colors.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .pointerCursor()
                                    .help("Revoke trust for \(entry.displayName)")
                                    .accessibilityLabel("Revoke trust for \(entry.displayName)")
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(DS.Colors.surface2)
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.6)
                                )
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .onAppear {
            driveTrustRevision += 1
        }
        .onChange(of: companionManager.isDriving) { _, _ in
            driveTrustRevision += 1
        }
    }

    private struct TrustedDriveEntry: Identifiable {
        let id: String
        let displayName: String
        let rawKey: String
        let isHost: Bool
    }

    private var trustedDriveEntries: [TrustedDriveEntry] {
        _ = driveTrustRevision
        let policy = ModelPreferences.driveTrustPolicy
        guard !policy.isEmpty else { return [] }
        let bundleEntries = policy.trustedBundleIDs.sorted().map { bundleID in
            let appName = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?
                .deletingPathExtension()
                .lastPathComponent
                ?? bundleID.split(separator: ".").last.map(String.init)
                ?? bundleID
            return TrustedDriveEntry(
                id: "bundle:\(bundleID)",
                displayName: appName,
                rawKey: bundleID,
                isHost: false
            )
        }
        let hostEntries = policy.trustedHosts.sorted().map { host in
            TrustedDriveEntry(
                id: "host:\(host)",
                displayName: host,
                rawKey: host,
                isHost: true
            )
        }
        return bundleEntries + hostEntries
    }

    @ViewBuilder
    private func driveProfileMenuSection(for backend: InferenceBackend) -> some View {
        if !driveProfiles.isEmpty {
            Divider()
            ForEach(driveProfiles) { profile in
                Button(action: {
                    ModelPreferences.setSelectedDriveProfileID(profile.id, backend: backend)
                    driveSelectionRevision += 1
                }) {
                    let modeTag = profile.supportsVision ? "Vision + AX" : "AX-Only · No Screenshot"
                    let grounderSuffix = LocalModels.isDedicatedGroundingModel(profile.baseModelId) ? " · Grounder" : ""
                    let label = "\(profile.name) (profile)  ·  \(modeTag)\(grounderSuffix)"
                    if selectedDriveProfile?.id == profile.id {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        }
    }

    // MARK: - Role Engine & Model Picker Helpers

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

    private func perRoleEngineAndModelRow(
        title: String,
        role: ModelRole,
        defaultBackend: InferenceBackend
    ) -> some View {
        _ = (selectionRevision, companionManager.selectionRevision)
        let overrideBackend = companionManager.roleBackendOverride(for: role)
        let effectiveBackend = overrideBackend ?? defaultBackend
        let discovered = companionManager.providerCatalog.models(for: effectiveBackend, role: role)
        let matchingProfiles = companionManager.customProfiles.filter {
            $0.backend == effectiveBackend && $0.roles.contains(role)
        }
        let textFallbackModels = (role == .vision || role == .grounding)
            ? companionManager.providerCatalog.models(for: effectiveBackend, role: .chat)
            : []
        let isTextOnlyRoleMode = (role == .vision || role == .grounding)
            && discovered.isEmpty
            && matchingProfiles.isEmpty
            && !textFallbackModels.isEmpty
        let isBackendReady = companionManager.providerCatalog.status(for: effectiveBackend)?.ready ?? false
        let autoTextModeLabel = role == .grounding ? "AX + On-device OCR" : "On-device OCR + Page AX"
        let currentIdentifier = companionManager.selectedIdentifier(for: role, backend: effectiveBackend)
        let selectedTextFallbackModel: InferenceModelDescriptor? = {
            guard isTextOnlyRoleMode, let currentIdentifier, !currentIdentifier.isEmpty else { return nil }
            return textFallbackModels.first { $0.id == currentIdentifier || $0.name == currentIdentifier }
        }()
        let currentLabel: String = {
            if isTextOnlyRoleMode {
                if let selectedTextFallbackModel {
                    let badge = role == .grounding ? "AX+OCR" : "OCR+AX"
                    return "\(displayLabel(forIdentifier: selectedTextFallbackModel.id, backend: effectiveBackend)) · \(badge)"
                }
                return autoTextModeLabel
            }
            if let currentIdentifier, !currentIdentifier.isEmpty {
                let baseLabel = displayLabel(forIdentifier: currentIdentifier, backend: effectiveBackend)
                if role == .grounding {
                    let underlyingId: String = {
                        if ModelPreferences.isProfileIdentifier(currentIdentifier),
                           let profile = companionManager.customProfiles.first(where: { $0.id == currentIdentifier && $0.backend == effectiveBackend }) {
                            return profile.baseModelId
                        }
                        return currentIdentifier
                    }()
                    if LocalModels.isDedicatedGroundingModel(underlyingId) {
                        return "\(baseLabel) · Grounder"
                    }
                }
                return baseLabel
            }
            if discovered.isEmpty && matchingProfiles.isEmpty {
                if role == .vision || role == .grounding {
                    return isBackendReady ? autoTextModeLabel : "None"
                }
            }
            return "None"
        }()

        return HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .frame(width: 52, alignment: .leading)

            Spacer(minLength: 2)

            Menu {
                Button(action: {
                    companionManager.setRoleBackend(nil, for: role)
                    selectionRevision += 1
                }) {
                    if overrideBackend == nil {
                        Label("Follow Default (\(defaultBackend.shortName))", systemImage: "checkmark")
                    } else {
                        Text("Follow Default (\(defaultBackend.shortName))")
                    }
                }
                Divider()
                ForEach(InferenceBackend.allCases, id: \.self) { backend in
                    Button(action: {
                        companionManager.setRoleBackend(backend == defaultBackend && overrideBackend == nil ? nil : backend, for: role)
                        selectionRevision += 1
                    }) {
                        if overrideBackend == backend {
                            Label(backend.displayName, systemImage: "checkmark")
                        } else {
                            Text(backend.displayName)
                        }
                    }
                }
            } label: {
                EnginePillChip(
                    text: effectiveBackend.shortName,
                    isOverridden: overrideBackend != nil
                )
            }
            .accessibilityLabel("\(title) engine")
            .accessibilityValue(effectiveBackend.displayName)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: true, vertical: false)
            .pointerCursor()

            Menu {
                if !discovered.isEmpty || !matchingProfiles.isEmpty {
                    ForEach(discovered) { model in
                        Button(action: {
                            companionManager.setSelection(model.id, for: role, backend: effectiveBackend)
                            selectionRevision += 1
                        }) {
                            let label = (role == .grounding && LocalModels.isDedicatedGroundingModel(model.id))
                                ? "\(model.name) · Grounder"
                                : model.name
                            if model.id == currentIdentifier {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                    if !matchingProfiles.isEmpty {
                        Divider()
                        ForEach(matchingProfiles) { profile in
                            Button(action: {
                                companionManager.setSelection(profile.id, for: role, backend: effectiveBackend)
                                selectionRevision += 1
                            }) {
                                let grounderSuffix = (role == .grounding && LocalModels.isDedicatedGroundingModel(profile.baseModelId))
                                    ? " · Grounder"
                                    : ""
                                let label = "\(profile.name) (profile)\(grounderSuffix)"
                                if profile.id == currentIdentifier {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                    }
                } else if isTextOnlyRoleMode {
                    let isAutoSelected = selectedTextFallbackModel == nil
                    Button(action: {
                        companionManager.clearSelection(for: role, backend: effectiveBackend)
                        selectionRevision += 1
                    }) {
                        let label = "Auto (\(autoTextModeLabel))"
                        if isAutoSelected {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                    Divider()
                    ForEach(textFallbackModels) { model in
                        Button(action: {
                            companionManager.setSelection(model.id, for: role, backend: effectiveBackend)
                            selectionRevision += 1
                        }) {
                            let badge = role == .grounding ? "AX + OCR" : "OCR + AX"
                            let label = "\(model.name) · \(badge)"
                            if selectedTextFallbackModel?.id == model.id {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } else {
                    Text("No models loaded on \(effectiveBackend.displayName)")
                }
            } label: {
                MenuChip(text: currentLabel)
            }
            .accessibilityLabel("\(title) model")
            .accessibilityValue(currentLabel)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: 174, alignment: .trailing)
            .pointerCursor()
        }
        .padding(.vertical, 2)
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

                if let diag = companionManager.lastPointingDiagnostic {
                    Divider()
                        .background(DS.Colors.borderSubtle)

                    Text("LAST POINTING")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundColor(DS.Colors.textTertiary)

                    lastPointingBlock(diag)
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
            HStack {
                Text("Diagnostics & Performance")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(DS.Colors.textSecondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isDiagnosticsExpanded.toggle()
                }
            }
            .pointerCursor()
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

    private func lastPointingBlock(_ diag: LastPointingDiagnostic) -> some View {
        let dotColor = diag.succeeded ? DS.Colors.success : DS.Colors.destructiveText
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)

                Text(diag.modelId)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Text(diag.snapKind)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(DS.Colors.textSecondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(DS.Colors.surface2)
                    )
            }

            diagnosticRow("Tag", value: diag.rawTagExcerpt)
            diagnosticRow("Model -> Snap", value: pointingCoordinateSummary(diag))
            diagnosticRow("Display", value: diag.displaySummary)
            if let label = diag.matchedLabel, !label.isEmpty {
                diagnosticRow("Target", value: label)
            }
        }
    }

    private func pointingCoordinateSummary(_ diag: LastPointingDiagnostic) -> String {
        guard let modelPoint = diag.modelPointPx, let snappedPoint = diag.snappedPointPx else {
            return "none"
        }
        return "(\(Int(modelPoint.x.rounded())), \(Int(modelPoint.y.rounded()))) -> (\(Int(snappedPoint.x.rounded())), \(Int(snappedPoint.y.rounded()))) px"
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
        if companionManager.liveActivityStatus?.isNetworkCall == true {
            return Color(red: 0.98, green: 0.72, blue: 0.24)
        }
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
            if companionManager.isLiveCompanionActive {
                return "Live"
            }
            if companionManager.isAdvocateActive {
                return companionManager.advocateBrief.mode == .answerCue ? "Answer Cue" : "Advocate"
            }
            return "Active"
        case .listening:
            return "Listening"
        case .processing:
            return companionManager.liveActivityStatus?.shortText ?? "Processing"
        case .responding:
            return "Responding"
        }
    }
}

/// Compact engine selector pill for per-role mixed-backend routing.
private struct EnginePillChip: View {
    let text: String
    let isOverridden: Bool

    var body: some View {
        HStack(spacing: 3) {
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(isOverridden ? DS.Colors.blue400 : DS.Colors.textSecondary)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 7, weight: .semibold))
                .foregroundColor(isOverridden ? DS.Colors.blue400 : DS.Colors.textTertiary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(isOverridden ? DS.Colors.blue500.opacity(0.16) : Color.white.opacity(0.06))
        )
        .overlay(
            Capsule()
                .stroke(isOverridden ? DS.Colors.blue400.opacity(0.45) : DS.Colors.borderSubtle, lineWidth: 0.5)
        )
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
