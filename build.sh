#!/bin/zsh
set -eu
PROJECT_DIR="${0:A:h}"
APP_DIR="/Applications/Mr Handy.app"
SIGNING_IDENTITY="${CODE_SIGN_IDENTITY:-Local Development Code Signing}"
SIGNING_HASH="$(security find-identity -v -p codesigning | awk -v identity="$SIGNING_IDENTITY" '$2 == identity || index($0, "\"" identity "\"") { print $2 }')"
case "$SIGNING_HASH" in
  "" | *$'\n'*)
    print -u2 -- "Нужен один действующий сертификат подписи: $SIGNING_IDENTITY. Проверь Связку ключей или CODE_SIGN_IDENTITY."
    exit 1
    ;;
esac
mkdir -p "$APP_DIR/Contents/MacOS" "$PROJECT_DIR/build/module-cache"
xcrun swiftc \
  "$PROJECT_DIR/main.swift" "$PROJECT_DIR/LidPhoto.swift" \
  "$PROJECT_DIR/NotchPanel.swift" "$PROJECT_DIR/PanelContent.swift" \
  "$PROJECT_DIR/ClipboardStore.swift" "$PROJECT_DIR/ClipboardView.swift" \
  "$PROJECT_DIR/Translator.swift" "$PROJECT_DIR/TranslationView.swift" \
  "$PROJECT_DIR/KeyboardLock.swift" "$PROJECT_DIR/SettingsView.swift" \
  -o "$APP_DIR/Contents/MacOS/MrHandy.next" -target arm64-apple-macosx14.0 \
  -framework AppKit -framework SwiftUI -framework Translation -framework Carbon \
  -framework AVFoundation -framework IOKit -framework Security \
  -module-cache-path "$PROJECT_DIR/build/module-cache" -O
mv -f "$APP_DIR/Contents/MacOS/MrHandy.next" "$APP_DIR/Contents/MacOS/MrHandy"
cp "$PROJECT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
codesign --force --timestamp=none --sign "$SIGNING_HASH" "$APP_DIR"
codesign --verify --strict "$APP_DIR"
print -r -- "$APP_DIR"
