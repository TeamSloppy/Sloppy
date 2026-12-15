#if os(macOS)
import Foundation
import AppKit
import ApplicationServices
import SloppyComputerControl

/// Scoped to the frontmost app's focused window. No global keyboard or mouse events.
final class MacForm: VisualFormSurface {
    private let app: AXUIElement
    private let window: AXUIElement
    private let pid: pid_t
    private var controls: [String: AXUIElement] = [:]
    private var remainingNodes = 512
    var fields: [String] { controls.keys.sorted() }

    init(bundleID: String) throws {
        guard AXIsProcessTrusted() else {
            throw ComputerControlError.permissionDenied("Accessibility permission is required for the local executor.")
        }
        guard let owner = NSWorkspace.shared.frontmostApplication, owner.bundleIdentifier == bundleID else {
            throw ComputerControlError.operationFailed("The requested app must be in front.")
        }
        pid = owner.processIdentifier
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let focused = Self.element(app, kAXFocusedWindowAttribute) else {
            throw ComputerControlError.operationFailed("No focused window.")
        }
        window = focused
        try visit(window, depth: 0)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(node, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func label(_ node: AXUIElement) -> String? {
        guard attribute(node, kAXRoleAttribute) as? String == kAXTextFieldRole,
              attribute(node, kAXEnabledAttribute) as? Bool == true else { return nil }
        // Plain fields can have no subrole. A timeout is not evidence that a
        // field is plain, so skip it before reading AXValue.
        var subrole: CFTypeRef?
        switch AXUIElementCopyAttributeValue(node, kAXSubroleAttribute as CFString, &subrole) {
        case .success:
            guard let name = subrole as? String, name != kAXSecureTextFieldSubrole else { return nil }
        case .attributeUnsupported, .noValue:
            break
        default:
            return nil
        }
        var writable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &writable) == .success,
              writable.boolValue else { return nil }
        for name in [kAXTitleAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute] {
            if let value = attribute(node, name) as? String, !value.isEmpty, value.utf8.count <= 96 {
                return value
            }
        }
        return nil
    }

    private func visit(_ node: AXUIElement, depth: Int) throws {
        remainingNodes -= 1
        guard remainingNodes >= 0, depth <= 24 else {
            throw ComputerControlError.operationFailed("Window exceeds local inspection limits.")
        }
        if let name = Self.label(node) {
            guard controls[name] == nil else {
                throw ComputerControlError.invalidArguments("Ambiguous field labels in the window.")
            }
            controls[name] = node
        }
        let attribute = kAXChildrenAttribute as CFString
        let children = try Self.children(limit: remainingNodes) { count in
            AXUIElementGetAttributeValueCount(node, attribute, &count)
        } copy: { count, values in
            AXUIElementCopyAttributeValues(node, attribute, 0, count, &values)
        }
        for child in children { try visit(child, depth: depth + 1) }
    }

    static func children(
        limit: Int, size: (inout Int) -> AXError, copy: (Int, inout CFArray?) -> AXError
    ) throws -> [AXUIElement] {
        var count = 0
        let status = size(&count)
        if status == .attributeUnsupported || status == .noValue { return [] }
        guard status == .success, count >= 0, count <= limit else {
            throw ComputerControlError.operationFailed("Cannot inspect the window within local limits.")
        }
        // AppKit rejects index zero on an empty AXChildren array.
        guard count > 0 else { return [] }
        var values: CFArray?
        guard copy(count, &values) == .success, let children = values as? [AXUIElement],
              children.count == count else {
            throw ComputerControlError.operationFailed("Could not inspect the complete window.")
        }
        return children
    }

    private func resolve(_ field: String) throws -> AXUIElement {
        guard let node = controls[field], Self.label(node) == field,
              let container = Self.element(node, kAXWindowAttribute), CFEqual(container, window),
              let focused = Self.element(app, kAXFocusedWindowAttribute), CFEqual(focused, window),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw ComputerControlError.operationFailed("Target changed. Stopped the plan.")
        }
        return node
    }

    func target(_ field: String) throws -> CGPoint {
        let node = try resolve(field)
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = Self.attribute(node, kAXPositionAttribute),
              let dimensions = Self.attribute(node, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else {
            throw ComputerControlError.operationFailed("No frame for the target field.")
        }
        return AgentPointerOverlay.appKitPoint(CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2))
    }

    func read(_ field: String) throws -> String {
        guard let value = Self.attribute(try resolve(field), kAXValueAttribute) as? String else {
            throw ComputerControlError.operationFailed("Cannot verify the target field.")
        }
        return value
    }

    func write(_ edit: Edit) throws {
        let node = try resolve(edit.field)
        guard Self.attribute(node, kAXValueAttribute) as? String == "",
              AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, edit.text as CFString) == .success else {
            throw ComputerControlError.operationFailed("Field update rejected.")
        }
    }
}
#endif
