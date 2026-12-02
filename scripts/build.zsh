#!/bin/zsh
set -eu
setopt pipefail

if (( $# > 1 )); then
    print -ru2 -- "Usage: $0 [output.zip]"
    exit 2
fi

root=${0:A:h:h}
archive=${1:-"$root/dist/邮件助手浮窗.zip"}
archive=${archive:a}
cache=${CLANG_MODULE_CACHE_PATH:-"$root/.build/ModuleCache"}
cache=${cache:a}
scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/MailInlineBuild.XXXXXX")
pending=''
cleanup() {
    /bin/rm -rf -- "$scratch"
    if [[ -n "$pending" ]]; then /bin/rm -f -- "$pending"; fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

cd -- "$root"
app="邮件助手浮窗.app"
package="$scratch/邮件助手浮窗安装包"
contents="$package/$app/Contents"
mkdir -p "$cache" "$contents/MacOS" "$contents/Resources" "${archive:h}"
/usr/bin/xcrun swiftc -O -target arm64-apple-macos13.0 \
    -module-cache-path "$cache" -framework AppKit -framework ApplicationServices \
    Sources/*.swift -o "$contents/MacOS/MailInline"

/bin/cp resources/Info.plist "$contents/"
/bin/cp resources/viewer-mail.js 'resources/Mail ChatGPT.shortcut' \
    resources/MailHelper.icns resources/MailMenuTemplate{,@2x}.png "$contents/Resources/"
/bin/cp 'scripts/安装邮件助手浮窗.command' "$package/"
/bin/chmod 755 "$package/安装邮件助手浮窗.command"
/usr/bin/plutil -lint "$contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none \
    --identifier local.mailreadingassistant.inline "$package/$app"
/usr/bin/codesign --verify --strict "$package/$app"

# Create and test the complete archive before replacing a previous build.
pending=$(/usr/bin/mktemp "${archive:h}/.mail-inline.XXXXXX")
/usr/bin/ditto -c -k --keepParent --norsrc --noextattr "$package" "$pending"
/usr/bin/unzip -tq "$pending"
/bin/chmod 644 "$pending"
/bin/mv -f -- "$pending" "$archive"
pending=''
print -r -- "$archive"
