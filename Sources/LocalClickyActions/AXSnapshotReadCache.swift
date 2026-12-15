//
//  AXSnapshotReadCache.swift
//  LocalClickyActions
//
//  Per-walk single-IPC attribute batching via AXUIElementCopyMultipleAttributeValues
//  and strict AXSecureTextField gating.
//
//  SECURITY INVARIANT: AXValue and AXSelectedText are NEVER requested in the initial
//  batched metadata read. Value reads are only permitted AFTER reading AXRole and
//  AXSubrole and confirming the element is not an AXSecureTextField.
//

import ApplicationServices
import CoreGraphics
import Foundation

/// Pure security gate: returns `true` when an element's role or subrole identifies
/// a password / secure text field whose value and selected text must never be read.
public func isSecureTextField(role: String?, subrole: String?) -> Bool {
    AXSecureFieldGate.isSecureTextField(role: role, subrole: subrole)
}

/// Centralized pure security policy for `AXSecureTextField` exclusion.
public enum AXSecureFieldGate {
    public static let secureTextFieldRole = "AXSecureTextField"
    public static let secureTextFieldSubrole = kAXSecureTextFieldSubrole

    /// Attributes that are strictly forbidden from ever appearing in un-gated
    /// batched metadata reads.
    public static let sensitiveValueAttributes: Set<String> = [
        kAXValueAttribute,
        kAXSelectedTextAttribute,
    ]

    /// True when either `role` or `subrole` denotes a secure text field.
    public static func isSecureTextField(role: String?, subrole: String?) -> Bool {
        if role == secureTextFieldRole { return true }
        if subrole == secureTextFieldSubrole { return true }
        return false
    }

    /// True only after `role` has been observed as non-empty and neither `role`
    /// nor `subrole` identifies a secure text field.
    public static func allowsValueRead(role: String?, subrole: String?) -> Bool {
        guard let role, !role.isEmpty else { return false }
        return !isSecureTextField(role: role, subrole: subrole)
    }
}

/// Safe metadata snapshot of a single Accessibility element obtained from one
/// `AXUIElementCopyMultipleAttributeValues` IPC call (excluding `AXValue` and
/// `AXSelectedText`).
public struct AXNodeAttributes: @unchecked Sendable {
    public let role: String?
    public let subrole: String?
    public let title: String?
    public let description: String?
    public let help: String?
    public let identifier: String?
    public let placeholderValue: String?
    public let isEnabled: Bool?
    public let isFocused: Bool?
    public let frame: CGRect
    public let children: [AXUIElement]
    public let visibleChildren: [AXUIElement]
    public let domClassList: [String]
    public let url: String?
    public let roleDescription: String?
    public let numberOfCharacters: Int?
    public let titleUIElement: AXUIElement?

    public init(
        role: String? = nil,
        subrole: String? = nil,
        title: String? = nil,
        description: String? = nil,
        help: String? = nil,
        identifier: String? = nil,
        placeholderValue: String? = nil,
        isEnabled: Bool? = nil,
        isFocused: Bool? = nil,
        frame: CGRect = .zero,
        children: [AXUIElement] = [],
        visibleChildren: [AXUIElement] = [],
        domClassList: [String] = [],
        url: String? = nil,
        roleDescription: String? = nil,
        numberOfCharacters: Int? = nil,
        titleUIElement: AXUIElement? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.description = description
        self.help = help
        self.identifier = identifier
        self.placeholderValue = placeholderValue
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.frame = frame
        self.children = children
        self.visibleChildren = visibleChildren
        self.domClassList = domClassList
        self.url = url
        self.roleDescription = roleDescription
        self.numberOfCharacters = numberOfCharacters
        self.titleUIElement = titleUIElement
    }

    /// True if this node is a secure text field by role or subrole.
    public var isSecure: Bool {
        AXSecureFieldGate.isSecureTextField(role: role, subrole: subrole)
    }

    /// Prefers `AXVisibleChildren` when populated (e.g., virtualized tables/lists),
    /// falling back to `AXChildren`.
    public var preferredVisibleOrAllChildren: [AXUIElement] {
        visibleChildren.isEmpty ? children : visibleChildren
    }
}

/// Hashable identity wrapper for `AXUIElement` backed by `CFHash` and `CFEqual`.
struct AXElementKey: Hashable, @unchecked Sendable {
    let element: AXUIElement

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }

    static func == (lhs: AXElementKey, rhs: AXElementKey) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

/// Per-walk cache that collapses per-node Accessibility metadata reads into a single
/// `AXUIElementCopyMultipleAttributeValues` IPC call and enforces the `AXSecureTextField`
/// gate before any optional `AXValue` read.
public final class AXSnapshotReadCache: @unchecked Sendable {
    /// Core safe metadata attributes fetched in a single batched IPC.
    /// Deliberately excludes `AXValue` and `AXSelectedText`.
    public static let safeBatchAttributes: [String] = [
        kAXRoleAttribute,                 // 0
        kAXSubroleAttribute,              // 1
        kAXTitleAttribute,                // 2
        kAXDescriptionAttribute,          // 3
        kAXHelpAttribute,                 // 4
        kAXIdentifierAttribute,           // 5
        "AXPlaceholderValue",             // 6
        kAXEnabledAttribute,              // 7
        kAXPositionAttribute,             // 8
        kAXSizeAttribute,                 // 9
        kAXChildrenAttribute,             // 10
        kAXVisibleChildrenAttribute,      // 11
        "AXDOMClassList",                 // 12
        kAXURLAttribute,                  // 13
        kAXRoleDescriptionAttribute,      // 14
        kAXNumberOfCharactersAttribute,   // 15
        kAXTitleUIElementAttribute,       // 16
    ]

    private static let safeBatchCFAttributes: CFArray = safeBatchAttributes as CFArray

    private enum CachedOptionalString {
        case loaded(String?)
    }

    private let lock = NSLock()
    private let perElementTimeoutSeconds: Float
    private var attributeCache: [AXElementKey: AXNodeAttributes] = [:]
    private var actionCache: [AXElementKey: [String]] = [:]
    private var settableCache: [AXElementKey: Bool] = [:]
    private var rawTextValueCache: [AXElementKey: CachedOptionalString] = [:]

    public init(perElementTimeoutSeconds: Float = 0.1) {
        self.perElementTimeoutSeconds = perElementTimeoutSeconds
    }

    public var cachedNodeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return attributeCache.count
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        attributeCache.removeAll()
        actionCache.removeAll()
        settableCache.removeAll()
        rawTextValueCache.removeAll()
    }

    /// Reads and caches all safe metadata attributes for `element` in one batched IPC call.
    /// Never requests `AXValue` or `AXSelectedText`.
    public func attributes(for element: AXUIElement) -> AXNodeAttributes {
        let key = AXElementKey(element: element)
        lock.lock()
        if let cached = attributeCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        AXUIElementSetMessagingTimeout(element, perElementTimeoutSeconds)
        let fetched = Self.fetchSafeBatchAttributes(for: element)

        lock.lock()
        attributeCache[key] = fetched
        lock.unlock()
        return fetched
    }

    /// Reads and caches `AXUIElementCopyActionNames` for `element`.
    public func actions(for element: AXUIElement) -> [String] {
        let key = AXElementKey(element: element)
        lock.lock()
        if let cached = actionCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        AXUIElementSetMessagingTimeout(element, perElementTimeoutSeconds)
        var rawNames: CFArray?
        let list: [String]
        if AXUIElementCopyActionNames(element, &rawNames) == .success,
           let names = rawNames as? [String] {
            list = names
        } else {
            list = []
        }

        lock.lock()
        actionCache[key] = list
        lock.unlock()
        return list
    }

    /// True if `element` exposes `AXPress`.
    public func canPress(for element: AXUIElement) -> Bool {
        actions(for: element).contains(kAXPressAction)
    }

    /// True if `element`'s `AXValue` attribute is settable AND `element` is NOT a secure field.
    public func canSetValue(for element: AXUIElement) -> Bool {
        let attrs = attributes(for: element)
        guard !attrs.isSecure else { return false }

        let key = AXElementKey(element: element)
        lock.lock()
        if let cached = settableCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        AXUIElementSetMessagingTimeout(element, perElementTimeoutSeconds)
        var settable: DarwinBoolean = false
        let result = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue

        lock.lock()
        settableCache[key] = result
        lock.unlock()
        return result
    }

    /// Reads `AXValue` as a raw string (treating `.noValue` as `""`) ONLY after confirming via
    /// the cached safe metadata batch that `element` is NOT an `AXSecureTextField`.
    public func safeRawTextValue(for element: AXUIElement) -> String? {
        let attrs = attributes(for: element)
        guard AXSecureFieldGate.allowsValueRead(role: attrs.role, subrole: attrs.subrole) else {
            return nil
        }

        let key = AXElementKey(element: element)
        lock.lock()
        if case let .loaded(cached) = rawTextValueCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        AXUIElementSetMessagingTimeout(element, perElementTimeoutSeconds)
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &raw)
        let decoded: String?
        if status == .noValue {
            decoded = ""
        } else if status == .success {
            decoded = Self.decodeString(raw)
        } else {
            decoded = nil
        }

        lock.lock()
        rawTextValueCache[key] = .loaded(decoded)
        lock.unlock()
        return decoded
    }

    /// Reads `AXValue` as a non-nil string ONLY after confirming via the cached safe metadata
    /// batch that `element` is NOT an `AXSecureTextField`. Returns `nil` for empty/missing values
    /// when `treatEmptyAsNil` is `true`.
    public func safeStringValue(for element: AXUIElement, treatEmptyAsNil: Bool = false) -> String? {
        guard let value = safeRawTextValue(for: element) else { return nil }
        if treatEmptyAsNil && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return value
    }

    // MARK: - Batched IPC Decoding

    private static func fetchSafeBatchAttributes(for element: AXUIElement) -> AXNodeAttributes {
        var rawValues: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            element,
            safeBatchCFAttributes,
            [],
            &rawValues
        )

        if status == .success, let array = rawValues {
            let count = CFArrayGetCount(array)
            func slot(_ index: Int) -> AnyObject? {
                guard index < count, let ptr = CFArrayGetValueAtIndex(array, index) else { return nil }
                let obj = Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
                if isUnavailableSlot(obj) { return nil }
                return obj
            }

            let role = decodeString(slot(0))
            let subrole = decodeString(slot(1))
            let position = decodePoint(slot(8))
            let size = decodeSize(slot(9))
            let frame: CGRect
            if let position, let size {
                frame = CGRect(origin: position, size: size)
            } else {
                frame = .zero
            }

            // If this element is a secure text field, scrub label/placeholder/children metadata
            // immediately so no password-adjacent details leak downstream.
            if AXSecureFieldGate.isSecureTextField(role: role, subrole: subrole) {
                return AXNodeAttributes(
                    role: role,
                    subrole: subrole,
                    isEnabled: decodeBool(slot(7)),
                    frame: frame
                )
            }

            return AXNodeAttributes(
                role: role,
                subrole: subrole,
                title: decodeString(slot(2)),
                description: decodeString(slot(3)),
                help: decodeString(slot(4)),
                identifier: decodeString(slot(5)),
                placeholderValue: decodeString(slot(6)),
                isEnabled: decodeBool(slot(7)),
                frame: frame,
                children: decodeElements(slot(10)),
                visibleChildren: decodeElements(slot(11)),
                domClassList: decodeStringArray(slot(12)),
                url: decodeString(slot(13)),
                roleDescription: decodeString(slot(14)),
                numberOfCharacters: decodeInt(slot(15)),
                titleUIElement: decodeElement(slot(16))
            )
        }

        // Some legacy/non-standard bridges return .notImplemented or .attributeUnsupported
        // for CopyMultipleAttributeValues; fall back to individual safe attribute reads.
        if status == .notImplemented || status == .attributeUnsupported {
            return fetchFallbackSafeAttributes(for: element)
        }

        return AXNodeAttributes()
    }

    private static func fetchFallbackSafeAttributes(for element: AXUIElement) -> AXNodeAttributes {
        func copy(_ attr: String) -> AnyObject? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attr as CFString, &raw) == .success,
                  let raw else { return nil }
            return raw
        }

        let role = decodeString(copy(kAXRoleAttribute))
        let subrole = decodeString(copy(kAXSubroleAttribute))
        let position = decodePoint(copy(kAXPositionAttribute))
        let size = decodeSize(copy(kAXSizeAttribute))
        let frame = (position != nil && size != nil) ? CGRect(origin: position!, size: size!) : .zero

        if AXSecureFieldGate.isSecureTextField(role: role, subrole: subrole) {
            return AXNodeAttributes(role: role, subrole: subrole, frame: frame)
        }

        return AXNodeAttributes(
            role: role,
            subrole: subrole,
            title: decodeString(copy(kAXTitleAttribute)),
            description: decodeString(copy(kAXDescriptionAttribute)),
            help: decodeString(copy(kAXHelpAttribute)),
            identifier: decodeString(copy(kAXIdentifierAttribute)),
            placeholderValue: decodeString(copy("AXPlaceholderValue")),
            isEnabled: decodeBool(copy(kAXEnabledAttribute)),
            frame: frame,
            children: decodeElements(copy(kAXChildrenAttribute)),
            visibleChildren: decodeElements(copy(kAXVisibleChildrenAttribute)),
            domClassList: decodeStringArray(copy("AXDOMClassList")),
            url: decodeString(copy(kAXURLAttribute)),
            roleDescription: decodeString(copy(kAXRoleDescriptionAttribute)),
            numberOfCharacters: decodeInt(copy(kAXNumberOfCharactersAttribute)),
            titleUIElement: decodeElement(copy(kAXTitleUIElementAttribute))
        )
    }

    // MARK: - Shared CFType Decoders

    static func isUnavailableSlot(_ value: AnyObject) -> Bool {
        let typeID = CFGetTypeID(value)
        if typeID == CFNullGetTypeID() { return true }
        if typeID == AXValueGetTypeID() {
            return AXValueGetType(value as! AXValue) == .axError
        }
        return false
    }

    static func decodeString(_ value: AnyObject?) -> String? {
        guard let value else { return nil }
        if let text = value as? String { return text }
        if CFGetTypeID(value) == CFURLGetTypeID() { return (value as! URL).absoluteString }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func decodeBool(_ value: AnyObject?) -> Bool? {
        guard let value else { return nil }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }

    static func decodeInt(_ value: AnyObject?) -> Int? {
        guard let value else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    static func decodePoint(_ value: AnyObject?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    static func decodeSize(_ value: AnyObject?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    static func decodeElement(_ value: AnyObject?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func decodeElements(_ value: AnyObject?) -> [AXUIElement] {
        guard let value else { return [] }
        if let list = value as? [AXUIElement] { return list }
        return []
    }

    static func decodeStringArray(_ value: AnyObject?) -> [String] {
        guard let value else { return [] }
        if let list = value as? [String] { return list }
        return []
    }
}
