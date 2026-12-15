import Foundation
import AppKit
import ApplicationServices
import SloppyComputerControl

/// A keyboard event has no delivery acknowledgement. Verify the inserted
/// range on the original control before returning a successful tool result.
@MainActor
enum DesktopTextEntry {
    struct Editor {
        let focused: () -> Bool
        let selection: () -> NSRange?
        let read: (NSRange) -> String?
        let replace: ((String) throws -> Void)?
        let post: (CGEvent) -> Void
    }

    static func insert(_ text: String, canContinue: () -> Bool) async throws {
        guard !text.isEmpty else { throw ComputerControlError.invalidArguments("Text is required.") }
        // Give the nonactivating Live panel a run-loop turn to resign focus.
        await Task.yield()
        try Task.checkCancellation()
        guard canContinue() else { throw CancellationError() }
        let editor = try currentEditor()
        try await insert(text, in: editor, canContinue: canContinue)
    }

    static func insert(_ text: String, in editor: Editor, canContinue: () -> Bool) async throws {
        try Task.checkCancellation()
        guard canContinue() else { throw CancellationError() }
        guard editor.focused(), let before = editor.selection(), before.location != NSNotFound,
              before.location >= 0, before.location <= Int.max - text.utf16.count else {
            throw ComputerControlError.operationFailed("No editable selection. Focus the destination field before typing.")
        }
        let range = NSRange(location: before.location, length: text.utf16.count)
        guard canContinue(), editor.focused() else { throw CancellationError() }
        if let replace = editor.replace {
            // Replace just the selection, preserving surrounding text. Never
            // retry via key events after a write with an uncertain outcome.
            try replace(text)
        } else {
            let input = DesktopComputerInput(post: editor.post)
            try await input.type(text) { canContinue() && editor.focused() }
        }
        for delay in [0, 30, 60, 120, 180] {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            try Task.checkCancellation()
            guard canContinue() else { throw CancellationError() }
            guard editor.focused() else { break }
            if let after = editor.selection(), after.location == NSMaxRange(range),
               editor.read(range) == text { return }
        }
        throw ComputerControlError.operationFailed(
            "Text insertion was not confirmed. Inspect the destination before retrying to avoid duplicate text."
        )
    }

    private static func currentEditor() throws -> Editor {
        let system = AXUIElementCreateSystemWide()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        func focusedElement() -> AXUIElement? {
            guard let value = attribute(kAXFocusedUIElementAttribute, of: system),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        var pid: pid_t = 0
        guard let field = focusedElement(), AXUIElementGetPid(field, &pid) == .success, pid > 0,
              pid != ownPID, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw ComputerControlError.operationFailed("Focus the destination app and its text field before typing.")
        }
        let processID = pid
        AXUIElementSetMessagingTimeout(field, 0.4)
        let role = attribute(kAXRoleAttribute, of: field) as? String
        let subrole = attribute(kAXSubroleAttribute, of: field) as? String
        let editable = attribute("AXEditable", of: field) as? Bool
        let protected = attribute("AXProtectedContent", of: field) as? Bool
        guard acceptsText(role: role, subrole: subrole, editable: editable, protected: protected) else {
            throw ComputerControlError.operationFailed("The focused control is not an editable, non-secure text field.")
        }

        var settable = DarwinBoolean(false)
        var replace: ((String) throws -> Void)?
        if AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable) == .success,
           settable.boolValue, !isWebEditor(field) {
            replace = { text in
                guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString,
                                                   text as CFString) == .success else {
                    throw ComputerControlError.operationFailed("The editor did not confirm replacement. Check the field before retrying.")
                }
            }
        }
        return Editor(
            focused: {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == processID,
                      let current = focusedElement() else { return false }
                return CFEqual(current, field)
            },
            selection: {
                guard let value = attribute(kAXSelectedTextRangeAttribute, of: field),
                      CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
                var range = CFRange()
                guard AXValueGetValue(value as! AXValue, .cfRange, &range),
                      range.location >= 0, range.length >= 0 else { return nil }
                return NSRange(location: range.location, length: range.length)
            },
            read: { range in
                var requested = CFRange(location: range.location, length: range.length)
                var value: CFTypeRef?
                if let parameter = AXValueCreate(.cfRange, &requested),
                   AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                               parameter, &value) == .success,
                   let string = value as? String { return string }
                guard let full = attribute(kAXValueAttribute, of: field) as? NSString,
                      NSMaxRange(range) <= full.length else { return nil }
                return full.substring(with: range)
            },
            replace: replace,
            post: { $0.postToPid(processID) }
        )
    }

    // WebKit can acknowledge AXSelectedText without editing a contenteditable
    // document. Use key events for web editors from the start, not as a retry.
    private static func isWebEditor(_ field: AXUIElement) -> Bool {
        var element = field
        for _ in 0..<24 {
            let role = attribute(kAXRoleAttribute, of: element) as? String
            if role == "AXWebArea" { return true }
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            guard let parent = attribute(kAXParentAttribute, of: element),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return false
    }

    static func acceptsText(role: String?, subrole: String?, editable: Bool?, protected: Bool?) -> Bool {
        guard protected != true, subrole != kAXSecureTextFieldSubrole, editable != false else { return false }
        return editable == true || role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
