import AppKit

private func color(_ value: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(value >> 16) / 255,
            green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: 1)
}

enum InlineTheme: String, CaseIterable {
    case blue, green

    private static let preference = "inlineColorTheme"
    static var current = InlineTheme(rawValue: UserDefaults.standard.string(forKey: preference) ?? "") ?? .blue {
        didSet { UserDefaults.standard.set(current.rawValue, forKey: preference) }
    }
}

struct MailPalette {
    let paper, footer, line, ink, secondary, tint, accent: NSColor
    let button, buttonHover, buttonDown, buttonInk, buttonBorder: NSColor

    private static func adaptive(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        }
    }

    private static let blue = MailPalette(
        paper: adaptive(0xF1F8FF, 0x15283D), footer: adaptive(0xE5F1FE, 0x1D334A),
        line: adaptive(0xB4CCE4, 0x405C76), ink: adaptive(0x17324D, 0xEEF6FF),
        secondary: adaptive(0x495F77, 0xB6CCE2), tint: adaptive(0xD6EAFE, 0x294660),
        accent: adaptive(0x215881, 0xADD8FD), button: adaptive(0xB9DCFA, 0x9AC6E9),
        buttonHover: adaptive(0xA3D1F5, 0xABD5F4), buttonDown: adaptive(0x8BC0EA, 0x85B6DC),
        buttonInk: adaptive(0x173F60, 0x12314E), buttonBorder: adaptive(0x76A0C2, 0xA7C5DD)
    )
    private static let green = MailPalette(
        paper: adaptive(0xFFFEFA, 0x172621), footer: adaptive(0xF5F8F3, 0x1E3029),
        line: adaptive(0xD9E4DA, 0x364D43), ink: adaptive(0x18332A, 0xEFF7F0),
        secondary: adaptive(0x53695E, 0xB1C6B9), tint: adaptive(0xE3F4E8, 0x284B3B),
        accent: adaptive(0x056D50, 0xA1E9BF), button: color(0x057657),
        buttonHover: color(0x006548), buttonDown: color(0x004E38),
        buttonInk: .white, buttonBorder: NSColor.white.withAlphaComponent(0.32)
    )
    static var current: MailPalette { InlineTheme.current == .blue ? blue : green }
}

final class MailOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(content: NSView, size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        contentView = content
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        isMovable = false
    }
}

// Keep real NSButtons for VoiceOver, first-click handling and the normal action path.
private final class InkButton: NSButton {
    enum Kind { case badge, primary, secondary, close }
    let kind: Kind
    var symbol: String?
    var actionBlock: () -> Void
    private var tracking: NSTrackingArea?
    private var hovering = false

    init(_ title: String, kind: Kind, symbol: String? = nil, action: @escaping () -> Void) {
        self.kind = kind
        self.symbol = symbol
        self.actionBlock = action
        super.init(frame: .zero)
        self.title = title
        self.target = self
        self.action = #selector(invoke)
        isBordered = false
        focusRingType = .none
        font = .systemFont(ofSize: kind == .badge ? (title == "译" ? 18 : 13) : 12,
                           weight: kind == .badge ? .bold : .semibold)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func invoke() { actionBlock() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(next)
        tracking = next
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    override var intrinsicContentSize: NSSize {
        switch kind {
        case .badge: return NSSize(width: 36, height: 36)
        case .close: return NSSize(width: 26, height: 26)
        default:
            let width = (title as NSString).size(withAttributes: [.font: font!]).width
            return NSSize(width: ceil(width) + 20 + (symbol == nil ? 0 : 18), height: 28)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        let primary = kind == .badge || kind == .primary
        let pressed = cell?.isHighlighted == true
        let fg: NSColor = primary ? MailPalette.current.buttonInk : (kind == .close ? MailPalette.current.secondary : MailPalette.current.accent)
        let fill: NSColor
        if primary {
            fill = pressed ? MailPalette.current.buttonDown : (hovering ? MailPalette.current.buttonHover : MailPalette.current.button)
        } else if pressed || hovering {
            fill = MailPalette.current.tint
        } else {
            fill = kind == .secondary ? MailPalette.current.paper : .clear
        }
        let shape = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = kind == .badge || kind == .close ? shape.height / 2 : 8
        let path = NSBezierPath(roundedRect: shape, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if kind != .close {
            (primary ? MailPalette.current.buttonBorder : MailPalette.current.line).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font!, .foregroundColor: fg]
        let text = title as NSString
        let measured = text.size(withAttributes: attrs)
        let gap: CGFloat = symbol == nil || title.isEmpty ? 0 : 5
        let glyphSize: CGFloat = symbol == nil ? 0 : 13
        let start = (bounds.width - measured.width - glyphSize - gap) / 2
        if let symbol, let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [fg]))
            let glyph = base.withSymbolConfiguration(config) ?? base
            let maxSide = max(glyph.size.width, glyph.size.height, 1)
            let w = glyphSize * glyph.size.width / maxSide
            let h = glyphSize * glyph.size.height / maxSide
            let rect = NSRect(x: start + (glyphSize-w)/2, y: (bounds.height-h)/2, width:w, height:h)
            glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if !title.isEmpty {
            text.draw(at: NSPoint(x: start + glyphSize + gap, y: round((bounds.height - measured.height) / 2)),
                      withAttributes: attrs)
        }
    }
}

private final class PaperCard: NSView {
    var footerHeight: CGFloat = 0 { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx:0.5, dy:0.5), xRadius:17, yRadius:17)
        MailPalette.current.paper.setFill()
        shape.fill()
        if footerHeight > 0 {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            MailPalette.current.footer.setFill()
            NSBezierPath(rect:NSRect(x:0,y:0,width:bounds.width,height:footerHeight)).fill()
            MailPalette.current.line.setFill()
            NSBezierPath(rect:NSRect(x:0,y:footerHeight,width:bounds.width,height:0.65)).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        MailPalette.current.line.setStroke()
        shape.lineWidth = 0.85
        shape.stroke()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

private final class TaskMark: NSView {
    var symbol = "character.bubble" { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect:NSRect) {
        MailPalette.current.tint.setFill()
        NSBezierPath(roundedRect:bounds,xRadius:10,yRadius:10).fill()
        let configuration = NSImage.SymbolConfiguration(pointSize:15,weight:.medium)
            .applying(NSImage.SymbolConfiguration(paletteColors:[MailPalette.current.accent]))
        guard let image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)?.withSymbolConfiguration(configuration) else { return }
        let origin = NSPoint(x:(bounds.width-image.size.width)/2, y:(bounds.height-image.size.height)/2)
        image.draw(at:origin, from:.zero, operation:.sourceOver, fraction:1)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

final class MailChip {
    let panel: MailOverlayPanel
    var target: InlineTarget
    private let button: InkButton
    let id = UUID()
    static func size(compose: Bool) -> CGSize { CGSize(width:36, height:36) }

    init(target: InlineTarget, action: @escaping (MailChip) -> Void) {
        self.target = target
        button = InkButton(target.isCompose ? "Run" : "译", kind:.badge) {}
        button.toolTip = target.isCompose ? "润色草稿中选中的文字" : "将这封邮件翻译成中文"
        button.setAccessibilityHelp(button.toolTip)
        let size = Self.size(compose:target.isCompose)
        let container = NSView(frame:NSRect(origin:.zero,size:size))
        button.frame = container.bounds
        button.autoresizingMask = [.width, .height]
        container.addSubview(button)
        panel = MailOverlayPanel(content:container, size:size)
        button.actionBlock = { [weak self] in if let self { action(self) } }
    }

    func applyTheme() { button.needsDisplay = true }
}

final class MailResult {
    let panel: MailOverlayPanel
    private let card = PaperCard()
    private let mark = TaskMark()
    private let title = NSTextField(labelWithString:"")
    private let source = NSTextField(labelWithString:"")
    private let output = NSTextView()
    private let busy = NSProgressIndicator()
    private let actions = NSStackView()
    private var footerSpace: NSLayoutConstraint!
    private var lastMeasuredWidth: CGFloat?
    private var measuredBodyHeight: CGFloat = 0
    var copy: () -> Void = {}
    var apply: () -> Void = {}
    var close: () -> Void = {}
    var summarize: () -> Void = {}
    var showTranslation: () -> Void = {}
    var recover: () -> Void = {}
    private var copyButton: InkButton!
    private var applyButton: InkButton!
    private var readingButton: InkButton!
    private var recoveryButton: InkButton!

    init() {
        panel = MailOverlayPanel(content:card, size:NSSize(width:435,height:275))
        title.font = .systemFont(ofSize:16, weight:.semibold)
        title.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        source.font = .systemFont(ofSize:11.5)
        source.lineBreakMode = .byTruncatingTail
        source.maximumNumberOfLines = 1
        source.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        busy.style = .spinning; busy.controlSize = .small; busy.isDisplayedWhenStopped = false
        mark.setAccessibilityElement(false)

        let dismiss = InkButton("",kind:.close,symbol:"xmark") { [weak self] in self?.close() }
        dismiss.setAccessibilityLabel("收起"); dismiss.toolTip = "收起"
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        output.drawsBackground = false
        output.isEditable = false
        output.isSelectable = true
        output.isRichText = false
        output.isVerticallyResizable = true
        output.isHorizontallyResizable = false
        output.autoresizingMask = [.width]
        output.textContainerInset = .zero
        output.textContainer?.lineFragmentPadding = 0
        output.textContainer?.widthTracksTextView = true
        output.setAccessibilityLabel("处理结果")
        scroll.documentView = output

        applyButton = InkButton("替换选中文字",kind:.primary,symbol:"arrow.turn.down.left") { [weak self] in self?.apply() }
        copyButton = InkButton("复制",kind:.secondary,symbol:"doc.on.doc") { [weak self] in self?.copy() }
        readingButton = InkButton("摘要",kind:.secondary,symbol:"text.alignleft") {}
        recoveryButton = InkButton("",kind:.primary,symbol:"arrow.up.forward") { [weak self] in self?.recover() }
        for button in [readingButton!, copyButton!, applyButton!, recoveryButton!] { actions.addArrangedSubview(button) }
        actions.spacing = 7; actions.orientation = .horizontal; actions.detachesHiddenViews = true
        let headerLabels = NSStackView(views:[title, source])
        headerLabels.orientation = .vertical; headerLabels.alignment = .leading; headerLabels.spacing = 3
        headerLabels.detachesHiddenViews = true
        for view in [mark, headerLabels, busy, dismiss, scroll, actions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        footerSpace = scroll.bottomAnchor.constraint(equalTo:card.bottomAnchor,constant:-16)
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo:card.leadingAnchor,constant:17),
            mark.topAnchor.constraint(equalTo:card.topAnchor,constant:15),
            mark.widthAnchor.constraint(equalToConstant:34), mark.heightAnchor.constraint(equalToConstant:34),
            headerLabels.leadingAnchor.constraint(equalTo:mark.trailingAnchor,constant:10),
            headerLabels.centerYAnchor.constraint(equalTo:mark.centerYAnchor),
            headerLabels.trailingAnchor.constraint(equalTo:dismiss.leadingAnchor,constant:-22),
            busy.leadingAnchor.constraint(equalTo:headerLabels.trailingAnchor,constant:2),
            busy.centerYAnchor.constraint(equalTo:mark.centerYAnchor),
            title.widthAnchor.constraint(lessThanOrEqualTo:headerLabels.widthAnchor),
            source.widthAnchor.constraint(lessThanOrEqualTo:headerLabels.widthAnchor),
            dismiss.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:-11),
            dismiss.centerYAnchor.constraint(equalTo:mark.centerYAnchor),
            dismiss.widthAnchor.constraint(equalToConstant:26), dismiss.heightAnchor.constraint(equalToConstant:26),
            scroll.topAnchor.constraint(equalTo:mark.bottomAnchor,constant:16),
            scroll.leadingAnchor.constraint(equalTo:card.leadingAnchor,constant:20),
            scroll.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:-18),
            footerSpace,
            actions.trailingAnchor.constraint(equalTo:card.trailingAnchor,constant:-14),
            actions.bottomAnchor.constraint(equalTo:card.bottomAnchor,constant:-9)
        ])
        applyTheme()
    }

    func applyTheme() {
        let palette = MailPalette.current
        title.textColor = palette.ink
        source.textColor = palette.secondary
        output.textColor = palette.ink
        card.needsDisplay = true
        for view in card.subviews + actions.arrangedSubviews { view.needsDisplay = true }
    }

    func show(title label: String, detail: String, text: String, processing: Bool = false,
              copyable: Bool = false, replaceable: Bool = false, canSummarize: Bool = false,
              canShowTranslation: Bool = false, recovery: String? = nil) {
        title.stringValue = label
        source.stringValue = detail
        source.toolTip = detail
        source.isHidden = detail.isEmpty
        if label.contains("润色") { mark.symbol = "pencil.line" }
        else if label.contains("摘要") { mark.symbol = "text.alignleft" }
        else { mark.symbol = "character.bubble" }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 2
        output.textStorage?.setAttributedString(NSAttributedString(string:text, attributes:[
            .font:NSFont.systemFont(ofSize:15), .foregroundColor:MailPalette.current.ink, .paragraphStyle:paragraph
        ]))
        lastMeasuredWidth = nil
        output.scrollRangeToVisible(NSRange(location:0,length:0))
        copyButton.isHidden = !copyable
        applyButton.isHidden = !replaceable
        readingButton.title = canShowTranslation ? "查看译文" : "摘要"
        readingButton.symbol = canShowTranslation ? "character.bubble" : "text.alignleft"
        readingButton.setAccessibilityLabel(readingButton.title)
        readingButton.actionBlock = { [weak self] in
            if canShowTranslation { self?.showTranslation() } else { self?.summarize() }
        }
        readingButton.invalidateIntrinsicContentSize()
        readingButton.needsDisplay = true
        readingButton.isHidden = !(canSummarize || canShowTranslation)
        recoveryButton.title = recovery ?? ""
        recoveryButton.setAccessibilityLabel(recovery ?? "")
        recoveryButton.invalidateIntrinsicContentSize()
        recoveryButton.isHidden = recovery == nil
        let hasActions = copyable || replaceable || !readingButton.isHidden || recovery != nil
        actions.isHidden = !hasActions
        card.footerHeight = hasActions ? 46 : 0
        footerSpace.constant = -(card.footerHeight + 13)
        processing ? busy.startAnimation(nil) : busy.stopAnimation(nil)
        panel.setAccessibilityLabel(label)
    }
    func setDetail(_ text: String) {
        source.stringValue = text
        source.toolTip = text
        source.isHidden = text.isEmpty
    }

    func position(below chip: CGRect, within window: CGRect) {
        let screen = NSScreen.screens.max { a, b in
            let l = a.frame.intersection(chip), r = b.frame.intersection(chip)
            return l.width * l.height < r.width * r.height
        }
        let bounds = window.intersection(screen?.visibleFrame ?? window).insetBy(dx:8,dy:7)
        guard bounds.width > 180, bounds.height > 100 else { panel.orderOut(nil); return }
        let w = min(448, bounds.width)
        let x = max(bounds.minX, min(chip.maxX - w, bounds.maxX - w))
        let below = max(0, chip.minY - 6 - bounds.minY)
        let above = max(0, bounds.maxY - chip.maxY - 6)
        let useBelow = below >= 165 || below >= above
        let available = min(bounds.height,max(130,useBelow ? below : above))
        if lastMeasuredWidth != w {
            let measure = output.attributedString().boundingRect(
                with:NSSize(width:max(80,w-38),height:365),
                options:[.usesLineFragmentOrigin, .usesFontLeading])
            measuredBodyHeight = ceil(measure.height)
            lastMeasuredWidth = w
        }
        let targetHeight = min(352,max(148,measuredBodyHeight + 86 + card.footerHeight))
        let h = min(available,targetHeight)
        let y = max(bounds.minY,min(useBelow ? chip.minY - 6 - h : chip.maxY + 6, bounds.maxY - h))
        let rect = NSRect(x:x,y:y,width:w,height:h)
        if panel.frame != rect { panel.setFrame(rect,display:true); panel.invalidateShadow() }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}
