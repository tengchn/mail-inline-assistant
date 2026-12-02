import AppKit

private final class SetupMark: NSView {
    private let nib = NSImage(named:"MailMenuTemplate") ?? NSImage(systemSymbolName:"pencil.tip", accessibilityDescription:nil)

    override func draw(_ dirtyRect: NSRect) {
        if InlineTheme.current == .green {
            NSApp.applicationIconImage?.draw(in:bounds)
            return
        }
        let tile = bounds.insetBy(dx:3,dy:3)
        MailPalette.current.button.setFill()
        NSBezierPath(roundedRect:tile, xRadius:10, yRadius:10).fill()
        guard let nib else { return }
        let glyph = NSImage(size:nib.size, flipped:false) { rect in
            nib.draw(in:rect)
            MailPalette.current.buttonInk.setFill()
            rect.fill(using:.sourceIn)
            return true
        }
        glyph.draw(in:tile.insetBy(dx:7,dy:7))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class SetupWindow: NSObject {
    private var window: NSWindow!
    private let icon = SetupMark()
    private let title = NSTextField(wrappingLabelWithString:"")
    private let descriptionText = NSTextField(wrappingLabelWithString:"")
    private var primary: NSButton!
    private var trusted = false
    private var requested = false

    override init() {
        super.init()
        let view = NSView()
        title.font = .systemFont(ofSize:21, weight:.semibold)
        descriptionText.font = .systemFont(ofSize:14)
        primary = NSButton(title:"打开辅助功能设置", target:self, action:#selector(activate))
        primary.bezelStyle = .rounded; primary.keyEquivalent = "\r"
        let stack = NSStackView(views:[icon, title, descriptionText, primary])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant:42),
            icon.heightAnchor.constraint(equalToConstant:42),
            stack.leadingAnchor.constraint(equalTo:view.leadingAnchor, constant:28),
            stack.trailingAnchor.constraint(equalTo:view.trailingAnchor, constant:-28),
            stack.topAnchor.constraint(equalTo:view.topAnchor, constant:24),
            descriptionText.widthAnchor.constraint(equalTo:stack.widthAnchor)
        ])
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:445,height:258), styleMask:[.titled,.closable], backing:.buffered,defer:false)
        window.titlebarAppearsTransparent = true
        window.title = "邮件助手浮窗"; window.isReleasedWhenClosed = false; window.contentView = view; window.center()
        applyTheme()
    }

    func applyTheme() {
        let palette = MailPalette.current
        window.backgroundColor = palette.paper
        title.textColor = palette.ink
        descriptionText.textColor = palette.secondary
        primary.bezelColor = palette.button
        primary.contentTintColor = palette.buttonInk
        icon.needsDisplay = true
    }
    func show(trusted: Bool) {
        update(trusted)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func permissionChanged(_ now: Bool) {
        if trusted != now {
            update(now)
            if now { window.orderOut(nil) }
        }
    }
    func hideWhenEnabled() { if trusted && window.isVisible { window.orderOut(nil) } }
    private func update(_ value: Bool) {
        trusted = value
        title.stringValue = value ? "邮件按钮已启用" : "让按钮跟随邮件"
        descriptionText.stringValue = value
            ? "阅读邮件时，点右上角的「译」。写信时先选中一段文字，再点「Run」预览润色结果。"
            : "在「隐私与安全性」里允许「邮件助手浮窗」控制应用，以便显示按钮，并在你点「替换」时修改选中的草稿文字。"
        primary.title = value ? "完成" : "打开权限设置"
    }
    @objc private func activate() {
        if trusted { window.orderOut(nil); return }
        if !requested { requested = true; _ = MailAnchorSource.requestPermission() }
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }
}
