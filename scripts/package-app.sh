#!/bin/sh
# Builds VersaillesApp in release and assembles a signed Versailles.app bundle
# with a stable identity, so macOS TCC grants belong to the app (not to the
# terminal that launched it) and survive rebuilds.
#
# Set VERSAILLES_SIGN_IDENTITY, directly or in ~/.config/versailles/signing.env,
# to use an Apple Development or Developer ID Application identity. Without it,
# signing reuses the dedicated local identity created by
# tools/VersaillesTestHost/setup-signing.sh (its own keychain). This script
# never touches TCC (no tccutil, no TCC.db, no sudo): only the user grants
# permissions.
#
# VERSAILLES_VERSION, when set, marks a release (scripts/release.sh sets it): it
# replaces the version in Info.plist and removes this Mac's paths from the binary.
#
# VERSAILLES_REPORT_URL, when set, is the HTTPS address that receives "Report a
# problem". Without it the app only offers to copy or save the report.
#
# Usage:
#   scripts/package-app.sh             build + sign, leave bundle in the scratch path
#   scripts/package-app.sh --install   also install to ~/Applications/Versailles.app
#
# The bundle is written outside the repository, under ~/.versailles-build/.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

BUNDLE_ID="dev.versailles.app"
APP_NAME="Versailles.app"
SCRATCH_PATH="${VERSAILLES_SCRATCH_PATH:-${HOME}/.versailles-build/app-local}"
APP_DEST="${SCRATCH_PATH}/${APP_NAME}"
INSTALL_DIR="${HOME}/Applications"
INSTALL_DEST="${INSTALL_DIR}/${APP_NAME}"

# Same constants as tools/VersaillesTestHost/setup-signing.sh / install.sh.
CERT_NAME="Versailles Local TestHost Signing"
KEYCHAIN_PATH="${HOME}/Library/Keychains/versailles-signing.keychain-db"
PASS_FILE="${HOME}/.config/versailles/testhost-keychain.password"
SIGNING_ENV="${HOME}/.config/versailles/signing.env"

SIGN_IDENTITY="${VERSAILLES_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ] && [ -f "$SIGNING_ENV" ]; then
    . "$SIGNING_ENV"
    SIGN_IDENTITY="${VERSAILLES_SIGN_IDENTITY:-}"
fi
SCRATCH_PATH="${VERSAILLES_SCRATCH_PATH:-${HOME}/.versailles-build/app-local}"
APP_DEST="${SCRATCH_PATH}/${APP_NAME}"
SIGN_ENTITLEMENTS="${VERSAILLES_SIGN_ENTITLEMENTS:-${ROOT}/Resources/Versailles.entitlements}"
PROVISION_PROFILE="${VERSAILLES_PROVISION_PROFILE:-}"
DEVELOPER_ID=0
case "$SIGN_IDENTITY" in
    "Developer ID Application"*) DEVELOPER_ID=1 ;;
esac

INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --install)
            INSTALL=1
            ;;
        -h|--help)
            echo "Usage: $0 [--install]"
            exit 0
            ;;
        *)
            echo "package-app: unknown argument: $arg" >&2
            echo "Usage: $0 [--install]" >&2
            exit 2
            ;;
    esac
done

cd "$ROOT"

# 1. Build in release, outside the repository.
echo "[package-app] Building VersaillesApp (release, scratch=${SCRATCH_PATH})..."
mkdir -p "$SCRATCH_PATH"
set --
if [ -n "${VERSAILLES_VERSION:-}" ]; then
    # A file meant for download must not show the account name of who built it.
    set -- -Xswiftc -file-prefix-map -Xswiftc "${HOME}=/build"
fi
swift build -c release --product VersaillesApp --scratch-path "$SCRATCH_PATH" --jobs 2 "$@"

BIN_DIR=$(swift build -c release --product VersaillesApp --scratch-path "$SCRATCH_PATH" --show-bin-path)
BIN="$BIN_DIR/VersaillesApp"
if [ ! -x "$BIN" ]; then
    BIN=$(find "$SCRATCH_PATH" -type f -name VersaillesApp -path '*/release/*' | head -n 1)
fi
if [ -z "$BIN" ] || [ ! -x "$BIN" ]; then
    echo "[package-app] ERROR: VersaillesApp binary not found under $SCRATCH_PATH" >&2
    exit 1
fi

# 2. Prepare signing. No configured identity preserves the local TestHost path.
CERT_PEM=""
if [ -z "$SIGN_IDENTITY" ]; then
    # Idempotent: reuse the TestHost keychain and certificate, never create a second one here.
    echo "[package-app] Ensuring local signing identity via setup-signing.sh..."
    "$ROOT/tools/VersaillesTestHost/setup-signing.sh"

    if [ ! -f "$PASS_FILE" ]; then
        echo "[package-app] ERROR: keychain password file missing: $PASS_FILE" >&2
        exit 1
    fi
    KEYCHAIN_PASS=$(cat "$PASS_FILE")
    security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN_PATH"

    # Stable designated requirement: bundle identifier + certificate leaf hash.
    # (Based on the certificate, not the cdhash, so rebuilds keep the same DR.)
    CERT_PEM=$(mktemp)
    trap 'rm -f "$CERT_PEM"' EXIT
    if ! security find-certificate -c "$CERT_NAME" -p "$KEYCHAIN_PATH" > "$CERT_PEM" 2>/dev/null; then
        echo "[package-app] ERROR: signing certificate not found in $KEYCHAIN_PATH" >&2
        exit 1
    fi
    CERT_SHA1=$(openssl x509 -in "$CERT_PEM" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':' | tr '[:upper:]' '[:lower:]')
    REQ_STRING="=designated => identifier \"${BUNDLE_ID}\" and certificate leaf = H\"${CERT_SHA1}\""
else
    if ! security find-identity -v -p codesigning | grep -F -- "$SIGN_IDENTITY" >/dev/null; then
        echo "[package-app] ERROR: VERSAILLES_SIGN_IDENTITY is not a valid codesigning identity." >&2
        exit 1
    fi
    if [ ! -f "$SIGN_ENTITLEMENTS" ]; then
        echo "[package-app] ERROR: entitlements file not found: $SIGN_ENTITLEMENTS" >&2
        exit 1
    fi
    plutil -lint "$SIGN_ENTITLEMENTS"
fi

# 3. Assemble the .app bundle. LSMinimumSystemVersion matches Package.swift
#    (.macOS(.v14)); the usage descriptions have the same keys as main.swift.
echo "[package-app] Assembling $APP_DEST..."
rm -rf "$APP_DEST"
mkdir -p "$APP_DEST/Contents/MacOS"
cp "$BIN" "$APP_DEST/Contents/MacOS/Versailles"
chmod 755 "$APP_DEST/Contents/MacOS/Versailles"

mkdir -p "$APP_DEST/Contents/Resources"
cp "$ROOT/Resources/AppIcon/AppIcon.icns" "$APP_DEST/Contents/Resources/AppIcon.icns"
# The Apache license and the attributions travel with every copy of the app.
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$APP_DEST/Contents/Resources/"
# The network that knows the name by its sound (docs/pesquisa/som-do-nome.md). Without it only the written name calls.
cp "$ROOT/Resources/NameSound/versailles.f16" "$APP_DEST/Contents/Resources/versailles.f16"

# Optional optical layer. SwiftPM builds use the native glass/material alone.
MARE_SOURCE="$ROOT/Sources/VersaillesMac/AppShell/Shaders/Mare.metal"
if xcrun metal --version >/dev/null 2>&1 && xcrun metallib --version >/dev/null 2>&1; then
    echo "[package-app] Compiling Mare.metallib..."
    mkdir -p "$APP_DEST/Contents/Resources"
    MARE_AIR="$SCRATCH_PATH/Mare.air"
    MARE_LIBRARY="$APP_DEST/Contents/Resources/Mare.metallib"
    if ! xcrun metal -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=14.0 -c "$MARE_SOURCE" -o "$MARE_AIR" ||
       ! xcrun metallib "$MARE_AIR" -o "$MARE_LIBRARY"; then
        rm -f "$MARE_LIBRARY"
        echo "[package-app] WARNING: failed to build Mare.metallib. Using native glass without extra refraction." >&2
    fi
    rm -f "$MARE_AIR"
else
    echo "[package-app] WARNING: Metal tools unavailable. Using native glass without extra refraction. Install with: xcodebuild -downloadComponent MetalToolchain" >&2
fi
# End optical layer

cat > "$APP_DEST/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Versailles</string>
    <key>CFBundleExecutable</key>
    <string>Versailles</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>CFBundleIdentifier</key>
    <string>dev.versailles.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>pt-BR</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleName</key>
    <string>Versailles</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Versailles uses the sound your Mac is playing only to tell your voice from the music. Nothing is saved to a file.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>To hear your commands when you start listening.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>To transcribe voice commands for Versailles.</string>
</dict>
</plist>
PLIST

if [ -n "${VERSAILLES_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSAILLES_VERSION}" "$APP_DEST/Contents/Info.plist"
fi

if [ -n "${VERSAILLES_REPORT_URL:-}" ]; then
    plutil -insert VersaillesReportURL -string "$VERSAILLES_REPORT_URL" "$APP_DEST/Contents/Info.plist"
fi

# macOS shows these sentences in the permission requests, in the person's language.
mkdir -p "$APP_DEST/Contents/Resources/en.lproj" "$APP_DEST/Contents/Resources/pt-BR.lproj"
cat > "$APP_DEST/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"NSAudioCaptureUsageDescription" = "Versailles uses the sound your Mac is playing only to tell your voice from the music. Nothing is saved to a file.";
"NSMicrophoneUsageDescription" = "To hear your commands when you start listening.";
"NSSpeechRecognitionUsageDescription" = "To transcribe voice commands for Versailles.";
STRINGS
cat > "$APP_DEST/Contents/Resources/pt-BR.lproj/InfoPlist.strings" <<'STRINGS'
"NSAudioCaptureUsageDescription" = "O Versailles usa o som que o Mac está tocando só para separar a sua voz da música. Nada é gravado em arquivo.";
"NSMicrophoneUsageDescription" = "Ouvir seus comandos quando você ativa a escuta.";
"NSSpeechRecognitionUsageDescription" = "Transcrever comandos de voz para o Versailles.";
STRINGS

mkdir -p "$APP_DEST/Contents/Resources/zh-Hans.lproj"
cat > "$APP_DEST/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'STRINGS'
"NSAudioCaptureUsageDescription" = "Versailles 仅使用 Mac 正在播放的声音来区分你的语音和背景音乐，不会将声音保存到文件。";
"NSMicrophoneUsageDescription" = "开启聆听后，Versailles 需要使用麦克风接收你的语音指令。";
"NSSpeechRecognitionUsageDescription" = "将你对 Versailles 说的指令转写为文字。";
STRINGS
plutil -lint "$APP_DEST/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
plutil -lint "$APP_DEST/Contents/Info.plist" "$APP_DEST/Contents/Resources/en.lproj/InfoPlist.strings" \
    "$APP_DEST/Contents/Resources/pt-BR.lproj/InfoPlist.strings"

# A file meant for download must not carry this Mac's paths: they show the
# account name. Before signing, because both commands change the binary.
if [ -n "${VERSAILLES_VERSION:-}" ]; then
    EXECUTABLE="$APP_DEST/Contents/MacOS/Versailles"
    xcrun strip -S "$EXECUTABLE"
    xcrun otool -l "$EXECUTABLE" |
        awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") }
             rpath && $1 == "path" { sub(/^[ \t]*path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print }' |
        while IFS= read -r rpath; do
            case "$rpath" in
                /usr/lib/*|@*) ;;
                *) xcrun install_name_tool -delete_rpath "$rpath" "$EXECUTABLE" ;;
            esac
        done
fi
PLIST_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_DEST/Contents/Info.plist")
if [ "$PLIST_ID" != "$BUNDLE_ID" ]; then
    echo "[package-app] ERROR: CFBundleIdentifier is '$PLIST_ID', expected '$BUNDLE_ID'" >&2
    exit 1
fi

# A restricted entitlement, such as keychain-access-groups, must be authorized
# by a distribution profile embedded before signing. Its entitlements file stays
# outside the public repository because it contains the team's identifiers.
if [ -n "$PROVISION_PROFILE" ]; then
    if [ -z "$SIGN_IDENTITY" ] || [ ! -f "$PROVISION_PROFILE" ]; then
        echo "[package-app] ERROR: a configured identity and a valid VERSAILLES_PROVISION_PROFILE are required." >&2
        exit 1
    fi
    cp "$PROVISION_PROFILE" "$APP_DEST/Contents/embedded.provisionprofile"
fi

# 4. Configured identities use the hardened runtime and the minimal microphone
#    entitlement. Developer ID also gets a secure timestamp. The unconfigured
#    path intentionally keeps the original local signing behavior.
if [ -n "$SIGN_IDENTITY" ]; then
    echo "[package-app] Signing ${APP_NAME} with VERSAILLES_SIGN_IDENTITY..."
    set -- --force --sign "$SIGN_IDENTITY" --options runtime \
        --entitlements "$SIGN_ENTITLEMENTS" --identifier "$BUNDLE_ID"
    # A release always needs Apple's timestamp, also when the identity is a fingerprint and does not say what it is.
    if [ "$DEVELOPER_ID" -eq 1 ] || [ -n "${VERSAILLES_VERSION:-}" ]; then
        set -- "$@" --timestamp
    else
        set -- "$@" --timestamp=none
    fi
    codesign "$@" "$APP_DEST"
else
    echo "[package-app] Signing ${APP_NAME} (certificate sha1=${CERT_SHA1})..."
    codesign --force \
        --sign "$CERT_NAME" \
        --keychain "$KEYCHAIN_PATH" \
        --timestamp=none \
        --identifier "$BUNDLE_ID" \
        --requirements "$REQ_STRING" \
        "$APP_DEST"
fi

echo "[package-app] Verifying signature..."
codesign --verify --deep --strict "$APP_DEST"
codesign -dv --verbose=2 "$APP_DEST"
DR_LINE=$(codesign -d -r- "$APP_DEST" 2>&1)
printf '%s\n' "$DR_LINE"
case "$DR_LINE" in
    *"certificate leaf"*)
        ;;
    *)
        echo "[package-app] ERROR: designated requirement is not certificate-based: $DR_LINE" >&2
        exit 1
        ;;
esac

if ! spctl --assess --type execute --verbose=4 "$APP_DEST"; then
    echo "[package-app] NOTE: Gatekeeper rejected this local, non-notarized build; this is expected." >&2
    echo "[package-app] The codesign verification above passed. Notarize before external distribution." >&2
fi

# 5. Optional install to ~/Applications, replacing the previous copy.
if [ "$INSTALL" -eq 1 ]; then
    if pgrep -f "${INSTALL_DEST}/Contents/MacOS/Versailles" >/dev/null 2>&1; then
        echo "[package-app] ERROR: Versailles appears to be running from $INSTALL_DEST" >&2
        echo "[package-app] Quit it first, then re-run with --install." >&2
        exit 1
    fi
    # Keys saved by the installed build belong to its cdhash (no Team ID): a new build cannot read
    # them. Before replacing it, the new build takes them over through the installed one
    # (KeychainHandoff: signature checked on both sides, values only through a pipe).
    OLD_EXEC="${INSTALL_DEST}/Contents/MacOS/Versailles"
    if [ -x "$OLD_EXEC" ]; then
        echo "[package-app] Handing saved keys from the installed build to the new one..."
        if ! "$APP_DEST/Contents/MacOS/Versailles" --keychain-handoff-import "$OLD_EXEC"; then
            echo "[package-app] WARNING: key hand-off did not complete; keys saved by the installed build may have to be entered again once in Ajustes." >&2
        fi
    fi
    echo "[package-app] Installing to $INSTALL_DEST..."
    mkdir -p "$INSTALL_DIR"
    rm -rf "${INSTALL_DEST}.new"
    cp -R "$APP_DEST" "${INSTALL_DEST}.new"
    rm -rf "$INSTALL_DEST"
    mv "${INSTALL_DEST}.new" "$INSTALL_DEST"
    codesign --verify --deep --strict "$INSTALL_DEST"
    echo "[package-app] Installed: $INSTALL_DEST"
    echo "[package-app] Designated requirement:"
    codesign -d -r- "$INSTALL_DEST" 2>&1 || true
fi

echo "[package-app] Done. Bundle: $APP_DEST"
if [ "$INSTALL" -eq 1 ]; then
    echo "[package-app] Open it with: open ~/Applications/Versailles.app"
fi
