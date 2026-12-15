//
//  TurnExecutionPlanner.swift
//  LocalBrainKit
//
//  Pure, backend-agnostic target resolution and prompt assembly shared across
//  Studio Broker, T3 Pi, and T3 Maple.
//

import CoreGraphics
import Foundation

/// Resolved target model and metadata for an inference turn on one backend.
public struct PlannedRoleTarget: Equatable, Sendable {
    public let backend: InferenceBackend
    public let modelId: String
    public let providerName: String?
    public let profile: ModelProfile?
    public let supportsVision: Bool

    public init(
        backend: InferenceBackend,
        modelId: String,
        providerName: String? = nil,
        profile: ModelProfile? = nil,
        supportsVision: Bool
    ) {
        self.backend = backend
        self.modelId = modelId
        self.providerName = providerName
        self.profile = profile
        self.supportsVision = supportsVision
    }
}

/// Decision when T3 Maple has no vision-capable model for a screen-routed turn.
public enum MapleNoVisionDecision: Equatable, Sendable {
    case answerAsText(showAppTextNotice: Bool)
    case refuse(message: String)
}

/// Pure target selection and same-backend vision fallback logic across all backends.
public enum TurnTargetPlanner {
    private static let minimumSubstantiveAXCharacters = 24

    public static func resolveStaticTarget(
        role: ModelRole,
        backend: InferenceBackend,
        status: ProviderStatus,
        catalog: ProviderCatalog,
        selectedModelId: String?,
        selectedProfile: ModelProfile?
    ) throws -> PlannedRoleTarget {
        let profile = selectedProfile.flatMap { $0.backend == backend ? $0 : nil }

        guard status.ready else {
            let reason = status.reason ?? "Provider is not ready"
            throw InferenceError.providerNotReady(backend, reason)
        }

        var effectiveCatalog = catalog
        effectiveCatalog.statuses[backend] = status

        let explicitId = profile?.baseModelId ?? selectedModelId
        let candidateDescriptor: InferenceModelDescriptor? = {
            if let explicitId, !explicitId.isEmpty {
                return status.models.first { $0.id == explicitId || $0.name == explicitId }
            }
            let roleMatches = effectiveCatalog.models(for: backend, role: role)
            if let preferred = SelectionContext.preferredModel(for: role, in: roleMatches, backend: backend) {
                return preferred
            }
            if let first = roleMatches.first { return first }
            if role == .grounding {
                let visionModels = effectiveCatalog.models(for: backend, role: .vision)
                return SelectionContext.preferredModel(for: .grounding, in: visionModels, backend: backend)
                    ?? visionModels.first
            }
            return status.models.first
        }()

        guard let modelId = (explicitId?.isEmpty == false ? explicitId : nil) ?? candidateDescriptor?.id ?? status.defaultModel,
              !modelId.isEmpty else {
            throw InferenceError.modelNotFound(backend, "no model available for \(role.displayName)")
        }

        let supportsVision = profile?.supportsVision ?? candidateDescriptor?.supportsVision ?? false
        return PlannedRoleTarget(
            backend: backend,
            modelId: modelId,
            providerName: profile?.provider ?? candidateDescriptor?.provider,
            profile: profile,
            supportsVision: supportsVision
        )
    }

    public static func resolveVisionAwareTarget(
        role: ModelRole,
        backend: InferenceBackend,
        requiresVision: Bool,
        status: ProviderStatus,
        catalog: ProviderCatalog,
        selectedModelId: String?,
        selectedProfile: ModelProfile?
    ) throws -> PlannedRoleTarget {
        let target = try resolveStaticTarget(
            role: role,
            backend: backend,
            status: status,
            catalog: catalog,
            selectedModelId: selectedModelId,
            selectedProfile: selectedProfile
        )
        if requiresVision {
            if let profile = target.profile, !profile.supportsVision {
                throw InferenceError.visionUnsupported("\(profile.name) does not support vision.")
            }
            if !target.supportsVision {
                var effectiveCatalog = catalog
                effectiveCatalog.statuses[backend] = status

                // Search strictly within the SAME backend before failing over.
                let sameBackendRoleVision = effectiveCatalog.models(for: backend, role: role).filter(\.supportsVision)
                let sameBackendAnyVision = effectiveCatalog.models(for: backend, role: .vision)
                let candidate = SelectionContext.preferredModel(for: role, in: sameBackendRoleVision, backend: backend)
                    ?? sameBackendRoleVision.first
                    ?? SelectionContext.preferredModel(for: role, in: sameBackendAnyVision, backend: backend)
                    ?? sameBackendAnyVision.first
                if let candidate {
                    return PlannedRoleTarget(
                        backend: backend,
                        modelId: candidate.id,
                        providerName: candidate.provider,
                        profile: nil,
                        supportsVision: true
                    )
                }
                throw InferenceError.visionUnsupported("\(target.modelId) on \(backend.displayName) does not support vision.")
            }
        }
        return target
    }

    public static func decideMapleNoVisionFallback(
        wantsGrounding: Bool,
        wantsSketch: Bool,
        hasUsableInk: Bool,
        hasSelectedText: Bool,
        inkAccessibilityBlock: String?
    ) -> MapleNoVisionDecision {
        decideNoVisionFallback(
            backend: .piMaple,
            wantsGrounding: wantsGrounding,
            wantsSketch: wantsSketch,
            hasUsableInk: hasUsableInk,
            hasSelectedText: hasSelectedText,
            inkOCRText: nil,
            inkAccessibilityBlock: inkAccessibilityBlock,
            screenOCRText: nil
        )
    }

    public static func decideNoVisionFallback(
        backend: InferenceBackend,
        wantsGrounding: Bool,
        wantsSketch: Bool,
        hasUsableInk: Bool,
        hasSelectedText: Bool,
        inkOCRText: String? = nil,
        inkAccessibilityBlock: String? = nil,
        screenOCRText: String? = nil,
        hasBrowserPage: Bool = false,
        hasTextGrounding: Bool = false
    ) -> MapleNoVisionDecision {
        let trimmedOCR = inkOCRText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasCircledOCR = trimmedOCR.filter { !$0.isWhitespace && !$0.isNewline }.count >= 2
        let trimmedAX = inkAccessibilityBlock?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasSubstantiveAXText = trimmedAX.count >= minimumSubstantiveAXCharacters
        let trimmedScreenOCR = screenOCRText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasScreenOCR = trimmedScreenOCR.filter { !$0.isWhitespace && !$0.isNewline }.count >= 2

        if !wantsGrounding && !wantsSketch && (!hasUsableInk || hasSelectedText || hasCircledOCR || hasSubstantiveAXText || hasScreenOCR || hasBrowserPage) {
            // Backend can answer the question directly from extracted/OCR/highlighted/webpage text:
            // never flash a contradictory "text-only" blue popup while speaking the answer.
            // Diagnostics still record `Ink→OCR` / `Ink→Text` / `Screen→OCR` / `Page`; the blue popup stays aligned with speech on `.refuse`.
            return .answerAsText(showAppTextNotice: false)
        }

        if wantsGrounding && !wantsSketch && hasTextGrounding {
            return .answerAsText(showAppTextNotice: false)
        }

        let message: String
        switch backend {
        case .piMaple:
            if wantsGrounding && !wantsSketch {
                message = "pi-maple lists all models as text-only, and i couldn't read on-screen controls or text via accessibility or ocr for pointing or drawing — add image input in pi-maple config or switch to a vision model."
            } else if wantsSketch {
                message = "pi-maple lists all models as text-only — add image input in pi-maple config for vision, or switch to studio for pointing or drawing."
            } else {
                message = "pi-maple lists all models as text-only, so i can't see what you circled — add image input in pi-maple config, highlight the text directly, or switch to studio."
            }
        case .studioBroker, .piT3:
            if wantsGrounding && !wantsSketch {
                message = "\(backend.displayName) has no vision model selected, and i couldn't read on-screen controls or text via accessibility or ocr for pointing or drawing — select a vision model."
            } else if wantsSketch {
                message = "\(backend.displayName) has no vision model selected — select a vision model for pointing or drawing."
            } else {
                message = "\(backend.displayName) has no vision model selected, so i can't see what you circled — select a vision model or highlight the text directly."
            }
        }
        return .refuse(message: message)
    }
}

/// Pure ink payload extracted from a user's screen gesture for prompt planning.
public struct TurnInkInput: Equatable, Sendable {
    public let markKind: InkMarkKind?
    public let markerColourName: String
    public let gestureSummary: String
    public let accessibilityBlock: String
    public let markedCropImageData: Data?
    public let cleanCropImageData: Data?
    public let ocrText: String
    public let contextOCRText: String

    public init(
        markKind: InkMarkKind? = nil,
        markerColourName: String,
        gestureSummary: String,
        accessibilityBlock: String,
        markedCropImageData: Data? = nil,
        cleanCropImageData: Data? = nil,
        ocrText: String = "",
        contextOCRText: String = ""
    ) {
        self.markKind = markKind
        self.markerColourName = markerColourName
        self.gestureSummary = gestureSummary
        self.accessibilityBlock = accessibilityBlock
        self.markedCropImageData = markedCropImageData
        self.cleanCropImageData = cleanCropImageData
        self.ocrText = ocrText
        self.contextOCRText = contextOCRText
    }
}

/// One prior user/assistant exchange passed to prompt assembly.
public struct TurnHistoryExchange: Equatable, Sendable {
    public let userTranscript: String
    public let assistantResponse: String

    public init(userTranscript: String, assistantResponse: String) {
        self.userTranscript = userTranscript
        self.assistantResponse = assistantResponse
    }
}

/// Complete, pure input specification for building a turn's chat messages and images.
public struct TurnPromptInput: Equatable, Sendable {
    public let transcript: String
    public let groundingTranscript: String
    public let wantsPointing: Bool
    public let performClick: Bool
    public let wantsDrawing: Bool
    public let wantsSketch: Bool
    public let wantsExtend: Bool
    public let pointThenDrawKind: PointDrawKind?
    public let inkPlan: InkTurnPlan?
    public let usableInk: TurnInkInput?
    public let selectedText: SelectedTextSnapshot?
    public let screenshotImageData: Data?
    public let screenshotWidthInPixels: Int
    public let screenshotHeightInPixels: Int
    public let modelId: String
    public let mapleTextOnlyFallbackFromScreen: Bool
    public let environmentContext: String
    public let customSystemPrompt: String?
    public let conversationHistory: [TurnHistoryExchange]
    public let keptSketchGroups: [[ShapeTag]]
    public let baseTurnLabel: String
    public let screenOCRText: String?
    public let screenAppName: String?
    public let browserPage: BrowserPageSnapshot?
    public let textGroundingBlock: String?
    public let responseLanguage: SpokenLanguage
    public let frontBundleID: String?
    public let pageHost: String?
    public let extraAppSkills: [AppSkillHint]

    public init(
        transcript: String,
        groundingTranscript: String? = nil,
        wantsPointing: Bool = false,
        performClick: Bool = false,
        wantsDrawing: Bool = false,
        wantsSketch: Bool = false,
        wantsExtend: Bool = false,
        pointThenDrawKind: PointDrawKind? = nil,
        inkPlan: InkTurnPlan? = nil,
        usableInk: TurnInkInput? = nil,
        selectedText: SelectedTextSnapshot? = nil,
        screenshotImageData: Data? = nil,
        screenshotWidthInPixels: Int = 0,
        screenshotHeightInPixels: Int = 0,
        modelId: String,
        mapleTextOnlyFallbackFromScreen: Bool = false,
        environmentContext: String = "",
        customSystemPrompt: String? = nil,
        conversationHistory: [TurnHistoryExchange] = [],
        keptSketchGroups: [[ShapeTag]] = [],
        baseTurnLabel: String = "Chat",
        screenOCRText: String? = nil,
        screenAppName: String? = nil,
        browserPage: BrowserPageSnapshot? = nil,
        textGroundingBlock: String? = nil,
        responseLanguage: SpokenLanguage = .english,
        frontBundleID: String? = nil,
        pageHost: String? = nil,
        extraAppSkills: [AppSkillHint] = []
    ) {
        self.transcript = transcript
        self.groundingTranscript = groundingTranscript ?? transcript
        self.wantsPointing = wantsPointing
        self.performClick = performClick
        self.wantsDrawing = wantsDrawing
        self.wantsSketch = wantsSketch
        self.wantsExtend = wantsExtend
        self.pointThenDrawKind = pointThenDrawKind
        self.inkPlan = inkPlan
        self.usableInk = usableInk
        self.selectedText = selectedText
        self.screenshotImageData = screenshotImageData
        self.screenshotWidthInPixels = screenshotWidthInPixels
        self.screenshotHeightInPixels = screenshotHeightInPixels
        self.modelId = modelId
        self.mapleTextOnlyFallbackFromScreen = mapleTextOnlyFallbackFromScreen
        self.environmentContext = environmentContext
        self.customSystemPrompt = customSystemPrompt
        self.conversationHistory = conversationHistory
        self.keptSketchGroups = keptSketchGroups
        self.baseTurnLabel = baseTurnLabel
        self.screenOCRText = screenOCRText
        self.screenAppName = screenAppName
        self.browserPage = browserPage
        self.textGroundingBlock = textGroundingBlock
        self.responseLanguage = responseLanguage
        self.frontBundleID = frontBundleID
        self.pageHost = pageHost
        self.extraAppSkills = extraAppSkills
    }
}

/// Output of `TurnPromptPlanner.build`, ready to send to any `InferenceProvider`.
public struct PlannedTurnPrompt: Equatable, Sendable {
    public let messages: [InferenceChatMessage]
    public let userImages: [Data]
    public let inkCloseUpAttached: Bool
    public let resolvedPointThenDrawKind: PointDrawKind?
    public let windowLineIncluded: Bool
    public let turnLabel: String

    public init(
        messages: [InferenceChatMessage],
        userImages: [Data],
        inkCloseUpAttached: Bool,
        resolvedPointThenDrawKind: PointDrawKind?,
        windowLineIncluded: Bool,
        turnLabel: String
    ) {
        self.messages = messages
        self.userImages = userImages
        self.inkCloseUpAttached = inkCloseUpAttached
        self.resolvedPointThenDrawKind = resolvedPointThenDrawKind
        self.windowLineIncluded = windowLineIncluded
        self.turnLabel = turnLabel
    }
}

/// Shared pure prompt and image builder for Studio Broker, T3 Pi, and T3 Maple.
public enum TurnPromptPlanner {
    public static func baseTurnLabel(
        wantsPointing: Bool,
        performClick: Bool,
        wantsDrawing: Bool,
        wantsSketch: Bool,
        wantsVisualStage: Bool = false,
        useScreen: Bool
    ) -> String {
        if performClick { return "Click" }
        if wantsPointing { return "Point" }
        if wantsVisualStage { return "Stage" }
        if wantsSketch { return "Sketch" }
        if wantsDrawing { return "Draw" }
        if useScreen { return "Screen" }
        return "Chat"
    }

    public static func build(_ input: TurnPromptInput) -> PlannedTurnPrompt {
        let wantsGrounding = input.wantsPointing || input.wantsDrawing
        var resolvedPointThenDrawKind = input.pointThenDrawKind
        var userImages: [Data] = []
        var inkCloseUpAttached = false
        let systemPrompt: String

        let trimmedScreenOCR = input.screenOCRText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasScreenOCR = !trimmedScreenOCR.isEmpty
        let trimmedTextGrounding = input.textGroundingBlock?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasTextGrounding = input.mapleTextOnlyFallbackFromScreen && wantsGrounding && !trimmedTextGrounding.isEmpty
        let hasPageQA = input.browserPage != nil && !wantsGrounding && !input.wantsSketch && input.usableInk == nil
        let effectiveScreenshotData = (input.mapleTextOnlyFallbackFromScreen || input.wantsSketch) ? nil : input.screenshotImageData
        if input.wantsSketch {
            systemPrompt = input.wantsExtend ? SketchPrompts.extend : SketchPrompts.stepSketch
        } else if hasTextGrounding {
            systemPrompt = TextGroundingContext.pointSystemPrompt(
                imageWidthInPixels: input.screenshotWidthInPixels,
                imageHeightInPixels: input.screenshotHeightInPixels,
                performClick: input.performClick,
                drawKind: resolvedPointThenDrawKind
            )
        } else if let screenshotData = effectiveScreenshotData {
            if let usableInk = input.usableInk, !wantsGrounding, let markedCrop = usableInk.markedCropImageData {
                // Send ONLY the zoomed-in close-up with the user's highlight ring/line
                // drawn on it so the VLM cannot get distracted by the rest of the screen.
                // For a scribble (which covers text), also attach the clean uncovered crop.
                if usableInk.markKind == .scribble, let cleanCrop = usableInk.cleanCropImageData {
                    userImages = [markedCrop, cleanCrop]
                    inkCloseUpAttached = true
                } else {
                    userImages = [markedCrop]
                    inkCloseUpAttached = false
                }
            } else {
                userImages = [screenshotData]
                // Fallback when markedCrop is unavailable: full composite + clean close-up.
                // Pointing, clicking and drawing turns must stay full-image only.
                if let usableInk = input.usableInk, !wantsGrounding, let closeUp = usableInk.cleanCropImageData {
                    userImages.append(closeUp)
                    inkCloseUpAttached = true
                }
            }

            let useNormalized1000 = LocalModels.usesNormalized1000PointingCoordinates(input.modelId)
            if input.wantsPointing {
                if LocalModels.isLikelyGroundingCapable(input.modelId) {
                    systemPrompt = input.performClick
                        ? LocalPrompts.screenClickResponse(
                            imageWidthInPixels: input.screenshotWidthInPixels,
                            imageHeightInPixels: input.screenshotHeightInPixels,
                            normalized1000: useNormalized1000
                        )
                        : LocalPrompts.screenPointResponse(
                            imageWidthInPixels: input.screenshotWidthInPixels,
                            imageHeightInPixels: input.screenshotHeightInPixels,
                            normalized1000: useNormalized1000
                        )
                } else {
                    systemPrompt = LocalPrompts.screenDescribe(
                        imageWidthInPixels: input.screenshotWidthInPixels,
                        imageHeightInPixels: input.screenshotHeightInPixels
                    )
                }
            } else if input.wantsSketch {
                systemPrompt = input.wantsExtend ? SketchPrompts.extend : SketchPrompts.stepSketch
            } else if input.wantsDrawing {
                if LocalModels.isLikelyGroundingCapable(input.modelId) {
                    systemPrompt = resolvedPointThenDrawKind != nil
                        ? LocalPrompts.screenPointResponse(
                            imageWidthInPixels: input.screenshotWidthInPixels,
                            imageHeightInPixels: input.screenshotHeightInPixels,
                            normalized1000: useNormalized1000
                        )
                        : LocalPrompts.screenDrawResponse(
                            imageWidthInPixels: input.screenshotWidthInPixels,
                            imageHeightInPixels: input.screenshotHeightInPixels
                        )
                } else {
                    resolvedPointThenDrawKind = nil
                    systemPrompt = LocalPrompts.screenDescribe(
                        imageWidthInPixels: input.screenshotWidthInPixels,
                        imageHeightInPixels: input.screenshotHeightInPixels
                    )
                }
            } else {
                switch input.inkPlan?.kind {
                case .naming:
                    systemPrompt = LocalPrompts.inkDescribe
                case .explain:
                    systemPrompt = SelectionContext.inkQuestionSystemPrompt
                case nil:
                    if hasPageQA {
                        systemPrompt = BrowserPageContext.pageQuestionSystemPrompt
                    } else if input.selectedText != nil {
                        systemPrompt = SelectionContext.selectedTextQuestionSystemPrompt
                    } else {
                        systemPrompt = LocalPrompts.screenDescribe(
                            imageWidthInPixels: input.screenshotWidthInPixels,
                            imageHeightInPixels: input.screenshotHeightInPixels
                        )
                    }
                }
            }
        } else if hasPageQA {
            systemPrompt = BrowserPageContext.pageQuestionSystemPrompt
        } else if input.usableInk != nil || input.selectedText != nil || (input.mapleTextOnlyFallbackFromScreen && hasScreenOCR) {
            systemPrompt = SelectionContext.selectedTextQuestionSystemPrompt
        } else {
            systemPrompt = LocalPrompts.textVoiceResponse
        }

        var turnLabel = input.baseTurnLabel
        if hasTextGrounding {
            if input.performClick {
                turnLabel = "Click→AX+OCR"
            } else if input.wantsPointing {
                turnLabel = "Point→AX+OCR"
            } else {
                turnLabel = "Draw→AX+OCR"
            }
        } else if hasPageQA {
            turnLabel = userImages.isEmpty ? "Page" : "Page (\(userImages.count) img)"
        } else if !userImages.isEmpty {
            let baseLabel = (input.usableInk != nil && !wantsGrounding) ? "Ink" : input.baseTurnLabel
            turnLabel = "\(baseLabel) (\(userImages.count) img)"
        } else if input.mapleTextOnlyFallbackFromScreen {
            if let usableInk = input.usableInk {
                let hasInkOCR = !usableInk.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                turnLabel = hasInkOCR ? "Ink→OCR" : "Ink→Text"
            } else if hasScreenOCR && !wantsGrounding && !input.wantsSketch {
                turnLabel = "Screen→OCR"
            } else {
                turnLabel = "Chat (no vision)"
            }
        } else if input.selectedText != nil && !input.wantsSketch {
            turnLabel = "Highlight"
        }

        let trimmedEnv = input.environmentContext.trimmingCharacters(in: .whitespacesAndNewlines)
        var systemWithContext = (wantsGrounding || input.wantsSketch || input.inkPlan != nil || trimmedEnv.isEmpty)
            ? systemPrompt
            : systemPrompt + "\n\n" + input.environmentContext
        if !(wantsGrounding || input.wantsSketch || input.inkPlan?.kind == .naming),
           let customSystem = input.customSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customSystem.isEmpty {
            systemWithContext += "\n\n" + customSystem
        }
        let isInkDescribe = input.inkPlan?.kind == .naming
        let isScreenOrGroundingTurn = !input.wantsSketch && !isInkDescribe && (
            wantsGrounding
            || effectiveScreenshotData != nil
            || hasPageQA
            || input.mapleTextOnlyFallbackFromScreen
        )
        if isScreenOrGroundingTurn,
           let appSkillBlock = AppSkillRegistry.promptBlock(
               bundleID: input.frontBundleID,
               pageHost: input.pageHost,
               extraSkills: input.extraAppSkills
           ) {
            systemWithContext += "\n\n" + appSkillBlock
        }
        if (!wantsGrounding || hasTextGrounding) && !input.wantsSketch && input.inkPlan?.kind != .naming {
            systemWithContext = SpokenLanguageDetector.appendingResponseLanguageInstruction(
                to: systemWithContext,
                for: input.responseLanguage
            )
        }

        var chatMessages: [InferenceChatMessage] = [.system(systemWithContext)]
        let includeHistoryForSketchFollowUp = input.wantsSketch && !input.wantsExtend
            && SketchIntent.isConversationalReference(input.transcript)
        if InkTurnPolicy.sendsHistory(wantsGrounding: wantsGrounding || (input.wantsSketch && !includeHistoryForSketchFollowUp), plan: input.inkPlan) {
            let exchanges = includeHistoryForSketchFollowUp
                ? Array(input.conversationHistory.suffix(2))
                : input.conversationHistory
            for exchange in exchanges {
                chatMessages.append(.user(exchange.userTranscript))
                chatMessages.append(.assistant(exchange.assistantResponse))
            }
        }

        var userText = input.wantsExtend
            ? SketchPrompts.extendRequest(keptGroups: input.keptSketchGroups, request: input.transcript)
            : input.groundingTranscript
        let windowLine = PointingTarget.wantsWindowLine(
            transcript: input.groundingTranscript,
            wantsPointing: input.wantsPointing,
            pointDrawKind: resolvedPointThenDrawKind
        )
        if windowLine {
            userText += "\n\n" + LocalPrompts.windowTargetLine
        }

        if hasTextGrounding {
            userText += "\n\n" + trimmedTextGrounding
            if let usableInk = input.usableInk, !input.wantsSketch {
                let trimmedSummary = usableInk.gestureSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedInkOCR = usableInk.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedSummary.isEmpty {
                    userText += "\n\nMarked area hint: \(trimmedSummary)"
                }
                if !trimmedInkOCR.isEmpty {
                    userText += "\nMarked area OCR text: \(trimmedInkOCR)"
                }
            }
        } else if let usableInk = input.usableInk, !input.wantsSketch {
            if input.inkPlan?.kind == .explain || input.mapleTextOnlyFallbackFromScreen {
                let effectiveContextOCR: String
                if !usableInk.contextOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    effectiveContextOCR = usableInk.contextOCRText
                } else if input.mapleTextOnlyFallbackFromScreen && hasScreenOCR {
                    effectiveContextOCR = trimmedScreenOCR
                } else {
                    effectiveContextOCR = ""
                }
                userText = SelectionContext.inkQuestionUserPrompt(
                    transcript: input.transcript,
                    markerColourName: usableInk.markerColourName,
                    accessibilityBlock: usableInk.accessibilityBlock,
                    markKind: usableInk.markKind,
                    hasCleanCloseUp: inkCloseUpAttached,
                    selectedText: input.selectedText,
                    hasScreenshot: !input.mapleTextOnlyFallbackFromScreen,
                    ocrText: usableInk.ocrText,
                    contextOCRText: effectiveContextOCR
                )
                if let browserPage = input.browserPage, !wantsGrounding {
                    userText += "\n\n" + BrowserPageContext.promptBlock(
                        for: browserPage,
                        question: input.transcript,
                        maxCharacters: 4_000
                    )
                }
            } else {
                if let selectedText = input.selectedText, !wantsGrounding, !input.wantsSketch, input.inkPlan?.kind != .naming {
                    userText += "\n\n" + SelectionContext.promptBlock(for: selectedText)
                }
                userText += "\n\n" + LocalPrompts.inkAddendum(
                    gestureSummary: usableInk.gestureSummary,
                    markerColourName: usableInk.markerColourName,
                    hasCloseUp: inkCloseUpAttached,
                    accessibilityBlock: (input.inkPlan?.sendsAccessibilityBlock ?? true) ? usableInk.accessibilityBlock : "",
                    markKind: input.inkPlan != nil ? usableInk.markKind : nil
                )
            }
        } else if let browserPage = input.browserPage, !wantsGrounding, !input.wantsSketch {
            if let selectedText = input.selectedText {
                userText += "\n\n" + SelectionContext.promptBlock(for: selectedText)
            }
            userText += "\n\n" + BrowserPageContext.promptBlock(
                for: browserPage,
                question: input.transcript
            )
        } else if input.mapleTextOnlyFallbackFromScreen, hasScreenOCR, !wantsGrounding, !input.wantsSketch {
            if let selectedText = input.selectedText {
                userText += "\n\n" + SelectionContext.promptBlock(for: selectedText)
            }
            userText += "\n\n" + SelectionContext.screenSnapshotPromptBlock(
                ocrText: trimmedScreenOCR,
                appName: input.screenAppName
            )
        } else if let selectedText = input.selectedText, !wantsGrounding, !input.wantsSketch {
            userText += "\n\n" + SelectionContext.promptBlock(for: selectedText)
        }

        if (!wantsGrounding || hasTextGrounding) && !input.wantsSketch && input.inkPlan?.kind != .naming {
            userText = SpokenLanguageDetector.appendingUserTurnLanguageReminder(
                to: userText,
                for: input.responseLanguage
            )
        }

        chatMessages.append(.user(userText, images: userImages))
        return PlannedTurnPrompt(
            messages: chatMessages,
            userImages: userImages,
            inkCloseUpAttached: inkCloseUpAttached,
            resolvedPointThenDrawKind: resolvedPointThenDrawKind,
            windowLineIncluded: windowLine,
            turnLabel: turnLabel
        )
    }

    /// True when `messages` carry extracted text context (highlighted text, Accessibility
    /// labels, open webpage content, circled-ink OCR, full-screen OCR, or AX+OCR
    /// coordinate grounding targets) that allows a text-only Maple failover to answer
    /// accurately once images are stripped.
    public static func supportsTextOnlyBusyFailover(messages: [InferenceChatMessage]) -> Bool {
        let textContextMarkers = [
            "Highlighted text (from ",
            "Text and labels read directly from the app",
            "Open webpage content (from ",
            "Exact text inside the user's ",
            "Visible screen text (from ",
            TextGroundingContext.headerMarker,
        ]
        return messages.contains { message in
            textContextMarkers.contains { message.content.contains($0) }
        }
    }

    /// Strips attached images and retargets any vision/screenshot-specific leading
    /// system prompt to `SelectionContext.selectedTextQuestionSystemPrompt` so a
    /// text-only Maple failover answers from extracted text rather than referring
    /// to a screenshot it cannot see.
    public static func retargetingForTextOnlyFailover(_ messages: [InferenceChatMessage]) -> [InferenceChatMessage] {
        messages.enumerated().map { index, message in
            let updatedContent: String
            if index == 0, message.role == "system" {
                let lower = message.content.lowercased()
                if message.content == SelectionContext.inkQuestionSystemPrompt
                    || lower.contains("screenshot")
                    || lower.contains("zoomed in on what they marked") {
                    let hasBengaliInstruction = SpokenLanguageDetector
                        .responseLanguageInstruction(for: .bengali)
                        .map { message.content.contains($0) } ?? false
                    updatedContent = SpokenLanguageDetector.appendingResponseLanguageInstruction(
                        to: SelectionContext.selectedTextQuestionSystemPrompt,
                        for: hasBengaliInstruction ? .bengali : .english
                    )
                } else {
                    updatedContent = message.content
                }
            } else {
                updatedContent = message.content
            }
            return InferenceChatMessage(role: message.role, content: updatedContent, images: [])
        }
    }
}
