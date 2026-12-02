import ApplicationServices
import Foundation

struct MailBodyNode {
    let role: String
    var subrole = ""
    var value = ""
    var label = ""
    var link = ""
    var editable = false
    var children: [MailBodyNode] = []
}

enum MailCardText {
    enum ReadError: LocalizedError {
        case wrongElement, unavailable, ambiguous, incomplete, empty

        var errorDescription: String? {
            switch self {
            case .wrongElement, .ambiguous:
                return "无法确定按钮对应的单封邮件。请单独打开这封邮件后再试。"
            case .unavailable:
                return "邮件正文暂时不可用。请展开邮件，等正文显示后再试。"
            case .incomplete:
                return "无法完整读取这封邮件。请单独打开它后再试。"
            case .empty:
                return "这封邮件没有可读取的文字正文。"
            }
        }
    }

    // The caller supplies the web area of the clicked message. Do not traverse its
    // parent, siblings, linked elements, Mail's global selection, or window tree.
    static func read(from element: AXUIElement) throws -> String {
        var seen = Set<AXUIElement>()
        guard let tree = try snapshot(element, depth: 0, seen: &seen) else { throw ReadError.unavailable }
        // AXStartTextMarker and AXEndTextMarker refer to the entire WebKit document.
        // A range for this exact element keeps extraction inside the clicked card.
        let range = parameter(element, "AXTextMarkerRangeForUIElement", element)
        let renderedText = range.flatMap { parameter(element, "AXStringForTextMarkerRange", $0) as? String }
        return try body(of: tree, renderedText: renderedText)
    }

    private static func parameter(_ element: AXUIElement, _ attribute: String, _ argument: CFTypeRef) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, argument, &result) == .success
        else { return nil }
        return result
    }

    private static let attributes = [
        "AXRole", "AXSubrole", "AXValue", "AXTitle", "AXDescription", "AXURL",
        "AXEditable", "AXChildren", "AXElementBusy", "AXLoaded"
    ] as CFArray

    private static func snapshot(_ element: AXUIElement, depth: Int, seen: inout Set<AXUIElement>) throws -> MailBodyNode? {
        guard depth <= 65, seen.count < 6000 else { throw ReadError.incomplete }
        guard seen.insert(element).inserted else { return nil }
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &result) == .success,
              let fields = result as? [AnyObject], fields.count == CFArrayGetCount(attributes),
              let role = fields[0] as? String else { throw ReadError.unavailable }
        guard depth > 0 || role == "AXWebArea" else { throw ReadError.wrongElement }
        var node = MailBodyNode(role: role)
        node.subrole = fields[1] as? String ?? ""
        node.editable = (fields[6] as? NSNumber)?.boolValue == true
        try validate(node, isRoot: depth == 0)
        if role == "AXWebArea" && ((fields[8] as? NSNumber)?.boolValue == true || (fields[9] as? NSNumber)?.boolValue == false) {
            throw ReadError.unavailable
        }
        if ignored.contains(role) { return node }
        if let value = fields[2] as? NSAttributedString { node.value = value.string }
        else { node.value = fields[2] as? String ?? "" }
        node.label = [fields[3], fields[4]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
        if role == "AXLink" { node.link = (fields[5] as? URL)?.absoluteString ?? fields[5] as? String ?? "" }
        if let children = fields[7] as? [AXUIElement] {
            for child in children {
                if let childNode = try snapshot(child, depth: depth + 1, seen: &seen) { node.children.append(childNode) }
            }
        } else if CFGetTypeID(fields[7]) == AXValueGetTypeID() {
            let axValue = fields[7] as! AXValue
            var reason = AXError.success
            if AXValueGetType(axValue) == .axError, AXValueGetValue(axValue, .axError, &reason),
               reason != .noValue && reason != .attributeUnsupported { throw ReadError.incomplete }
        }
        return node
    }

    private static let ignored: Set<String> = [
        "AXButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXScrollBar",
        "AXMenu", "AXMenuItem", "AXToolbar", "AXProgressIndicator", "AXImage", "AXColumn"
    ]

    private static func validate(_ node: MailBodyNode, isRoot: Bool) throws {
        if isRoot && node.role != "AXWebArea" { throw ReadError.wrongElement }
        if (!isRoot && node.role == "AXWebArea") || node.editable ||
            ["AXTextArea", "AXTextField", "AXComboBox", "AXWindow", "AXApplication"].contains(node.role) {
            throw ReadError.ambiguous
        }
    }

    static func body(of root: MailBodyNode, renderedText: String?) throws -> String {
        try validate(root, isRoot: true)
        let fallback = try fragments(root, isRoot: true)
        if let text = renderedText, let normalized = clean(text) { return normalized }
        guard let normalized = clean(fallback) else { throw ReadError.empty }
        return normalized
    }

    private static func clean(_ text: String) -> String? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{fffc}", with: " ")
            .replacingOccurrences(of: "\u{200b}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    private static let blockRoles: Set<String> = [
        "AXHeading", "AXParagraph", "AXList", "AXListItem", "AXRow", "AXTable",
        "AXBlockQuote", "AXArticle", "AXSection", "AXLandmarkRegion"
    ]

    private static func fragments(_ node: MailBodyNode, isRoot: Bool = false) throws -> String {
        try validate(node, isRoot: isRoot)
        if ignored.contains(node.role) { return "" }
        var parts: [(node: MailBodyNode, text: String)] = []
        for child in node.children {
            let text = try fragments(child)
            if !text.isEmpty { parts.append((child, text)) }
        }
        if !parts.isEmpty {
            // Parent/link text is often the concatenation of all descendant leaves.
            var text = parts[0].text
            for index in 1..<parts.count {
                let last = parts[index - 1], next = parts[index]
                let block = blockRoles.contains(last.node.role) || blockRoles.contains(next.node.role)
                    || blockRoles.contains(last.node.subrole) || blockRoles.contains(next.node.subrole)
                    || (last.node.role == "AXGroup" && next.node.role == "AXGroup")
                if last.node.role == "AXCell" && next.node.role == "AXCell" { text += "\t" }
                else if block && !text.hasSuffix("\n") && !next.text.hasPrefix("\n") { text += "\n" }
                else if let left = text.last, let right = next.text.first,
                        left.isASCII && right.isASCII && (left.isLetter || left.isNumber) && (right.isLetter || right.isNumber) { text += " " }
                text += next.text
            }
            return text
        }
        if ["AXLineBreak", "AXNewLine"].contains(node.role) { return "\n" }
        if !node.value.isEmpty { return node.value }
        if node.role == "AXStaticText" || node.role == "AXHeading" { return node.label }
        if node.role == "AXLink" { return node.label.isEmpty ? node.link : node.label }
        return ""
    }
}
