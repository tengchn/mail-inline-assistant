import AppKit
import ApplicationServices

enum MailAnchorKind {
    case reading, compose
}

struct MailCardAnchor {
    let element: AXUIElement
    /// Visible part of this specific message body, in AppKit screen coordinates.
    let frame: CGRect
    let documentID: UUID?

    func matchesDocument(_ other: MailCardAnchor) -> Bool {
        if documentID != nil || other.documentID != nil { return documentID == other.documentID }
        return CFEqual(element, other.element)
    }

    /// Mail exposes a per-document x-webdoc UUID for its message WebKit view.
    static func documentID(from rawURL: URL?) -> UUID? {
        guard let url = rawURL, url.scheme?.lowercased() == "x-webdoc", let host = url.host else { return nil }
        return UUID(uuidString: host)
    }

    func buttonFrame(size: CGSize) -> CGRect? {
        MailAnchorLayout.button(in: frame, size: size)
    }
}

struct MailWindowAnchor {
    let window: AXUIElement
    let pid: pid_t
    let frame: CGRect
    let kind: MailAnchorKind
    let cards: [MailCardAnchor]
    let selectedRows: [AXUIElement]
    let viewerHasMessageList: Bool
}

/// AX uses the primary display's top left; AppKit uses its bottom left on every display.
enum MailAnchorLayout {
    static func cocoa(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }

    static func visiblePart(_ area: CGRect, on screens: [CGRect]) -> CGRect? {
        let intersections = screens.map { $0.intersection(area) }.filter { !$0.isNull && !$0.isEmpty }
        return intersections.max { $0.width * $0.height < $1.width * $1.height }
    }

    static func button(in frame: CGRect, size: CGSize) -> CGRect? {
        let inset: CGFloat = 6
        guard size.width > 0, size.height > 0,
              frame.width >= size.width + 2 * inset, frame.height >= size.height + 2 * inset else { return nil }
        return CGRect(x: floor(frame.maxX - inset - size.width), y: floor(frame.maxY - inset - size.height),
                      width: size.width, height: size.height)
    }
}

private enum MailAX {
    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func children(_ element: AXUIElement, _ name: String, limit: Int) -> [AXUIElement] {
        var list: CFArray?
        guard AXUIElementCopyAttributeValues(element, name as CFString, 0, limit, &list) == .success,
              let values = list as? [AnyObject] else { return [] }
        return values.compactMap { self.element($0) }
    }

    static func values(_ element: AXUIElement, _ names: [String]) -> [AnyObject] {
        var array: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &array) == .success,
              let values = array as? [AnyObject], values.count == names.count else { return [] }
        return values
    }

    static func rect(_ position: AnyObject, _ size: AnyObject) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        let p = position as! AXValue, s = size as! AXValue
        var origin = CGPoint.zero, dimensions = CGSize.zero
        guard AXValueGetType(p) == .cgPoint, AXValueGetType(s) == .cgSize,
              AXValueGetValue(p, .cgPoint, &origin), AXValueGetValue(s, .cgSize, &dimensions),
              origin.x.isFinite, origin.y.isFinite, dimensions.width.isFinite, dimensions.height.isFinite,
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }
}

private struct AnchorNode {
    let element: AXUIElement
    let clip: CGRect
    let conversation: Bool
    let messageList: Bool
    var messageCard: CGRect? = nil
}

/// A snapshot performs metadata-only reads on the frontmost Mail window. No title, value,
/// selected text, subject, address, or message contents are requested.
enum MailAnchorSource {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    @discardableResult
    static func requestPermission() -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    static func snapshot() -> MailWindowAnchor? {
        guard isTrusted, let running = NSWorkspace.shared.frontmostApplication,
              running.bundleIdentifier == "com.apple.mail", !running.isHidden else { return nil }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.18)
        guard let window = MailAX.element(MailAX.value(app, kAXFocusedWindowAttribute)) else { return nil }
        let info = MailAX.values(window, [kAXRoleAttribute, kAXSubroleAttribute, kAXMinimizedAttribute,
                                          kAXModalAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXIdentifierAttribute])
        guard info.count == 7, info[0] as? String == kAXWindowRole,
              (info[1] as? String).map({ $0 == kAXStandardWindowSubrole || $0 == kAXUnknownSubrole }) ?? true,
              (info[2] as? NSNumber)?.boolValue != true, (info[3] as? NSNumber)?.boolValue != true,
              let bounds = MailAX.rect(info[4], info[5]), bounds.width >= 220, bounds.height >= 145,
              let primaryTop = NSScreen.screens.first?.frame.maxY else { return nil }

        let frame = MailAnchorLayout.cocoa(bounds, primaryTop: primaryTop)
        let screens = NSScreen.screens.map(\.frame)
        guard MailAnchorLayout.visiblePart(frame, on: screens) != nil else { return nil }
        let identifier = (info[6] as? String ?? "").lowercased()
        var compose = identifier.contains("compose")
        var reader = identifier.contains("messageviewer") || identifier.contains("message viewer")
        var messageList = false
        var cards: [MailCardAnchor] = []
        var selectedRows: [AXUIElement] = []
        var hasSplitGroup = false
        var hasTable = false
        var sawSheet = false
        var visited = Set<AXUIElement>()
        var nodes = [AnchorNode(element: window, clip: bounds, conversation: false, messageList: false)]
        var index = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        while index < nodes.count, index < 600, ProcessInfo.processInfo.systemUptime < deadline {
            let entry = nodes[index]
            index += 1
            guard visited.insert(entry.element).inserted else { continue }
            let meta = MailAX.values(entry.element, [kAXRoleAttribute, kAXIdentifierAttribute, kAXPositionAttribute, kAXSizeAttribute])
            guard meta.count == 4, let role = meta[0] as? String else { continue }
            let id = (meta[1] as? String ?? "").lowercased()
            let rect = MailAX.rect(meta[2], meta[3])
            // The native card includes the header, even when the email is a single line.
            // Its outer scroll viewport is separate from the small web view inside it.
            let cardRect = id == "message_view" ? rect.map { $0.intersection(entry.clip) } : entry.messageCard
            let conversation = entry.conversation || id.contains("conversation_view") || id.contains("conversation_scroll") ||
                               id.contains("conversationview") || id.contains("messagecontainer") || id == "message_header" || id == "message_view"
            let list = entry.messageList || id.contains("messagelist") || id.contains("message_list") || id.contains("mailboxes")
            if role == kAXSheetRole { sawSheet = true; continue }
            if id == "compose_content" || id == "subject_row" || id == "mail.subjectfield" || id == "text_to" || id.contains("composewindow") ||
                id == "send:" || id == "sendlater:" || id == "togglecomposeformatinspectorbar:" { compose = true }
            if id == "reply_replyall_forward" || id == "archive_delete_junk" || id == "replymessage:" ||
                id == "replyallmessage:" || id == "movemessagesfromtoolbar:" || id == "message_header" ||
                id == "message_header_divider" || id.contains("messageviewer") || conversation { reader = true }
            if list || id == "showcomposewindow:" { messageList = true }
            if role == kAXSplitGroupRole { hasSplitGroup = true }
            if role == kAXTableRole || role == kAXOutlineRole { hasTable = true }

            var clip = entry.clip
            if role == kAXScrollAreaRole || role == kAXSplitGroupRole || role == kAXCellRole || role == kAXRowRole || role == kAXListRole {
                if let rect { clip = clip.intersection(rect) }
                if clip.isNull || clip.isEmpty { continue }
            }
            if role == "AXWebArea" {
                // Treat the topmost exposed web document as the message. Never descend into its HTML,
                // even if an email contains frames, forms or elements with Mail-like identifiers.
                if let rect, rect.intersects(clip) {
                    var area = cardRect ?? clip.intersection(rect)
                    if cardRect != nil, area.height > 72 {
                        area.origin.y += 23
                        area.size.height -= 23
                    }
                    if let visible = MailAnchorLayout.visiblePart(MailAnchorLayout.cocoa(area, primaryTop: primaryTop), on: screens),
                       visible.width >= 100, visible.height >= 26 {
                        let url = MailAX.value(entry.element, kAXURLAttribute) as? URL
                        cards.append(MailCardAnchor(element: entry.element, frame: visible,
                                                    documentID: MailCardAnchor.documentID(from: url)))
                    }
                }
                continue
            }

            let kids: [AXUIElement]
            switch role {
            case kAXTableRole, kAXOutlineRole:
                if !conversation { selectedRows += MailAX.children(entry.element, kAXSelectedRowsAttribute, limit: 24) }
                // A message list and mailbox sidebar can have tens of thousands of rows.
                // The card's web document is in the viewing pane, not behind each inbox row.
                if !conversation && (list || role == kAXOutlineRole ||
                    rect.map { $0.maxX < bounds.minX + 0.8 * bounds.width } == true) { continue }
                kids = MailAX.children(entry.element, kAXVisibleRowsAttribute, limit: 24)
            case kAXStaticTextRole, kAXTextFieldRole, kAXTextAreaRole, kAXButtonRole, kAXMenuButtonRole,
                 kAXPopUpButtonRole, kAXCheckBoxRole, kAXImageRole, kAXMenuRole, kAXMenuBarRole,
                 kAXScrollBarRole, kAXSliderRole, "AXLink": continue
            default:
                kids = MailAX.children(entry.element, kAXChildrenAttribute, limit: 90)
            }
            for child in kids {
                nodes.append(AnchorNode(element: child, clip: clip, conversation: conversation, messageList: list, messageCard:cardRect))
            }
        }

        guard !sawSheet, !running.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier,
              let now = MailAX.element(MailAX.value(app, kAXFocusedWindowAttribute)), CFEqual(now, window) else { return nil }
        let mailboxLayout = hasSplitGroup && hasTable
        // Don't project controls on Mail's account-authentication, settings or utility windows.
        guard compose || reader || (mailboxLayout && !cards.isEmpty) else { return nil }
        cards.sort { $0.frame.maxY > $1.frame.maxY }
        return MailWindowAnchor(window: window, pid: running.processIdentifier, frame: frame,
                                kind: compose ? .compose : .reading, cards: compose ? [] : cards,
                                selectedRows: selectedRows, viewerHasMessageList: messageList || mailboxLayout)
    }
}
