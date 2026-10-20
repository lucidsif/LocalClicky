//
//  ActionBackend.swift
//  LocalClickyActions
//
//  What the agent needs from the world: read a page's elements, press one,
//  read it back. Behind a protocol so the backend is chosen in one place
//  (ActionBackends.current). Only Accessibility is implemented so far.
//

import CoreGraphics
import ApplicationServices
import LocalBrainKit

/// One element read from a page: what it says and where it is. `handle` is the live element, kept so the
/// same element can be read back or pressed.
public struct WebElement: @unchecked Sendable {
    public let role: String
    public let label: String
    public let url: String?
    public let frame: CGRect
    let handle: AXUIElement
}

public struct WebPageState: Sendable, Equatable {
    public let windowTitle: String?
    public let pageURL: String?
}

public protocol ActionBackend: Sendable {
    /// The focused window's title and the URL of its web area. Nil when the app has no window or no web area.
    func pageState(pid: pid_t) async -> WebPageState?
    /// Elements of the given roles in the focused window's web area, in tree order, within `budget` seconds.
    func walk(pid: pid_t, roles: Set<String>, budget: TimeInterval) async -> [WebElement]
    /// Presses the element. `.unverifiable` when the press was accepted (the caller verifies on the page), `.noop` when it was refused.
    func press(_ element: WebElement) async -> ActionEffect
    /// Reads the same element again, nil when it is gone.
    func readBack(_ element: WebElement) async -> WebElement?
    /// The raw AXError of the last "an assistive client is reading" call for this browser pid, nil when none was made. For the debug log.
    func lastManualAccessibilityResult(pid: pid_t) -> Int32?
    /// How the browser's web content was made readable in the current run (manual, enhanced or none). For the debug log.
    func webContentMode(pid: pid_t) -> WebContentAccessMode
    /// Ends the run's web content access for this browser: puts AXEnhancedUserInterface back to the value it had
    /// before the run, but only if the run changed it, and forgets the browser. True when a value was written back.
    /// Safe to call more than once.
    @discardableResult func endWebContentAccess(pid: pid_t) -> Bool
}

/// The one place the backend is chosen. The plan's Cua Driver would replace this line after its probes pass.
public enum ActionBackends { public static func current() -> ActionBackend { AXBackend() } }

public extension WebElement {
    var linkCandidate: LinkCandidate { LinkCandidate(label: label, url: url ?? "", frame: frame) }
}
