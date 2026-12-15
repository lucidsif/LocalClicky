//
//  AXElectronEnabler.swift
//  LocalClickyActions
//
//  PID + process start-time keyed Chromium/Electron Accessibility enablement with
//  Electron Framework bundle detection and 3.0 s per-process refusal backoff.
//

import AppKit
import ApplicationServices
import Darwin
import Foundation
import LocalBrainKit

/// Enables Accessibility tree exposure (`AXManualAccessibility` / `AXEnhancedUserInterface`)
/// once per `(pid, startSec, startUsec)` for Chromium browsers and Electron apps, with a
/// 3.0 s backoff when an app responds with `.apiDisabled` or `.cannotComplete`.
public final class AXElectronEnabler: @unchecked Sendable {
    /// Process identity resistant to PID reuse by pairing `pid_t` with the kernel
    /// process start timestamp (`pbi_start_tvsec`, `pbi_start_tvusec`).
    public struct ProcessIdentity: Hashable, Sendable {
        public let pid: pid_t
        public let startSec: Int64
        public let startUsec: Int32

        public init(pid: pid_t, startSec: Int64, startUsec: Int32) {
            self.pid = pid
            self.startSec = startSec
            self.startUsec = startUsec
        }
    }

    public static let shared = AXElectronEnabler()
    public static let defaultBackoffSeconds: TimeInterval = 3.0
    public static let messagingTimeoutSeconds: Float = 2.0

    private static let knownChromiumOrElectronPrefixes: [String] = [
        "com.google.Chrome",
        "org.chromium.Chromium",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",   // Arc
        "company.thebrowser.dia",       // Dia
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "com.fastmail.mac.Fastmail",
        "com.microsoft.VSCode",
        "com.todesktop.",               // Cursor & ToDesktop Electron shells
        "com.tinyspeck.slackmacgap",    // Slack
        "com.hnc.Discord",              // Discord
        "notion.id",                    // Notion
        "com.linear",                   // Linear
        "com.figma.Desktop",            // Figma
        "md.obsidian",                  // Obsidian
        "com.spotify.client",           // Spotify
        "com.postmanlabs.mac",          // Postman
        "com.github.GitHubClient",      // GitHub Desktop
        "com.anthropic.claudefordesktop",
    ]

    private let lock = NSLock()
    private let backoffSeconds: TimeInterval
    private var enabledProcesses: Set<ProcessIdentity> = []
    private var backoffUntil: [ProcessIdentity: TimeInterval] = [:]

    public init(backoffSeconds: TimeInterval = AXElectronEnabler.defaultBackoffSeconds) {
        self.backoffSeconds = max(0, backoffSeconds)
    }

    // MARK: - Process Identity & Electron Detection

    /// Reads the process start timestamp from BSD process info so PID reuse produces a
    /// distinct `ProcessIdentity`.
    public static func processIdentity(for pid: pid_t) -> ProcessIdentity? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let bytesRead = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expectedSize)
        guard bytesRead == expectedSize else { return nil }
        return ProcessIdentity(
            pid: pid,
            startSec: Int64(truncatingIfNeeded: info.pbi_start_tvsec),
            startUsec: Int32(truncatingIfNeeded: info.pbi_start_tvusec)
        )
    }

    /// True when the bundle identifier matches a known Chromium/Electron app OR when the
    /// app bundle embeds `Contents/Frameworks/Electron Framework.framework`.
    public static func isElectronOrChromiumApp(
        bundleIdentifier: String?,
        bundleURL: URL?
    ) -> Bool {
        if WebPageReading.needsAssistiveClientNudge(bundleIdentifier: bundleIdentifier) {
            return true
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            if knownChromiumOrElectronPrefixes.contains(where: { bundleIdentifier.hasPrefix($0) }) {
                return true
            }
        }
        if let bundleURL {
            let electronFramework = bundleURL
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("Frameworks", isDirectory: true)
                .appendingPathComponent("Electron Framework.framework", isDirectory: true)
            if FileManager.default.fileExists(atPath: electronFramework.path) {
                return true
            }
        }
        return false
    }

    /// True for error codes that should trigger the per-process backoff instead of IPC thrashing.
    public static func isBackoffErrorCode(_ axError: Int32) -> Bool {
        axError == AXError.apiDisabled.rawValue || axError == AXError.cannotComplete.rawValue
    }

    // MARK: - Pure State Machine (Unit-Testable)

    /// Returns `true` if enablement should be attempted for `identity` at monotonic time `now`.
    /// Returns `false` if already enabled for this exact `(pid, startTime)` or currently in backoff.
    public func shouldAttempt(identity: ProcessIdentity, now: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if enabledProcesses.contains(identity) {
            return false
        }
        if let deadline = backoffUntil[identity], now < deadline {
            return false
        }
        return true
    }

    public func isEnabled(identity: ProcessIdentity) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return enabledProcesses.contains(identity)
    }

    public func isInBackoff(identity: ProcessIdentity, now: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let deadline = backoffUntil[identity] else { return false }
        return now < deadline
    }

    /// Records successful AX enablement for `identity` and clears any stale entries for
    /// older process instances that previously shared the same `pid`.
    public func recordSuccess(identity: ProcessIdentity) {
        lock.lock(); defer { lock.unlock() }
        pruneOlderInstances(of: identity.pid, keeping: identity)
        enabledProcesses.insert(identity)
        backoffUntil[identity] = nil
    }

    /// Records a failed enablement attempt. If `axError` is `.apiDisabled` or `.cannotComplete`,
    /// applies the 3.0 s per-process backoff window.
    public func recordError(identity: ProcessIdentity, axError: Int32, now: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        pruneOlderInstances(of: identity.pid, keeping: identity)
        if Self.isBackoffErrorCode(axError) {
            backoffUntil[identity] = now + backoffSeconds
        }
    }

    public func forget(identity: ProcessIdentity) {
        lock.lock(); defer { lock.unlock() }
        enabledProcesses.remove(identity)
        backoffUntil[identity] = nil
    }

    public func forget(pid: pid_t) {
        lock.lock(); defer { lock.unlock() }
        enabledProcesses = enabledProcesses.filter { $0.pid != pid }
        for key in backoffUntil.keys where key.pid == pid {
            backoffUntil[key] = nil
        }
    }

    private func pruneOlderInstances(of pid: pid_t, keeping current: ProcessIdentity) {
        enabledProcesses = enabledProcesses.filter { $0.pid != pid || $0 == current }
        for key in backoffUntil.keys where key.pid == pid && key != current {
            backoffUntil[key] = nil
        }
    }

    // MARK: - Live Enablement

    /// Ensures Chromium/Electron accessibility attributes are enabled once per `(pid, startTime)`.
    /// Sets `AXManualAccessibility = true` first, falling back to `AXEnhancedUserInterface = true`
    /// when `AXManualAccessibility` returns `.attributeUnsupported`.
    /// Returns `true` when the process is already enabled or was just enabled.
    @discardableResult
    public func ensureEnabledIfNeeded(
        pid: pid_t,
        bundleIdentifier: String? = nil,
        bundleURL: URL? = nil,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard pid > 0, AXIsProcessTrusted() else { return false }

        let running = (bundleIdentifier == nil || bundleURL == nil)
            ? NSRunningApplication(processIdentifier: pid)
            : nil
        let resolvedBundleID = bundleIdentifier ?? running?.bundleIdentifier
        let resolvedBundleURL = bundleURL ?? running?.bundleURL

        guard Self.isElectronOrChromiumApp(bundleIdentifier: resolvedBundleID, bundleURL: resolvedBundleURL) else {
            return false
        }

        let identity = Self.processIdentity(for: pid) ?? ProcessIdentity(pid: pid, startSec: 0, startUsec: 0)
        if isEnabled(identity: identity) {
            return true
        }
        guard shouldAttempt(identity: identity, now: now) else {
            return false
        }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeoutSeconds)

        let manualResult = AXUIElementSetAttributeValue(
            app,
            AXBackend.manualAccessibilityAttribute as CFString,
            kCFBooleanTrue
        )
        if manualResult == .success {
            recordSuccess(identity: identity)
            return true
        }
        if Self.isBackoffErrorCode(manualResult.rawValue) {
            recordError(identity: identity, axError: manualResult.rawValue, now: now)
            return false
        }

        if manualResult == .attributeUnsupported {
            let enhancedResult = AXUIElementSetAttributeValue(
                app,
                AXBackend.enhancedUserInterfaceAttribute as CFString,
                kCFBooleanTrue
            )
            if enhancedResult == .success {
                recordSuccess(identity: identity)
                return true
            }
            if Self.isBackoffErrorCode(enhancedResult.rawValue) {
                recordError(identity: identity, axError: enhancedResult.rawValue, now: now)
            }
        }
        return false
    }
}
