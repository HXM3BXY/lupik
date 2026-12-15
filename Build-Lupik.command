#!/bin/bash
# =====================================================================
#  Сборка приложения ЛУПИК на этом устройстве.
#  Двойной щелчок: файл сам всё соберёт и положит ЛУПИК в «Программы».
#  Нужны бесплатные «инструменты командной строки» Apple (около 1 ГБ):
#  если их нет — файл запустит их установку.
# =====================================================================

cd "$(dirname "$0")" || exit 1
APP_NAME="ЛУПИК.app"
BUILD="build"
LOGF="$BUILD/errors.txt"

pause_close() { read -r -p "Нажмите Enter, чтобы закрыть окно... " _x 2>/dev/null </dev/tty || true; }

printf '\033c'
echo "== Сборка ЛУПИК =="
echo

# 1) Есть ли компилятор
if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Для сборки нужны бесплатные «инструменты командной строки» Apple."
  echo "Сейчас появится окно установки — нажмите «Установить» и дождитесь конца"
  echo "(может занять 10–20 минут). Потом запустите этот файл ещё раз."
  echo
  xcode-select --install 2>/dev/null
  pause_close
  exit 0
fi
echo "✓ компилятор найден"

rm -rf "$BUILD"; mkdir -p "$BUILD"
: > "$LOGF"

# 2) Компиляция: сразу для Intel и Apple (универсально); если не вышло — хотя бы для этого устройства
echo "… собираю (1–2 минуты)"
HAVE_ARM=0; HAVE_X86=0
swiftc -O -target arm64-apple-macos12.0 -o "$BUILD/Lupik-arm64" main.swift >>"$LOGF" 2>&1 && HAVE_ARM=1
swiftc -O -target x86_64-apple-macos12.0 -o "$BUILD/Lupik-x86_64" main.swift >>"$LOGF" 2>&1 && HAVE_X86=1

APP="$BUILD/$APP_NAME"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ "$HAVE_ARM" = 1 ] && [ "$HAVE_X86" = 1 ]; then
  lipo -create "$BUILD/Lupik-arm64" "$BUILD/Lupik-x86_64" -output "$APP/Contents/MacOS/Lupik" && echo "✓ собрано для Intel и Apple Silicon"
elif [ "$HAVE_ARM" = 1 ]; then
  cp "$BUILD/Lupik-arm64" "$APP/Contents/MacOS/Lupik"; echo "✓ собрано (Apple Silicon)"
elif [ "$HAVE_X86" = 1 ]; then
  cp "$BUILD/Lupik-x86_64" "$APP/Contents/MacOS/Lupik"; echo "✓ собрано (Intel)"
else
  # запасной вариант: без указания архитектуры
  if swiftc -O -o "$APP/Contents/MacOS/Lupik" main.swift >"$BUILD/errors-host.txt" 2>&1; then
    echo "✓ собрано (для этого устройства)"
  else
    echo
    echo "✗ Не получилось собрать."
    echo "Скопируйте весь текст ниже и покажите Клоду:"
    echo "------------------------------------------------------------"
    head -60 "$BUILD/errors-host.txt"
    echo "------------------------------------------------------------"
    pause_close
    exit 1
  fi
fi

# 3) Содержимое приложения
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/LupikIcon.icns"
cp core.sh "$APP/Contents/Resources/core.sh"
[ -f update.conf ] && cp update.conf "$APP/Contents/Resources/update.conf"
chmod +x "$APP/Contents/Resources/core.sh" "$APP/Contents/MacOS/Lupik"
cp -R ui "$APP/Contents/Resources/ui"

# 4) Подпись «для себя» (без неё на новых устройствах приложение не запустится) и снятие блокировки
codesign --force --deep --sign - "$APP" >>"$LOGF" 2>&1 && echo "✓ подписано"
xattr -cr "$APP" 2>/dev/null

# 5a) Если старый ЛУПИК сейчас запущен — закрываем (шлюз сам вернёт настройки устройства)
if pgrep -x Lupik >/dev/null 2>&1; then
  echo "… закрываю запущенный ЛУПИК"
  pkill -x Lupik 2>/dev/null
  sleep 3
fi

# 5) Кладём в «Программы» (для вас, пароль не нужен)
DEST="$HOME/Applications"
mkdir -p "$DEST"
rm -rf "${DEST:?}/$APP_NAME"
cp -R "$APP" "$DEST/$APP_NAME" && echo "✓ ЛУПИК лежит в папке: $DEST"
VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist 2>/dev/null)

# 6) Установочный файл для друга: открыл, перетащил ЛУПИК в «Программы», всё
# <<DMG
make_dmg() {
  local OUT="$1" VOL="ЛУПИК" STAGE="$BUILD/dmg-stage" RW="$BUILD/rw.dmg" BG=""
  rm -rf "$STAGE" "$RW" "$OUT"
  mkdir -p "$STAGE/.background" || return 1
  cp -R "$APP" "$STAGE/$APP_NAME" || return 1
  ln -s /Applications "$STAGE/Applications"
  # фон окна: два разрешения (обычное и Retina) в одном файле
  if [ -f dmg/bg.png ] && [ -f "dmg/bg@2x.png" ] && tiffutil -cathidpicheck dmg/bg.png "dmg/bg@2x.png" -out "$STAGE/.background/bg.tiff" >/dev/null 2>&1; then
    BG="bg.tiff"
  elif [ -f dmg/bg.png ]; then
    cp dmg/bg.png "$STAGE/.background/bg.png"; BG="bg.png"
  fi
  [ -f AppIcon.icns ] && cp AppIcon.icns "$STAGE/.VolumeIcon.icns"
  local SZ; SZ=$(( $(du -sm "$STAGE" | awk '{print $1}') + 12 ))
  hdiutil detach "/Volumes/$VOL" -force >/dev/null 2>&1
  hdiutil create -srcfolder "$STAGE" -volname "$VOL" -fs HFS+ -format UDRW -size "${SZ}m" -ov "$RW" >/dev/null 2>&1 || return 1
  local ATT DEV MNT VN
  ATT=$(hdiutil attach -readwrite -noverify -noautoopen "$RW" 2>/dev/null) || return 1
  DEV=$(echo "$ATT" | grep -E '^/dev/' | head -1 | awk '{print $1}')
  MNT=$(echo "$ATT" | grep -o '/Volumes/.*$' | head -1)
  [ -n "$DEV" ] && [ -n "$MNT" ] || return 1
  VN=$(basename "$MNT")
  if command -v SetFile >/dev/null 2>&1 && [ -f "$MNT/.VolumeIcon.icns" ]; then
    SetFile -c icnC "$MNT/.VolumeIcon.icns" 2>/dev/null; SetFile -a C "$MNT" 2>/dev/null
  fi
  # оформление окна (Finder спросит разрешение один раз — нажмите «ОК»)
  if [ -n "$BG" ]; then
    osascript >/dev/null 2>&1 <<APPLESCRIPT
tell application "Finder"
  tell disk "$VN"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 548}
    set theViewOptions to the icon view options of container window
    set arrangement of theViewOptions to not arranged
    set icon size of theViewOptions to 112
    set text size of theViewOptions to 13
    set background picture of theViewOptions to file ".background:$BG"
    set position of item "$APP_NAME" of container window to {170, 190}
    set position of item "Applications" of container window to {490, 190}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell
APPLESCRIPT
    [ $? -eq 0 ] || echo "  (окно установки получилось без оформления, но работать будет так же)"
  fi
  chmod -Rf go-w "$MNT" 2>/dev/null
  sync; sleep 2
  local TRY=0
  while ! hdiutil detach "$DEV" -quiet >/dev/null 2>&1; do
    TRY=$((TRY+1))
    if [ "$TRY" -ge 6 ]; then hdiutil detach "$DEV" -force -quiet >/dev/null 2>&1; break; fi
    sleep 2
  done
  hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -ov -o "$OUT" >/dev/null 2>&1 || return 1
  rm -rf "$RW" "$STAGE"
  [ -f "$OUT" ]
}
# DMG>>
if [ -n "$VER" ]; then DMGN="Lupik-v${VER}.dmg"; ZIPN="Lupik-v${VER}-app.zip"; else DMGN="Lupik.dmg"; ZIPN="Lupik-app.zip"; fi
SHARE=""
echo "… делаю установочный файл для друга"
if make_dmg "$BUILD/$DMGN"; then
  echo "✓ установочный файл для друга: $(pwd)/$BUILD/$DMGN"
  SHARE="$BUILD/$DMGN"
else
  ditto -c -k --keepParent "$APP" "$BUILD/$ZIPN" 2>/dev/null && echo "✓ (установочный образ не получился) архив для друга: $(pwd)/$BUILD/$ZIPN" && SHARE="$BUILD/$ZIPN"
fi

echo
echo "Готово! Открываю ЛУПИК."
open "$DEST/$APP_NAME"
[ -n "$SHARE" ] && open -R "$SHARE" 2>/dev/null
echo
pause_close
