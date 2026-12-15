//
//  AXSettlePoller.swift
//  LocalClickyActions
//
//  Settle-aware Accessibility polling with CGWindowList layer-0 window-change diffing.
//  Replaces fixed post-action sleeps: detects new sheets/dialogs/popups or lightweight
//  AX state mutations, waits for stability (two consecutive matching samples over
//  `stabilityMs`), fast-exits on no-op actions (`noChangeFastExitMs`), and enforces a
//  hard wall-clock cap (`maxWaitMs`).
//

import ApplicationServices
import CoreGraphics
import Foundation

/// One polling observation combining lightweight AX state and on-screen layer-0 window IDs.
public struct AXSettleSample: Equatable, Sendable {
    public let signature: String?
    public let windowIDs: Set<CGWindowID>

    public init(signature: String?, windowIDs: Set<CGWindowID>) {
        self.signature = signature
        self.windowIDs = windowIDs
    }
}

/// Settle-aware post-action poller using layer-0 window IDs and lightweight AX metadata.
public enum AXSettlePoller {
    public static let defaultPollIntervalMs: UInt64 = 30
    public static let defaultStabilityMs: UInt64 = 150
    public static let defaultNoChangeFastExitMs: UInt64 = 500
    public static let defaultMaxWaitMs: UInt64 = 2500

    public static let signatureElementTimeoutSeconds: Float = 0.08
    private static let signatureCallBudgetSeconds: TimeInterval = 0.15

    /// Returns all on-screen layer-0 (`kCGWindowLayer == 0`) window IDs owned by `pid`.
    public static func currentLayer0WindowIDs(for pid: pid_t) -> Set<CGWindowID> {
        guard pid > 0 else { return [] }
        let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []

        var ids = Set<CGWindowID>()
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let windowNumber = info[kCGWindowNumber as String] as? NSNumber else {
                continue
            }
            ids.insert(CGWindowID(windowNumber.uint32Value))
        }
        return ids
    }

    /// Reads a fast, secure-gated AX signature capturing the app's window count, front
    /// window title/frame/direct-child-count, and focused element role/title/description.
    /// Never reads `AXValue` or `AXSelectedText`, and scrubs secure text fields.
    public static func lightweightAXSignature(
        pid: pid_t,
        perElementTimeoutSeconds: Float = signatureElementTimeoutSeconds
    ) -> String? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, perElementTimeoutSeconds)

        let cache = AXSnapshotReadCache(perElementTimeoutSeconds: perElementTimeoutSeconds)
        let windows = AXBackend.elements(application, kAXWindowsAttribute)
        let frontWindow = AXBackend.element(application, kAXFocusedWindowAttribute)
            ?? AXBackend.element(application, kAXMainWindowAttribute)
            ?? windows.first

        var parts: [String] = ["wc=\(windows.count)"]

        if let frontWindow {
            let winAttrs = cache.attributes(for: frontWindow)
            let winTitle = (winAttrs.title ?? "").prefix(80)
            let f = winAttrs.frame
            let fx = f.origin.x.isFinite ? Int(f.origin.x.rounded()) : 0
            let fy = f.origin.y.isFinite ? Int(f.origin.y.rounded()) : 0
            let fw = f.size.width.isFinite ? Int(f.size.width.rounded()) : 0
            let fh = f.size.height.isFinite ? Int(f.size.height.rounded()) : 0
            parts.append("wt=\(winTitle)")
            parts.append("wf=\(fx),\(fy),\(fw),\(fh)")
            parts.append("wch=\(winAttrs.children.count)")
        } else {
            parts.append("wt=none")
        }

        if let focused = AXBackend.element(application, kAXFocusedUIElementAttribute) {
            let focAttrs = cache.attributes(for: focused)
            if focAttrs.isSecure {
                parts.append("f=secure")
            } else {
                let role = focAttrs.role ?? ""
                let title = (focAttrs.title ?? "").prefix(60)
                let desc = (focAttrs.description ?? "").prefix(60)
                let numChars = focAttrs.numberOfCharacters.map(String.init) ?? ""
                parts.append("f=\(role)|\(title)|\(desc)|\(numChars)")
            }
        } else {
            parts.append("f=none")
        }

        return parts.joined(separator: ";")
    }

    /// Production settle poller against live `pid`.
    public static func waitUntilSettled(
        pid: pid_t,
        baselineSignature: String?,
        baselineWindowIDs: Set<CGWindowID>,
        pollIntervalMs: UInt64 = defaultPollIntervalMs,
        stabilityMs: UInt64 = defaultStabilityMs,
        noChangeFastExitMs: UInt64 = defaultNoChangeFastExitMs,
        maxWaitMs: UInt64 = defaultMaxWaitMs
    ) async -> AXSettleOutcome {
        guard pid > 0 else {
            return AXSettleOutcome(changed: false, newWindowOpened: false, elapsedMs: 0)
        }
        return await poll(
            baselineSignature: baselineSignature,
            baselineWindowIDs: baselineWindowIDs,
            pollIntervalMs: pollIntervalMs,
            stabilityMs: stabilityMs,
            noChangeFastExitMs: noChangeFastExitMs,
            maxWaitMs: maxWaitMs,
            nowMs: { Int((ProcessInfo.processInfo.systemUptime * 1000.0).rounded()) },
            sleepMs: { ms in
                try? await Task.sleep(nanoseconds: ms * 1_000_000)
            },
            sample: {
                let sig = await AXBackend.withinBudget(signatureCallBudgetSeconds, onTimeout: { nil }) {
                    Self.lightweightAXSignature(pid: pid)
                }
                let winIDs = Self.currentLayer0WindowIDs(for: pid)
                return AXSettleSample(signature: sig, windowIDs: winIDs)
            }
        )
    }

    /// Pure, clock- and sampler-injectable settle-polling state machine for deterministic unit tests.
    public static func poll(
        baselineSignature: String?,
        baselineWindowIDs: Set<CGWindowID>,
        pollIntervalMs: UInt64 = defaultPollIntervalMs,
        stabilityMs: UInt64 = defaultStabilityMs,
        noChangeFastExitMs: UInt64 = defaultNoChangeFastExitMs,
        maxWaitMs: UInt64 = defaultMaxWaitMs,
        nowMs: @Sendable () -> Int,
        sleepMs: @Sendable (UInt64) async -> Void,
        sample: @Sendable () async -> AXSettleSample
    ) async -> AXSettleOutcome {
        let startMs = nowMs()
        let effectivePollInterval = max(1, pollIntervalMs)
        var effectiveBaselineSignature = baselineSignature
        var hasDetectedChange = false
        var newWindowOpened = false
        var lastObservedSample: AXSettleSample?
        var stableSinceMs: Int?
        var stableConsecutiveReadings = 0

        while true {
            let reading = await sample()
            let currentMs = nowMs()
            let elapsed = max(0, currentMs - startMs)

            if effectiveBaselineSignature == nil, let sig = reading.signature {
                effectiveBaselineSignature = sig
            }

            let openedNewWindow = !reading.windowIDs.subtracting(baselineWindowIDs).isEmpty
            let windowSetChanged = reading.windowIDs != baselineWindowIDs
            let signatureChanged: Bool
            if let base = effectiveBaselineSignature {
                signatureChanged = (reading.signature != base)
            } else {
                signatureChanged = false
            }

            if openedNewWindow {
                newWindowOpened = true
            }
            if windowSetChanged || signatureChanged {
                hasDetectedChange = true
            }

            if hasDetectedChange {
                if let previous = lastObservedSample, previous == reading {
                    stableConsecutiveReadings += 1
                    let stableElapsed = UInt64(max(0, currentMs - (stableSinceMs ?? currentMs)))
                    if stableConsecutiveReadings >= 2 && stableElapsed >= stabilityMs {
                        return AXSettleOutcome(
                            changed: true,
                            newWindowOpened: newWindowOpened,
                            elapsedMs: elapsed
                        )
                    }
                } else {
                    lastObservedSample = reading
                    stableSinceMs = currentMs
                    stableConsecutiveReadings = 1
                }
            } else {
                lastObservedSample = reading
                stableSinceMs = currentMs
                stableConsecutiveReadings = 1
                if UInt64(elapsed) >= noChangeFastExitMs {
                    return AXSettleOutcome(
                        changed: false,
                        newWindowOpened: false,
                        elapsedMs: elapsed
                    )
                }
            }

            if UInt64(elapsed) >= maxWaitMs {
                return AXSettleOutcome(
                    changed: hasDetectedChange,
                    newWindowOpened: newWindowOpened,
                    elapsedMs: elapsed
                )
            }

            let remainingMax = maxWaitMs - UInt64(elapsed)
            var nextSleep = min(effectivePollInterval, remainingMax)
            if !hasDetectedChange, noChangeFastExitMs > UInt64(elapsed) {
                nextSleep = min(nextSleep, noChangeFastExitMs - UInt64(elapsed))
            } else if hasDetectedChange, let since = stableSinceMs {
                let stableElapsed = UInt64(max(0, currentMs - since))
                if stabilityMs > stableElapsed {
                    nextSleep = min(nextSleep, stabilityMs - stableElapsed)
                }
            }

            await sleepMs(max(1, nextSleep))
            if Task.isCancelled {
                let cancelElapsed = max(0, nowMs() - startMs)
                return AXSettleOutcome(
                    changed: hasDetectedChange,
                    newWindowOpened: newWindowOpened,
                    elapsedMs: cancelElapsed
                )
            }
        }
    }
}
