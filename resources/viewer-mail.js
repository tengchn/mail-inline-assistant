ObjC.import('AppKit');

function run(args) {
    function reply(ok, value) {
        return JSON.stringify(ok ? {ok: true, subject: value.subject, body: value.body, messageID: value.messageID}
                                 : {ok: false, message: value});
    }
    try {
        const mailID = 'com.apple.mail';
        if (ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier) !== mailID)
            return reply(false, '请回到原来的邮件窗口，再点翻译。');
        const mail = Application(mailID);
        const win = mail.windows[0];
        const bounds = win.bounds();
        const expected = args.map(Number);
        const observed = [bounds.x, bounds.y, bounds.width, bounds.height];
        if (expected.length !== 4 || observed.some((n, i) => !Number.isFinite(n) || Math.abs(n - expected[i]) > 3))
            return reply(false, '窗口的位置已改变，请再点一次。');
        const winID = win.id();
        const viewer = mail.messageViewers().find(v => v.window().id() === winID);
        if (!viewer) return reply(false, '请在邮件列表中单独选中这封邮件。');
        const selected = viewer.selectedMessages();
        if (selected.length !== 1) return reply(false, '请展开会话，单独点选一封邮件。');
        const item = selected[0];
        const originalID = item.id();
        const body = item.content();
        if (typeof body !== 'string' || !body.trim())
            return reply(false, '这封邮件没有可读取的正文。');
        const subject = item.subject() || '';
        const after = viewer.selectedMessages();
        if (mail.windows[0].id() !== winID || after.length !== 1 || after[0].id() !== originalID)
            return reply(false, '你已切换邮件，请点新邮件上的翻译按钮。');
        const messageID = (typeof originalID === 'string' && originalID.length) || Number.isSafeInteger(originalID)
            ? String(originalID) : undefined;
        return reply(true, {subject: subject, body: body, messageID: messageID});
    } catch (e) {
        const number = Number(e.errorNumber || e.number);
        if (number === -1743 || number === -1744)
            return reply(false, '请在「系统设置 → 隐私与安全性 → 自动化」允许邮件助手浮窗访问「邮件」。');
        return reply(false, '暂时无法读取这封邮件。请打开正文或在邮件列表中单独选中它，再试一次。');
    }
}
