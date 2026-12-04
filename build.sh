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
# Keep verification, staging and replacement in one install transaction.
INSTALL_LOCK="${APP_DIR:h}/.mr-handy-install.lock"
zmodload zsh/system
: >> "$INSTALL_LOCK"
if ! zsystem flock -t 0 "$INSTALL_LOCK"; then
  print -u2 -- "Другая сборка Mr Handy уже выполняется."
  exit 1
fi

APP_ID="local.mrhandy"
if [[ -e "$APP_DIR" ]]; then
  if [[ -L "$APP_DIR" || "$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Contents/Info.plist")" != "$APP_ID" ]]; then
    print -u2 -- "В /Applications найдено другое приложение."
    exit 1
  fi
  codesign --verify --strict "$APP_DIR"
  if ! codesign -d --verbose=2 "$APP_DIR" 2>&1 | grep -q '^Signature=adhoc$'; then
    codesign --verify --strict --test-requirement="=identifier \"$APP_ID\" and certificate leaf = H\"$SIGNING_HASH\"" "$APP_DIR"
  fi
fi

STAGE="$(mktemp -d /Applications/.mr-handy.XXXXXX)"
NEXT_APP="$STAGE/Mr Handy.app"
PREVIOUS_APP="$STAGE/Previous.app"
cleanup() {
  if [[ -e "$PREVIOUS_APP" && ! -e "$APP_DIR" ]]; then
    print -u2 -- "Предыдущая версия сохранена в $PREVIOUS_APP"
    return
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT

if [[ -d "$APP_DIR" ]]; then
  ditto "$APP_DIR" "$NEXT_APP"
fi
mkdir -p "$NEXT_APP/Contents/MacOS" "$PROJECT_DIR/build/module-cache"
xcrun swiftc \
  "$PROJECT_DIR/main.swift" "$PROJECT_DIR/LidPhoto.swift" \
  "$PROJECT_DIR/NotchPanel.swift" "$PROJECT_DIR/PanelContent.swift" \
  "$PROJECT_DIR/ClipboardStore.swift" "$PROJECT_DIR/ClipboardView.swift" \
  "$PROJECT_DIR/Translator.swift" "$PROJECT_DIR/TranslationView.swift" \
  "$PROJECT_DIR/KeyboardLock.swift" "$PROJECT_DIR/SettingsView.swift" \
  -o "$NEXT_APP/Contents/MacOS/MrHandy" -target arm64-apple-macosx14.0 \
  -framework AppKit -framework SwiftUI -framework Translation -framework Carbon \
  -framework AVFoundation -framework IOKit -framework Security \
  -module-cache-path "$PROJECT_DIR/build/module-cache" -O
cp "$PROJECT_DIR/Info.plist" "$NEXT_APP/Contents/Info.plist"
codesign --force --timestamp=none --sign "$SIGNING_HASH" "$NEXT_APP"
codesign --verify --strict "$NEXT_APP"

if pgrep -x -u "$UID" MrHandy >/dev/null; then
  print -u2 -- "Перед обновлением выйди из Mr Handy через его настройки."
  exit 1
fi

if [[ -d "$APP_DIR" ]]; then
  mv "$APP_DIR" "$PREVIOUS_APP"
fi
if ! mv "$NEXT_APP" "$APP_DIR"; then
  if [[ -d "$PREVIOUS_APP" ]]; then
    mv "$PREVIOUS_APP" "$APP_DIR"
  fi
  exit 1
fi
print -r -- "$APP_DIR"
