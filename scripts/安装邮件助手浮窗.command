#!/bin/zsh
set -eu
setopt pipefail
umask 077
installer_path=${0:A}
cd -- "${installer_path:h}"
label="local.mailreadingassistant.inline"
app="邮件助手浮窗.app"
apps="$HOME/Applications"
agents="$HOME/Library/LaunchAgents"
destination="$apps/$app"
agent="$agents/$label.plist"
domain="gui/$(/usr/bin/id -u)"
fail() { print -ru2 -- "$1"; exit 1; }
[[ -f "$app/Contents/Info.plist" && ! -L "$app" ]] || fail "请先完整解压安装包。"
/bin/mkdir -p "$apps" "$agents"
if [[ "${1:-}" != "--locked" ]]; then
    exec /usr/bin/lockf -t 10 "$apps/.$label.install-lock" /bin/zsh "$installer_path" --locked
fi

check_bundle() {
    [[ -d "$1" && ! -L "$1" && -x "$1/Contents/MacOS/MailInline" &&
       "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" == "$label" &&
       "$(/usr/bin/plutil -extract CFBundleExecutable raw "$1/Contents/Info.plist" 2>/dev/null)" == "MailInline" ]]
}
check_bundle "$app" || fail "安装包内容无法识别。"
if [[ -e "$destination" || -L "$destination" ]]; then
    check_bundle "$destination" || fail "同名应用与这个安装包不匹配，请先移开同名项目。"
    /usr/bin/codesign --verify "$destination" || fail "现有应用已被更改，请先将它移开。"
fi
scratch=$(/usr/bin/mktemp -d "$apps/.mail-inline-install.XXXXXX")
backup="$scratch/original.app"
cleanup() {
    if [[ -d "$backup" && ! -e "$destination" ]]; then /bin/mv "$backup" "$destination"; fi
    /bin/rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
plist="$scratch/login.plist"
/usr/bin/plutil -create xml1 "$plist"
/usr/bin/plutil -insert Label -string "$label" "$plist"
/usr/bin/plutil -insert ProgramArguments -array "$plist"
/usr/bin/plutil -insert ProgramArguments.0 -string /usr/bin/open "$plist"
/usr/bin/plutil -insert ProgramArguments.1 -string -g "$plist"
/usr/bin/plutil -insert ProgramArguments.2 -string "$destination" "$plist"
/usr/bin/plutil -insert RunAtLoad -bool true "$plist"
/usr/bin/plutil -insert LimitLoadToSessionType -string Aqua "$plist"
/usr/bin/plutil -lint "$plist" >/dev/null
if [[ -e "$agent" || -L "$agent" ]]; then
    [[ -f "$agent" && ! -L "$agent" ]] ||
       fail "已有同名登录项目，请先将它移开或检查它的配置。"
    /usr/bin/plutil -lint "$agent" >/dev/null &&
       /usr/bin/diff -q <(/usr/bin/plutil -p "$agent") <(/usr/bin/plutil -p "$plist") >/dev/null ||
       fail "已有同名登录项目的配置与此应用不同，请先移开它或检查配置。"
fi
/usr/bin/ditto --norsrc --noextattr --qtn "$app" "$scratch/fresh.app"
/usr/bin/codesign --verify --strict "$scratch/fresh.app"

# Inspect only this app at this precise location. No access to Mail is required for installation.
running_state() {
    /usr/bin/osascript -l JavaScript - "$label" "$destination" "${1:-status}" <<'JXA'
ObjC.import('AppKit');
function run(args) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(args[0]);
    const expected = ObjC.unwrap($(args[1]).stringByStandardizingPath);
    for (let i = 0; i < Number(apps.count); i++) {
        const app = apps.objectAtIndex(i);
        if (ObjC.unwrap(app.bundleURL.path.stringByStandardizingPath) === expected && !app.isTerminated) {
            if (args[2] === 'quit') app.terminate;
            return 'running';
        }
    }
    return 'stopped';
}
JXA
}

if [[ ! -d "$destination" ]] || ! /usr/bin/diff -qr "$scratch/fresh.app" "$destination" >/dev/null; then
    if [[ -d "$destination" ]]; then
        if [[ "$(running_state quit)" == "running" ]]; then
            for attempt in {1..20}; do
                [[ "$(running_state)" != "running" ]] && break
                /bin/sleep 0.25
            done
            [[ "$(running_state)" != "running" ]] || fail "请先从菜单栏退出邮件助手浮窗，再重新安装。"
        fi
        /bin/mv "$destination" "$backup"
    fi
    /bin/mv "$scratch/fresh.app" "$destination"
fi
/usr/bin/codesign --verify --strict "$destination"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination"

if [[ ! -f "$agent" ]]; then
    /bin/mv "$plist" "$agent"
fi

if ! /bin/launchctl print "$domain/$label" >/dev/null 2>&1; then
    /bin/launchctl bootstrap "$domain" "$agent" || fail "应用已安装，登录项目未能载入。请在当前 Mac 桌面会话重新运行安装程序。"
elif [[ "$(running_state)" != "running" ]]; then
    /bin/launchctl kickstart "$domain/$label"
fi
for attempt in {1..16}; do
    [[ "$(running_state)" == "running" ]] && break
    /bin/sleep 0.25
done
[[ "$(running_state)" == "running" ]] || fail "浮窗已安装，请从个人「应用程序」文件夹打开「邮件助手浮窗」。"
print "邮件助手浮窗已启动。首次使用时，请在「系统设置 → 隐私与安全性 → 辅助功能」启用「邮件助手浮窗」。"
