#!/bin/bash
# =====================================================================
#  Сборка приложения ЛУПИК на этом Маке.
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

# 2) Компиляция: сразу для Intel и Apple (универсально); если не вышло — хотя бы для этого Мака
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
    echo "✓ собрано (для этого Мака)"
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
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp core.sh "$APP/Contents/Resources/core.sh"
[ -f update.conf ] && cp update.conf "$APP/Contents/Resources/update.conf"
chmod +x "$APP/Contents/Resources/core.sh" "$APP/Contents/MacOS/Lupik"
cp -R ui "$APP/Contents/Resources/ui"

# 4) Подпись «для себя» (без неё на новых Маках приложение не запустится) и снятие блокировки
codesign --force --deep --sign - "$APP" >>"$LOGF" 2>&1 && echo "✓ подписано"
xattr -cr "$APP" 2>/dev/null

# 5a) Если старый ЛУПИК сейчас запущен — закрываем (шлюз сам вернёт настройки Мака)
if pgrep -x Lupik >/dev/null 2>&1; then
  echo "… закрываю запущенный ЛУПИК"
  pkill -x Lupik 2>/dev/null
  sleep 3
fi

# 5) Кладём в «Программы» (для вас, пароль не нужен) и делаем архив для друга
DEST="$HOME/Applications"
mkdir -p "$DEST"
rm -rf "${DEST:?}/$APP_NAME"
cp -R "$APP" "$DEST/$APP_NAME" && echo "✓ ЛУПИК лежит в папке: $DEST"
VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist 2>/dev/null)
if [ -n "$VER" ]; then ZIPN="Lupik-v${VER}-app.zip"; else ZIPN="Lupik-app.zip"; fi
ditto -c -k --keepParent "$APP" "$BUILD/$ZIPN" 2>/dev/null && echo "✓ архив для друга: $(pwd)/$BUILD/$ZIPN"

echo
echo "Готово! Открываю ЛУПИК."
open "$DEST/$APP_NAME"
echo
pause_close
