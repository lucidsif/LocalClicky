//
//  ModelCreatorSheet.swift
//  LocalClicky
//
//  Sheet for creating and managing LocalClicky Role Profiles across
//  Studio Broker, T3 Pi, and T3 Maple.
//

import ClickyChromeKit
import LocalBrainKit
import SwiftUI

struct ModelCreatorSheet: View {
    @ObservedObject var companionManager: CompanionManager
    let onDismiss: () -> Void

    @State private var selectedBackend: InferenceBackend
    @State private var nameText: String = ""
    @State private var selectedBaseModelId: String = ""
    @State private var manualBaseModelText: String = ""
    @State private var useManualBaseModel: Bool = false
    @State private var manualSupportsVision: Bool = false

    @State private var includeChatRole: Bool = true
    @State private var includeVisionRole: Bool = false
    @State private var includeGroundingRole: Bool = false
    @State private var includeDriveRole: Bool = false
    @State private var thinkingLevel: ThinkingLevel = .off
    @State private var maxScreenshotEdge: Int = ModelPreferences.defaultMaxScreenshotEdge
    @State private var systemPrompt: String = ""

    @State private var errorMessage: String?

    private let edgeChoices: [Int] = [0, 1280, 1440, 1600]

    init(
        companionManager: CompanionManager,
        initialBackend: InferenceBackend? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.companionManager = companionManager
        self.onDismiss = onDismiss
        _selectedBackend = State(initialValue: initialBackend ?? companionManager.activeBackend)
    }

    private var discoveredBaseModels: [InferenceModelDescriptor] {
        companionManager.providerCatalog.status(for: selectedBackend)?.models ?? []
    }

    private var effectiveBaseModelId: String {
        if useManualBaseModel || discoveredBaseModels.isEmpty {
            return manualBaseModelText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return selectedBaseModelId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedBaseDescriptor: InferenceModelDescriptor? {
        let target = effectiveBaseModelId
        guard !target.isEmpty else { return nil }
        return discoveredBaseModels.first { $0.id == target || $0.name == target }
    }

    private var baseModelSupportsVision: Bool {
        selectedBaseDescriptor?.supportsVision ?? manualSupportsVision
    }

    private var trimmedName: String {
        nameText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedRoles: [ModelRole] {
        var roles: [ModelRole] = []
        if includeChatRole { roles.append(.chat) }
        if includeVisionRole && baseModelSupportsVision { roles.append(.vision) }
        if includeGroundingRole && baseModelSupportsVision { roles.append(.grounding) }
        return roles
    }

    private var inlineNameValidationError: String? {
        guard !nameText.isEmpty else { return nil }
        if trimmedName.isEmpty {
            return "Name cannot be blank."
        }
        return nil
    }

    private var canSubmit: Bool {
        !trimmedName.isEmpty
            && inlineNameValidationError == nil
            && !effectiveBaseModelId.isEmpty
            && (!selectedRoles.isEmpty || includeDriveRole)
    }

    private var existingProfilesForBackend: [ModelProfile] {
        companionManager.customProfiles.filter { $0.backend == selectedBackend }
    }

    private var matchingExistingProfile: ModelProfile? {
        guard !trimmedName.isEmpty, inlineNameValidationError == nil else { return nil }
        let candidateSlug = ModelProfile.makeSlugId(from: trimmedName)
        let backendScopedSlug = ModelProfile.makeSlugId(from: trimmedName, backend: selectedBackend)
        return existingProfilesForBackend.first {
            $0.id == candidateSlug
                || $0.id == backendScopedSlug
                || $0.name.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar

            Divider()
                .background(DS.Colors.borderSubtle)

            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.md) {
                    engineSection
                    nameSection
                    baseModelSection
                    rolesSection
                    thinkingAndEdgeSection
                    systemPromptSection

                    if let errorMessage {
                        errorBanner(errorMessage)
                    }

                    if !existingProfilesForBackend.isEmpty {
                        savedProfilesSection
                    }
                }
                .padding(DS.Spacing.lg)
            }

            Divider()
                .background(DS.Colors.borderSubtle)

            footerBar
        }
        .frame(width: 440, height: 560)
        .background(DS.Colors.background)
        .environment(\.colorScheme, .dark)
        .onAppear {
            syncDefaultBaseModel()
        }
        .onChange(of: selectedBackend) { _, _ in
            errorMessage = nil
            syncDefaultBaseModel()
        }
        .onChange(of: baseModelSupportsVision) { _, supports in
            if !supports {
                includeVisionRole = false
                includeGroundingRole = false
            }
        }
        .onChange(of: includeVisionRole) { _, isVision in
            if (isVision || includeGroundingRole) && !includeChatRole {
                thinkingLevel = .off
            }
        }
        .onChange(of: includeGroundingRole) { _, isGrounding in
            if (isGrounding || includeVisionRole) && !includeChatRole {
                thinkingLevel = .off
            }
        }
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("New Model Profile")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Text("Save a role profile with prompt, thinking preset, and capture cap for \(selectedBackend.displayName).")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }

            Spacer()

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
    }

    private var footerBar: some View {
        HStack {
            Button("Cancel") {
                onDismiss()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(DS.Colors.textSecondary)
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(DS.Colors.surface2)
            )
            .pointerCursor()

            Spacer()

            Button(action: submit) {
                Text("Save Profile")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(DS.Colors.textOnAccent)
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .fill(canSubmit ? DS.Colors.accent : DS.Colors.disabledBackground)
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor(isEnabled: canSubmit)
            .disabled(!canSubmit)
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
        .background(DS.Colors.surface1)
    }

    // MARK: - Form Sections

    private var engineSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            sectionLabel("ENGINE")

            Picker("Engine", selection: $selectedBackend) {
                ForEach(InferenceBackend.allCases, id: \.self) { backend in
                    Text(backend.displayName).tag(backend)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack {
                sectionLabel("PROFILE NAME")
                Spacer()
                if !trimmedName.isEmpty {
                    Text(ModelProfile.makeSlugId(from: trimmedName))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(1)
                }
            }

            TextField("e.g. Fast Screen Helper", text: $nameText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .fill(DS.Colors.surface2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .stroke(inlineNameValidationError != nil ? DS.Colors.destructive : DS.Colors.borderSubtle, lineWidth: 0.8)
                )

            if let inlineNameValidationError {
                Text(inlineNameValidationError)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.destructiveText)
            } else if let existing = matchingExistingProfile {
                Text("A profile named “\(existing.name)” already exists for \(selectedBackend.displayName) — saving will replace it.")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var baseModelSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.sm) {
                sectionLabel("BASE MODEL")
                if baseModelSupportsVision && !effectiveBaseModelId.isEmpty {
                    visionBadge
                }
                Spacer()
                if !discoveredBaseModels.isEmpty {
                    Button(useManualBaseModel ? "Choose from list" : "Enter manually") {
                        useManualBaseModel.toggle()
                        if !useManualBaseModel && selectedBaseModelId.isEmpty {
                            selectedBaseModelId = discoveredBaseModels.first?.id ?? ""
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.blue400)
                    .pointerCursor()
                }
            }

            if discoveredBaseModels.isEmpty || useManualBaseModel {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    TextField("Enter model identifier", text: $manualBaseModelText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                .fill(DS.Colors.surface2)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                .stroke(DS.Colors.borderSubtle, lineWidth: 0.8)
                        )

                    if discoveredBaseModels.isEmpty {
                        Text("No models listed for \(selectedBackend.displayName) yet — enter a base model ID manually or refresh engines.")
                            .font(.system(size: 10))
                            .foregroundColor(DS.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if selectedBaseDescriptor == nil {
                        Toggle(isOn: $manualSupportsVision) {
                            Text("Base model accepts image inputs (vision)")
                                .font(.system(size: 11))
                                .foregroundColor(DS.Colors.textSecondary)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            } else {
                Menu {
                    ForEach(discoveredBaseModels) { model in
                        Button(action: { selectedBaseModelId = model.id }) {
                            let label = model.supportsVision ? "\(model.name) · Vision" : model.name
                            if model.id == selectedBaseModelId {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(selectedBaseDescriptor?.name ?? (selectedBaseModelId.isEmpty ? "Select base model" : selectedBaseModelId))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(DS.Colors.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .fill(DS.Colors.surface2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.8)
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .pointerCursor()
            }
        }
    }

    private var rolesSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            sectionLabel("ROLES")

            HStack(spacing: DS.Spacing.md) {
                roleToggle("Chat", isOn: $includeChatRole, disabled: false)
                roleToggle("Vision", isOn: $includeVisionRole, disabled: !baseModelSupportsVision)
                roleToggle("Pointing", isOn: $includeGroundingRole, disabled: !baseModelSupportsVision)
                roleToggle("Drive", isOn: $includeDriveRole, disabled: false)
            }
            .padding(DS.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.75)
            )

            if !baseModelSupportsVision {
                Text("Vision and Pointing require a vision-capable model. Chat and Drive (AX-only) remain available.")
                    .font(.system(size: 10))
                    .foregroundColor(DS.Colors.warningText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if selectedRoles.isEmpty && !includeDriveRole {
                Text("Select at least one role for this profile.")
                    .font(.system(size: 10))
                    .foregroundColor(DS.Colors.warningText)
            }

            if includeDriveRole {
                Text(
                    baseModelSupportsVision
                        ? "Will be selected as the Drive model for \(selectedBackend.shortName) (Vision + AX)."
                        : "Will be selected as the Drive model for \(selectedBackend.shortName) (AX-only, no screenshots)."
                )
                .font(.system(size: 10))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var thinkingAndEdgeSection: some View {
        HStack(spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                sectionLabel("THINKING LEVEL")
                Picker("Thinking Level", selection: $thinkingLevel) {
                    ForEach(ThinkingLevel.allCases, id: \.self) { level in
                        Text(level.rawValue.capitalized).tag(level)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                sectionLabel("MAX SCREENSHOT EDGE")
                Picker("Max Screenshot Edge", selection: $maxScreenshotEdge) {
                    ForEach(edgeChoices, id: \.self) { edge in
                        Text(edgeLabel(edge)).tag(edge)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var systemPromptSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            sectionLabel("SYSTEM PROMPT (OPTIONAL)")

            TextEditor(text: $systemPrompt)
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 82)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .fill(DS.Colors.surface2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 0.8)
                )
        }
    }

    private var savedProfilesSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            sectionLabel("SAVED PROFILES FOR \(selectedBackend.shortName.uppercased())")

            VStack(spacing: 6) {
                ForEach(existingProfilesForBackend) { profile in
                    HStack(spacing: DS.Spacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(profile.name)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(DS.Colors.textPrimary)
                                if profile.supportsVision {
                                    visionBadge
                                }
                            }
                            let isDriveSelected = ModelPreferences.selectedDriveProfileID(backend: profile.backend) == profile.id
                            let roleTags: [String] = {
                                var tags = profile.roles.map(\.rawValue)
                                if isDriveSelected || tags.isEmpty {
                                    tags.append("drive")
                                }
                                return tags
                            }()
                            Text("\(profile.baseModelId) · \(roleTags.joined(separator: ", "))")
                                .font(.system(size: 10))
                                .foregroundColor(DS.Colors.textTertiary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Button(action: {
                            companionManager.deleteCustomProfile(id: profile.id)
                        }) {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundColor(DS.Colors.destructiveText)
                                .padding(5)
                                .background(
                                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                        .fill(DS.Colors.destructive.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .help("Delete profile")
                        .accessibilityLabel("Delete \(profile.name) profile")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .fill(DS.Colors.surface1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                    )
                }
            }
        }
    }

    // MARK: - Helpers & Banners

    private var visionBadge: some View {
        Text("Vision")
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(DS.Colors.info)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(DS.Colors.blue500.opacity(0.18))
            )
    }

    private func roleToggle(_ title: String, isOn: Binding<Bool>, disabled: Bool) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(disabled ? DS.Colors.disabledText : DS.Colors.textSecondary)
        }
        .toggleStyle(.checkbox)
        .disabled(disabled)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundColor(DS.Colors.textTertiary)
    }

    private func edgeLabel(_ edge: Int) -> String {
        edge == 0 ? "Unscaled (0)" : "\(edge) px"
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: DS.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.destructiveText)
            Text(message)
                .font(.system(size: 11))
                .foregroundColor(DS.Colors.destructiveText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DS.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.destructive.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(DS.Colors.destructive.opacity(0.3), lineWidth: 0.75)
        )
    }

    private func syncDefaultBaseModel() {
        let models = discoveredBaseModels
        if let first = models.first {
            if !models.contains(where: { $0.id == selectedBaseModelId }) {
                selectedBaseModelId = first.id
            }
            useManualBaseModel = false
        } else {
            selectedBaseModelId = ""
            useManualBaseModel = true
        }
    }

    private func submit() {
        errorMessage = nil
        let name = trimmedName
        let baseModel = effectiveBaseModelId
        guard !name.isEmpty, !baseModel.isEmpty else { return }

        let roles = selectedRoles
        guard !roles.isEmpty || includeDriveRole else {
            errorMessage = "Select at least one role."
            return
        }

        let trimmedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let promptOrNil = trimmedPrompt.isEmpty ? nil : trimmedPrompt

        let profile = ModelProfile(
            name: name,
            backend: selectedBackend,
            provider: selectedBaseDescriptor?.provider,
            baseModelId: baseModel,
            roles: roles,
            thinkingLevel: thinkingLevel,
            systemPrompt: promptOrNil,
            maxScreenshotEdge: maxScreenshotEdge,
            supportsVision: baseModelSupportsVision
        )
        companionManager.saveCustomProfile(profile)
        if let storeError = companionManager.profileStoreError {
            errorMessage = storeError
        } else {
            if includeDriveRole {
                let backendSlug = ModelProfile.makeSlugId(from: name, backend: selectedBackend)
                let savedProfileID = companionManager.customProfiles.first(where: {
                    $0.backend == selectedBackend && ($0.id == profile.id || $0.id == backendSlug)
                })?.id ?? profile.id
                ModelPreferences.setSelectedDriveProfileID(savedProfileID, backend: selectedBackend)
            }
            onDismiss()
        }
    }
}
