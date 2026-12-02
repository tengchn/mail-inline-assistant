import AppKit
import ApplicationServices

struct InlineTarget {
    let anchor: MailWindowAnchor
    let card: MailCardAnchor?
    var isCompose: Bool { anchor.kind == .compose }

    func matches(_ other: InlineTarget) -> Bool {
        guard anchor.pid == other.anchor.pid, CFEqual(anchor.window, other.anchor.window),
              isCompose == other.isCompose, anchor.selectedRows.count == other.anchor.selectedRows.count,
              zip(anchor.selectedRows, other.anchor.selectedRows).allSatisfy({ CFEqual($0, $1) }) else { return false }
        switch (card, other.card) {
        case let (a?, b?): return CFEqual(a.element, b.element)
        case (nil, nil): return true
        default: return false
        }
    }
    func isPresent(in window: MailWindowAnchor) -> Bool {
        let liveCard = card.flatMap { selected in window.cards.first { CFEqual($0.element, selected.element) } }
        if card == nil && !isCompose && !window.cards.isEmpty { return false }
        return matches(InlineTarget(anchor:window, card:liveCard))
    }
    var buttonFrame: CGRect? {
        let size = MailChip.size(compose: isCompose)
        if let card { return card.buttonFrame(size: size) }
        // Leave the native titlebar, toolbar and Send button free.
        let frame = anchor.frame.insetBy(dx: 8, dy: 0)
        let region = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - 68)
        return MailAnchorLayout.button(in: region, size: size)
    }
}

private func selectedViewerText(window: CGRect, primaryTop: CGFloat) throws -> (String, String) {
    guard let url = Bundle.main.url(forResource: "viewer-mail", withExtension: "js") else {
        throw ReaderError("缺少邮件读取组件。")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appendingPathComponent("error"), out = dir.appendingPathComponent("read")
    for file in [log, out] { _ = FileManager.default.createFile(atPath:file.path, contents:Data(), attributes:[.posixPermissions:0o600]) }
    let geometry = [window.minX, primaryTop-window.maxY, window.width, window.height].map { String(Double($0)) }
    let code = try runCommand(Job(executable: URL(fileURLWithPath:"/usr/bin/osascript"),
                           arguments:["-l","JavaScript",url.path] + geometry, output:out, errors:log, timeout:80))
    guard code == 0, let selected = try? JSONDecoder().decode(Selection.self, from:Data(contentsOf:out)) else {
        throw ReaderError("未能读取邮件，请重新选中这一封再试。")
    }
    guard selected.ok, let body = selected.body else { throw ReaderError(selected.message ?? "请单独选中一封邮件。") }
    return (selected.subject ?? "", body)
}

final class MailOverlay: NSObject, NSApplicationDelegate {
    var chips: [MailChip] = []
    private let result = MailResult()
    private var setup: SetupWindow?
    private var statusItem: NSStatusItem!
    private var pauseItem: NSMenuItem!
    private let themeMenu = NSMenu(title:"主题")
    private var timer: Timer?
    private let tracker = DispatchQueue(label:"mailhelper.geometry", qos:.utility)
    private var tracking = false
    private var requestID: UUID?
    private var displayedChip: UUID?
    private var selection: (subject: String, body: String)?
    private var output = ""
    private var replace: ((String) throws -> Void)?
    private var outsideClick: Any?
    private var helperActivatedAt: TimeInterval = 0
    private var paused: Bool {
        get { UserDefaults.standard.bool(forKey:"pauseButtons") }
        set { UserDefaults.standard.set(newValue, forKey:"pauseButtons") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        let menuMark = NSImage(named:"MailMenuTemplate") ?? NSImage(systemSymbolName:"pencil.tip", accessibilityDescription:"邮件助手浮窗")
        menuMark?.isTemplate = true
        menuMark?.size = NSSize(width:18, height:18)
        menuMark?.accessibilityDescription = "邮件助手浮窗"
        statusItem.button?.image = menuMark
        statusItem.button?.toolTip = "邮件助手浮窗"
        let menu = NSMenu()
        pauseItem = menu.addItem(withTitle:"显示邮件按钮", action:#selector(toggle), keyEquivalent:"")
        pauseItem.target = self; pauseItem.state = paused ? .off : .on
        for theme in InlineTheme.allCases {
            let name = theme == .blue ? "淡蓝色" : "薄荷绿"
            let item = themeMenu.addItem(withTitle:name, action:#selector(selectTheme(_:)), keyEquivalent:"")
            item.representedObject = theme.rawValue
            item.target = self
        }
        updateThemeSelection()
        menu.addItem(withTitle:"主题", action:nil, keyEquivalent:"").submenu = themeMenu
        let permission = menu.addItem(withTitle:"辅助功能权限…", action:#selector(showSetup), keyEquivalent:"")
        permission.target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle:"退出邮件助手浮窗", action:#selector(NSApplication.terminate(_:)), keyEquivalent:"")
        quit.target = NSApp
        statusItem.menu = menu
        result.close = { [weak self] in self?.dismiss() }
        result.copy = { [weak self] in
            guard let self, !self.output.isEmpty else { return }
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(self.output, forType:.string)
            self.result.setDetail("已复制")
        }
        result.apply = { [weak self] in
            guard let self, let action = self.replace, !self.output.isEmpty else { return }
            do { try action(self.output); self.dismiss() }
            catch { self.replace = nil
                self.result.show(title:"润色预览", detail:error.localizedDescription, text:self.output, copyable:true)
            }
        }
        result.summarize = { [weak self] in
            guard let self, let selected = self.selection, let id = self.displayedChip,
                  let chip = self.chips.first(where:{$0.id == id}) else { return }
            self.perform(.summarize, chip:chip, cached:selected)
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector:#selector(activationChanged), name:NSWorkspace.didActivateApplicationNotification, object:nil)
        ws.addObserver(self, selector:#selector(activationChanged), name:NSWorkspace.activeSpaceDidChangeNotification, object:nil)
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching:.leftMouseDown) { [weak self] _ in
            guard let self, self.displayedChip != nil, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.mail" else { return }
            self.dismiss()
        }
        timer = Timer.scheduledTimer(withTimeInterval:0.8, repeats:true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 0.14
        if !MailAnchorSource.isTrusted && !UserDefaults.standard.bool(forKey:"introduced") {
            UserDefaults.standard.set(true, forKey:"introduced"); showSetup()
        }
        refresh()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !MailAnchorSource.isTrusted || chips.isEmpty { showSetup() }
        return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        timer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    @objc private func showSetup() {
        if setup == nil { setup = SetupWindow() }
        setup?.show(trusted:MailAnchorSource.isTrusted)
    }
    @objc private func toggle() { paused.toggle(); pauseItem.state = paused ? .off : .on; refresh() }
    private func updateThemeSelection() {
        for item in themeMenu.items {
            item.state = item.representedObject as? String == InlineTheme.current.rawValue ? .on : .off
        }
    }
    @objc private func selectTheme(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String,
              let theme = InlineTheme(rawValue:value), theme != InlineTheme.current else { return }
        InlineTheme.current = theme
        updateThemeSelection()
        chips.forEach { $0.applyTheme() }
        result.applyTheme()
        setup?.applyTheme()
    }
    @objc private func activationChanged() {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
            helperActivatedAt = ProcessInfo.processInfo.systemUptime
        }
        refresh()
    }
    private func refresh() {
        let trusted = MailAnchorSource.isTrusted
        setup?.permissionChanged(trusted)
        let foreground = NSWorkspace.shared.frontmostApplication
        // Assistive clients may activate the accessory just before pressing one of its
        // nonactivating buttons. Keep the bound target for that click only.
        if !paused, trusted, foreground?.processIdentifier == getpid(), !chips.isEmpty,
           ProcessInfo.processInfo.systemUptime - helperActivatedAt < 1.5 { return }
        guard !paused, trusted, foreground?.bundleIdentifier == "com.apple.mail" else { update(nil); return }
        setup?.hideWhenEnabled()
        guard !tracking else { return }
        tracking = true
        tracker.async {
            let snapshot = MailAnchorSource.snapshot()
            DispatchQueue.main.async {
                self.tracking = false
                guard !self.paused, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.mail" else { return }
                self.update(snapshot)
            }
        }
    }
    private func update(_ window: MailWindowAnchor?) {
        var targets: [InlineTarget] = []
        if let window {
            if window.kind == .compose || (window.cards.isEmpty && window.viewerHasMessageList) {
                targets = [InlineTarget(anchor:window, card:nil)]
            } else { targets = window.cards.map { InlineTarget(anchor:window, card:$0) } }
        }
        var previous = chips
        var fresh: [MailChip] = []
        for target in targets {
            guard let frame = target.buttonFrame else { continue }
            let chip: MailChip
            if let i = previous.firstIndex(where:{$0.target.matches(target)}) {
                chip = previous.remove(at:i); chip.target = target
            } else {
                chip = MailChip(target:target) { [weak self] chip in
                    self?.perform(chip.target.isCompose ? .rewrite : .translate, chip:chip)
                }
            }
            if chip.panel.frame != frame { chip.panel.setFrame(frame, display:true) }
            if !chip.panel.isVisible { chip.panel.orderFrontRegardless() }
            fresh.append(chip)
        }
        chips = fresh
        for chip in previous { chip.panel.orderOut(nil) }
        if let id = displayedChip {
            if let chip = fresh.first(where:{$0.id == id}) { result.position(below:chip.panel.frame, within:chip.target.anchor.frame) }
            else { dismiss() }
        }
    }
    private func dismiss() {
        requestID = nil; displayedChip = nil; replace = nil; selection = nil; output = ""
        result.recover = {}
        result.panel.orderOut(nil)
        result.show(title:"", detail:"", text:"")
    }
    private var backend: Backend {
        Backend.detect(in:[NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.openai.codex"),
                            URL(fileURLWithPath:"/Applications/ChatGPT.app")].compactMap{$0})
    }
    private func current(_ id: UUID, chip: MailChip) -> Bool {
        return requestID == id && displayedChip == chip.id && chips.contains(where:{$0.id == chip.id}) &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == chip.target.anchor.pid
    }
    private func perform(_ task: MailTask, chip: MailChip, cached: (subject:String,body:String)? = nil) {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(),
           let mail = NSRunningApplication(processIdentifier:chip.target.anchor.pid), mail.bundleIdentifier == "com.apple.mail" {
            guard mail.activate(options:.activateIgnoringOtherApps) else { return }
            DispatchQueue.main.asyncAfter(deadline:.now() + 0.15) {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == mail.processIdentifier {
                    self.perform(task, chip:chip, cached:cached)
                }
            }
            return
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == chip.target.anchor.pid else { refresh(); return }
        dismiss()
        let request = UUID()
        requestID = request; displayedChip = chip.id
        let route = backend, target = chip.target, primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        result.show(title:task.title, detail:"正在读取…", text:"", processing:true)
        result.position(below:chip.panel.frame, within:target.anchor.frame)
        var rewriteText: String?
        if task == .rewrite {
            do {
                let original = try ComposeRewrite.capture()
                rewriteText = original.text
                if original.canReplace { replace = { try ComposeRewrite.apply($0, to:original) } }
            } catch { fail(error, task:task); return }
        }
        let draft = rewriteText
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                guard let now = MailAnchorSource.snapshot(), target.isPresent(in:now) else {
                    throw ReaderError("邮件窗口或选区已改变。请重新点选要处理的内容。")
                }
                let source: (subject:String,body:String)
                if let cached { source = cached }
                else if let draft { source = ("", draft) }
                else if let card = target.card { source = ("", try MailCardText.read(from:card.element)) }
                else { source = try selectedViewerText(window:now.frame, primaryTop:primaryTop) }
                guard let afterRead = MailAnchorSource.snapshot(), target.isPresent(in:afterRead) else {
                    throw ReaderError("你已切换窗口或邮件，请在要处理的内容旁再点一次。")
                }
                let excerpt = source.subject.isEmpty ? String(source.body.prefix(100)).split(whereSeparator:{$0.isWhitespace}).joined(separator:" ") : source.subject
                DispatchQueue.main.async {
                    guard self.current(request, chip:chip) else { return }
                    self.selection = source
                    self.result.show(title:task.title, detail:"正在通过 ChatGPT 处理…", text:excerpt, processing:true)
                    DispatchQueue.global(qos:.userInitiated).async {
                        let answer = Result { try processText(task:task, subject:source.subject, body:source.body, backend:route) }
                        DispatchQueue.main.async {
                            guard self.current(request, chip:chip) else { return }
                            switch answer {
                            case .success(let text):
                                self.output = text
                                self.result.show(title:task == .translate ? "中文译文" : task.title, detail:excerpt, text:text,
                                                 copyable:true, replaceable:self.replace != nil, canSummarize:task == .translate)
                            case .failure(let error): self.fail(error, task:task)
                            }
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async { if self.current(request, chip:chip) { self.fail(error, task:task) } }
            }
        }
    }
    private func fail(_ error: Error, task: MailTask) {
        var actionLabel: String?
        if let failure = error as? ReaderError {
            switch backend {
            case .desktop where failure.suggestsOpeningChatGPT:
                if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.openai.codex") {
                    actionLabel = "打开 ChatGPT"
                    result.recover = { NSWorkspace.shared.openApplication(at:app, configuration:.init()) { _,_ in } }
                }
            case .shortcut where failure.message.contains("Mail ChatGPT"):
                if let shortcut = Bundle.main.url(forResource:"Mail ChatGPT", withExtension:"shortcut") {
                    actionLabel = "添加快捷指令…"
                    result.recover = { NSWorkspace.shared.open(shortcut) }
                }
            default: break
            }
        }
        result.show(title:task.title, detail:"", text:error.localizedDescription, recovery:actionLabel)
    }
}

let app = NSApplication.shared
let helper = MailOverlay()
app.setActivationPolicy(.accessory)
app.delegate = helper
withExtendedLifetime(helper) { app.run() }
