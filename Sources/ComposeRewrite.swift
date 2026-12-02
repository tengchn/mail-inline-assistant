import AppKit
import ApplicationServices

private struct ComposeEditError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct ComposeSelection {
    let text: String
    fileprivate let pid: pid_t
    fileprivate let window: AXUIElement
    fileprivate let editor: AXUIElement
    fileprivate let position: ComposeTextPosition?
    var canReplace: Bool { position != nil }
}

enum ComposeTextPosition: Equatable {
    case characters(location: Int, length: Int)
    case markers(start: Data, end: Data)
}

enum ComposeRewrite {
    private static let selectBody = "请在 Mail 的写信窗口中选中要润色的正文，再点「Run」。"
    private static let changed = "草稿、选区或原文已改变。请重新选择要润色的文字，或复制预览后自行粘贴。"
    private static let copyInstead = "Mail 暂时无法替换此处的文字。你可以复制预览，粘贴到草稿。"
    private static let mailID = "com.apple.mail"

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func role(_ element: AXUIElement) -> String {
        attribute(element, kAXRoleAttribute) as? String ?? ""
    }

    private static func children(_ node: AXUIElement) -> [AXUIElement] {
        attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func isSettable(_ node: AXUIElement, _ name: String) -> Bool {
        var enabled: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(node, name as CFString, &enabled) == .success && enabled.boolValue
    }

    private static func parameter(_ node: AXUIElement, _ key: String, _ value: CFTypeRef) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(node, key as CFString, value, &result) == .success else { return nil }
        return result
    }

    private static func textRange(_ node: AXUIElement) -> ComposeTextPosition? {
        guard let raw = attribute(node, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        var range = CFRange()
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range), range.location >= 0, range.length > 0 else { return nil }
        return .characters(location: range.location, length: range.length)
    }

    private static func markerBytes(_ marker: AXTextMarker) -> Data? {
        let length = AXTextMarkerGetLength(marker)
        guard length > 0 else { return nil }
        return Data(bytes: AXTextMarkerGetBytePtr(marker), count: length)
    }

    private static func selected(_ editor: AXUIElement) -> (text: String, position: ComposeTextPosition?)? {
        if let text = attribute(editor, kAXSelectedTextAttribute) as? String, !text.isEmpty,
           let position = textRange(editor) { return (text, position) }
        if let raw = attribute(editor, kAXSelectedTextMarkerRangeAttribute), CFGetTypeID(raw) == AXTextMarkerRangeGetTypeID() {
            let range = raw as! AXTextMarkerRange
            if let text = parameter(editor, kAXStringForTextMarkerRangeParameterizedAttribute, range) as? String, !text.isEmpty,
               let start = markerBytes(AXTextMarkerRangeCopyStartMarker(range)), let end = markerBytes(AXTextMarkerRangeCopyEndMarker(range)) {
                return (text, .markers(start: start, end: end))
            }
        }
        guard let text = attribute(editor, kAXSelectedTextAttribute) as? String, !text.isEmpty else { return nil }
        return (text, nil)
    }

    private static func hasComposeControls(_ window: AXUIElement) -> Bool {
        // Inspect only Mail's native window chrome. Never use a received message's HTML
        // identifiers as evidence that its viewer is an editable draft.
        var pending = children(window)
        var index = 0
        while index < pending.count, index < 160 {
            let node = pending[index]
            index += 1
            let nodeRole = role(node)
            if nodeRole == "AXWebArea" { continue }
            let id = (attribute(node, kAXIdentifierAttribute) as? String ?? "").lowercased()
            if ["compose_content", "subject_row", "text_to", "mail.subjectfield", "send:", "sendlater:", "togglecomposeformatinspectorbar:"].contains(id) { return true }
            if [kAXGroupRole, kAXToolbarRole, kAXSplitGroupRole, kAXScrollAreaRole, "AXLayoutArea"].contains(nodeRole) {
                pending += children(node)
            }
        }
        return false
    }

    static func hasNativeBodyID(_ roles: [String], identifiers: [String]) -> Bool {
        let outerDocument = roles.lastIndex(of: "AXWebArea") ?? -1
        return identifiers.enumerated().contains { index, identifier in index > outerDocument && identifier == "compose_content" }
    }

    static func excludesBody(_ roles: [String], identifiers: [String]) -> Bool {
        let headers = ["text_to", "text_cc", "text_bcc", "text_reply", "text_subject", "subject_row", "to_row"]
        return identifiers.contains(where: headers.contains) ||
            roles.contains(where: [kAXTextFieldRole, kAXComboBoxRole, kAXToolbarRole, kAXSheetRole].contains)
    }

    static func capture() throws -> ComposeSelection {
        guard let selection = try currentSelection(in: nil) else { throw ComposeEditError(selectBody) }
        return selection
    }

    /// A nil result allows showing the last preview in this draft without a replacement action.
    static func captureIfSelected(in window: AXUIElement) throws -> ComposeSelection? {
        try currentSelection(in: window)
    }

    private static func currentSelection(in expectedWindow: AXUIElement?) throws -> ComposeSelection? {
        guard AXIsProcessTrusted() else { throw ComposeEditError("请在「系统设置 → 隐私与安全性 → 辅助功能」中允许邮件助手访问，然后重试。") }
        guard let mail = NSRunningApplication.runningApplications(withBundleIdentifier: mailID).first,
              let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              foreground == mail.processIdentifier || foreground == getpid() else { throw ComposeEditError(selectBody) }
        let app = AXUIElementCreateApplication(mail.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let window = element(app, kAXFocusedWindowAttribute),
              expectedWindow.map({ CFEqual($0, window) }) ?? true else { throw ComposeEditError(selectBody) }
        guard let focus = element(app, kAXFocusedUIElementAttribute) else { return nil }
        var chain = [AXUIElement]()
        var next: AXUIElement? = focus
        while let node = next, chain.count < 24, !CFEqual(node, window), !chain.contains(where: { CFEqual($0, node) }) {
            chain.append(node)
            next = element(node, kAXParentAttribute)
        }
        let editorWindow = element(focus, kAXWindowAttribute)
        guard editorWindow.map({ CFEqual($0, window) }) == true || next.map({ CFEqual($0, window) }) == true else { throw ComposeEditError(selectBody) }
        let roles = chain.map(role)
        let ids = chain.map { attribute($0, kAXIdentifierAttribute) as? String ?? "" }
        let hasBodyID = hasNativeBodyID(roles, identifiers: ids)
        let windowID = (attribute(window, kAXIdentifierAttribute) as? String ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        let hasComposeWindow = windowID.contains("composewindow")
        guard hasBodyID || hasComposeWindow || hasComposeControls(window) else { throw ComposeEditError(selectBody) }
        guard !excludesBody(roles, identifiers: ids) else { return nil }
        for (index, editor) in chain.enumerated() where roles[index] == kAXTextAreaRole || roles[index] == "AXWebArea" {
            let editable = (attribute(editor, "AXEditable") as? Bool) == true || isSettable(editor, kAXSelectedTextAttribute) || isSettable(editor, kAXValueAttribute)
            // The body is Mail's WebKit document. Compose-window proof above excludes received mail.
            guard hasBodyID || editable || roles[index] == "AXWebArea" else { continue }
            guard let value = selected(editor) else { continue }
            guard !value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ComposeEditError(selectBody) }
            guard !value.text.contains("\u{FFFC}") else { throw ComposeEditError("选区含有附件或内嵌对象。请只选中文字，再点「Run」。") }
            return ComposeSelection(text: value.text, pid: mail.processIdentifier, window: window, editor: editor, position: value.position)
        }
        return nil
    }

    static func replacementText(_ preview: String, for original: String) throws -> String {
        let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ComposeEditError("没有可替换的文字。") }
        let leading = original.prefix(while: { $0.isWhitespace })
        let trailing = String(original.reversed().prefix(while: { $0.isWhitespace }).reversed())
        return leading + trimmed + trailing
    }

    static func sameTextAndPosition(_ previous: String, _ current: String, _ old: ComposeTextPosition?, _ new: ComposeTextPosition?) -> Bool {
        old != nil && old == new && previous.utf8.elementsEqual(current.utf8)
    }

    private static func validate(_ original: ComposeSelection) throws {
        guard let current = try? capture(), current.pid == original.pid, CFEqual(current.window, original.window), CFEqual(current.editor, original.editor),
              sameTextAndPosition(original.text, current.text, original.position, current.position) else { throw ComposeEditError(changed) }
    }

    static func apply(_ preview: String, to selection: ComposeSelection) throws {
        let text = try replacementText(preview, for: selection.text)
        guard selection.canReplace else { throw ComposeEditError(copyInstead) }
        try validate(selection)
        if isSettable(selection.editor, kAXSelectedTextAttribute) {
            let result = AXUIElementSetAttributeValue(selection.editor, kAXSelectedTextAttribute as CFString, text as CFString)
            guard result == .success else { throw ComposeEditError("Mail 没有确认替换。请先检查草稿，预览仍可复制。") }
            return
        }
        try pasteIntoSelection(text, selection)
    }

    private static func pasteMenuItem(in app: AXUIElement) -> AXUIElement? {
        guard let menuBar = element(app, kAXMenuBarAttribute) else { return nil }
        for item in children(menuBar) {
            for menu in children(item) where role(menu) == kAXMenuRole {
                let commands = children(menu)
                // Standard Edit menu contains Cut and Paste. Identify commands independent of language.
                guard commands.contains(where: { isCommand($0, letter: "X") }) else { continue }
                if let paste = commands.first(where: { isCommand($0, letter: "V") }), (attribute(paste, kAXEnabledAttribute) as? Bool) == true { return paste }
            }
        }
        return nil
    }

    private static func isCommand(_ item: AXUIElement, letter: String) -> Bool {
        (attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == letter && (attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int) == 0
    }

    private static func pasteIntoSelection(_ text: String, _ selection: ComposeSelection) throws {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == selection.pid else { throw ComposeEditError("请回到原来的 Mail 草稿，保留选区后再点「替换」，或复制预览。") }
        let board = NSPasteboard.general
        let originalChange = board.changeCount
        let originals = try clipboardItems(board)
        let transient = NSPasteboardItem()
        guard transient.setString(text, forType: .string),
              transient.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) else { throw ComposeEditError(copyInstead) }
        guard board.changeCount == originalChange else { throw ComposeEditError(copyInstead) }
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([transient]) else {
            if !originals.isEmpty { board.writeObjects(originals) }
            throw ComposeEditError(copyInstead)
        }
        let staged = board.changeCount
        defer {
            // A concurrent user copy takes precedence over our saved pasteboard.
            if board.changeCount == staged {
                board.clearContents()
                if !originals.isEmpty { board.writeObjects(originals) }
            }
        }
        let app = AXUIElementCreateApplication(selection.pid)
        guard let paste = pasteMenuItem(in: app) else { throw ComposeEditError(copyInstead) }
        try validate(selection)
        guard board.changeCount == staged, NSWorkspace.shared.frontmostApplication?.processIdentifier == selection.pid else { throw ComposeEditError(changed) }
        guard AXUIElementPerformAction(paste, kAXPressAction as CFString) == .success else { throw ComposeEditError("Mail 没有确认粘贴，请检查草稿后再操作。") }
        // Mail may read its pasteboard after AXPress returns. Wait for its selection to advance.
        let deadline = Date().addingTimeInterval(2)
        repeat {
            Thread.sleep(forTimeInterval: 0.025)
            guard let current = selected(selection.editor),
                  sameTextAndPosition(selection.text, current.text, selection.position, current.position) else { return }
        } while Date() < deadline
        throw ComposeEditError("已请求 Mail 粘贴，请检查草稿中的文字。预览仍可复制。")
    }

    private static func clipboardItems(_ board: NSPasteboard) throws -> [NSPasteboardItem] {
        var copies = [NSPasteboardItem]()
        guard let items = board.pasteboardItems else {
            if board.types?.isEmpty == false { throw ComposeEditError(copyInstead) }
            return []
        }
        for item in items {
            let copy = NSPasteboardItem()
            let types = item.types
            guard !types.isEmpty, !types.contains(where: { $0.rawValue == "org.nspasteboard.ConcealedType" || $0.rawValue.localizedCaseInsensitiveContains("promise") }) else { throw ComposeEditError(copyInstead) }
            for type in types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else { throw ComposeEditError(copyInstead) }
            }
            copies.append(copy)
        }
        return copies
    }
}
