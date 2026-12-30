#!/bin/bash
# =====================================================================
#  Тихая пересборка и замена ЛУПИК. Её запускает сама программа
#  (кнопка обновления в окне), руками запускать не нужно.
#  Аргументы: 1 — папка с новыми файлами, 2 — номер процесса запущенного
#  ЛУПИК, 3 — путь к текущему ЛУПИК.app, 4 — временная папка (в конце удалим)
#  Ход работы пишется в /tmp/lupik-update.state, подробности — в
#  /tmp/lupik-update.log. Пока новая версия не собралась, старая не трогается.
# =====================================================================

SRC="$1"; APP_PID="$2"; DEST="$3"; WORK="$4"
STATE="/tmp/lupik-update.state"
RELAUNCH=0

say()  { printf '%s\n' "$1" > "$STATE"; echo "$(date +%T) $1"; }
fail() {
  say "fail:$1"
  # если старое окно уже закрыто — возвращаем его, чтобы вы увидели, что пошло не так
  if [ "$RELAUNCH" = 1 ] && [ -e "$DEST" ]; then open "$DEST" 2>/dev/null; fi
  exit 1
}

[ -n "$SRC" ] && [ -n "$APP_PID" ] && [ -n "$DEST" ] || fail "Не хватает данных для обновления"
cd "$SRC" 2>/dev/null || fail "Не нашёл папку с обновлением"
for f in main.swift core.sh Info.plist AppIcon.icns ui/index.html; do
  [ -e "$f" ] || fail "В обновлении нет файла $f"
done

B="$SRC/build"; rm -rf "$B"; mkdir -p "$B"
LOGF="$B/errors.txt"; : > "$LOGF"
APP=""

# 1) Если рядом лежит готовая сборка (её делает GitHub), берём её: ничего собирать не нужно
if [ -f "dist/Lupik-app.zip" ]; then
  say "build"
  P="$SRC/pre"; rm -rf "$P"; mkdir -p "$P"
  if ditto -x -k "dist/Lupik-app.zip" "$P" >>"$LOGF" 2>&1 \
     && [ -x "$P/ЛУПИК.app/Contents/MacOS/Lupik" ] && [ -f "$P/ЛУПИК.app/Contents/Info.plist" ]; then
    WANT=$(awk 'NR==1{print $2}' version.txt 2>/dev/null)
    HAVE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$P/ЛУПИК.app/Contents/Info.plist" 2>/dev/null)
    if [ -n "$WANT" ] && [ "$WANT" = "$HAVE" ]; then
      APP="$P/ЛУПИК.app"
      chmod +x "$APP/Contents/MacOS/Lupik" "$APP/Contents/Resources/core.sh" 2>/dev/null
    fi
  fi
fi

if [ -z "$APP" ]; then
  # 2) Готовой сборки нет: собираем сами (нужны инструменты Apple, их ставили при первой сборке)
  if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
    fail "На этом устройстве нет инструментов Apple для сборки. Скачайте свежий установочный файл с GitHub"
  fi
  say "build"
  HAVE_ARM=0; HAVE_X86=0
  swiftc -O -target arm64-apple-macos12.0 -o "$B/L-arm64" main.swift >>"$LOGF" 2>&1 && HAVE_ARM=1
  swiftc -O -target x86_64-apple-macos12.0 -o "$B/L-x86" main.swift >>"$LOGF" 2>&1 && HAVE_X86=1

  APP="$B/ЛУПИК.app"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  if [ "$HAVE_ARM" = 1 ] && [ "$HAVE_X86" = 1 ]; then
    lipo -create "$B/L-arm64" "$B/L-x86" -output "$APP/Contents/MacOS/Lupik" >>"$LOGF" 2>&1 || fail "Не получилось склеить сборку"
  elif [ "$HAVE_ARM" = 1 ]; then
    cp "$B/L-arm64" "$APP/Contents/MacOS/Lupik"
  elif [ "$HAVE_X86" = 1 ]; then
    cp "$B/L-x86" "$APP/Contents/MacOS/Lupik"
  else
    swiftc -O -o "$APP/Contents/MacOS/Lupik" main.swift >>"$LOGF" 2>&1 || {
      cp "$LOGF" /tmp/lupik-update-errors.txt 2>/dev/null
      fail "Новая версия не собралась. Старая осталась как была. Текст ошибки: /tmp/lupik-update-errors.txt"
    }
  fi
  [ -x "$APP/Contents/MacOS/Lupik" ] || fail "После сборки нет программы"

  cp Info.plist "$APP/Contents/Info.plist"
  cp AppIcon.icns "$APP/Contents/Resources/LupikIcon.icns"
  cp core.sh "$APP/Contents/Resources/core.sh"
  [ -f update.conf ] && cp update.conf "$APP/Contents/Resources/update.conf"
  cp -R ui "$APP/Contents/Resources/ui"
  chmod +x "$APP/Contents/Resources/core.sh" "$APP/Contents/MacOS/Lupik"
fi
codesign --force --deep --sign - "$APP" >>"$LOGF" 2>&1 || fail "Не получилось подписать новую версию"
xattr -cr "$APP" 2>/dev/null

# 3) Новая версия готова: просим старую закрыться и ждём (до 10 секунд)
say "install"
RELAUNCH=1
i=0
while kill -0 "$APP_PID" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
if kill -0 "$APP_PID" 2>/dev/null; then kill "$APP_PID" 2>/dev/null; sleep 2; fi
if kill -0 "$APP_PID" 2>/dev/null; then kill -9 "$APP_PID" 2>/dev/null; sleep 1; fi

# 4) Замена: старую откладываем в сторону и возвращаем, если что-то пойдёт не так
OLD="$DEST.old-$$"
if [ -e "$DEST" ]; then
  mv "$DEST" "$OLD" 2>/dev/null || fail "Не получилось заменить старую версию (нет прав на папку)"
fi
if ! cp -R "$APP" "$DEST" 2>>"$LOGF"; then
  rm -rf "$DEST"
  [ -e "$OLD" ] && mv "$OLD" "$DEST"
  fail "Не получилось положить новую версию на место"
fi
rm -rf "$OLD"

say "done"
open "$DEST"
case "$WORK" in
  */lupik-update-*) rm -rf "$WORK" ;;
esac
exit 0
