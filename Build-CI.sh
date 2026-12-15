#!/bin/bash
# =====================================================================
#  Автосборка ЛУПИК на GitHub (запускается сама после каждой загрузки
#  новых файлов в репозиторий; руками запускать не нужно).
#  Делает: программу для Intel и Apple, установочный файл .dmg,
#  выкладывает готовую сборку в ветку release (оттуда обновляется
#  сама программа) и в «Releases» (оттуда скачивают установочный файл).
# =====================================================================
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="ЛУПИК.app"
VOL="ЛУПИК"
OUT="out"

read -r VER BN _ < version.txt
PL_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
PL_BN=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Info.plist)
if [ "$VER" != "$PL_VER" ] || [ "$BN" != "$PL_BN" ]; then
  echo "::error::version.txt ($VER $BN) не совпадает с Info.plist ($PL_VER $PL_BN)"
  exit 1
fi
echo "== ЛУПИК v$VER (сборка $BN)"

rm -rf "$OUT" dist; mkdir -p "$OUT" dist

# 1) Компиляция сразу для Intel и Apple Silicon
echo "== компиляция"
swiftc -O -swift-version 5 -target arm64-apple-macos12.0 -o "$OUT/L-arm64" main.swift
swiftc -O -swift-version 5 -target x86_64-apple-macos12.0 -o "$OUT/L-x86" main.swift

APP="$OUT/$APP_NAME"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$OUT/L-arm64" "$OUT/L-x86" -output "$APP/Contents/MacOS/Lupik"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/LupikIcon.icns"
cp core.sh "$APP/Contents/Resources/core.sh"
# сборки с GitHub берут обновления из ветки release (там лежит готовая сборка)
sed 's/^BRANCH=.*/BRANCH=release/' update.conf > "$APP/Contents/Resources/update.conf"
cp -R ui "$APP/Contents/Resources/ui"
chmod +x "$APP/Contents/Resources/core.sh" "$APP/Contents/MacOS/Lupik"
codesign --force --deep --sign - "$APP"
xattr -cr "$APP" || true
codesign --verify --deep "$APP"
echo "== программа собрана"

# 2) Архив с готовой программой (его качает самообновление)
ditto -c -k --keepParent "$APP" dist/Lupik-app.zip

# 3) Установочный файл: открыл, перетащил в «Программы»
make_dmg() {
  local dmg="$1" bg="dmg/bg.png"
  if tiffutil -cathidpicheck dmg/bg.png dmg/bg@2x.png -out "$OUT/bg.tiff" >/dev/null 2>&1; then bg="$OUT/bg.tiff"; fi
  if python3 -m venv "$OUT/venv" >/dev/null 2>&1 && "$OUT/venv/bin/pip" install --quiet dmgbuild >/dev/null 2>&1; then
    if "$OUT/venv/bin/dmgbuild" -s dmg/settings.py -D app="$APP" -D bg="$bg" -D icon="AppIcon.icns" "$VOL" "$dmg"; then
      return 0
    fi
  fi
  echo "dmgbuild не вышел, делаю простой образ без оформления"
  rm -rf "$OUT/stage" "$dmg"; mkdir -p "$OUT/stage"
  cp -R "$APP" "$OUT/stage/"
  ln -s /Applications "$OUT/stage/Applications"
  hdiutil create -volname "$VOL" -srcfolder "$OUT/stage" -ov -format UDZO "$dmg"
}
DMG="$OUT/Lupik-v$VER.dmg"
make_dmg "$DMG" || echo "::warning::установочный файл не получился"

# 4) Ветка release: исходники + готовая сборка в одном коммите
REMOTE="${LUPIK_REMOTE:-https://x-access-token:${GITHUB_TOKEN:-}@github.com/${GITHUB_REPOSITORY:-}.git}"
R="$OUT/relrepo"; rm -rf "$R"; mkdir -p "$R"
git archive HEAD | tar -x -C "$R"
rm -rf "$R/.github"
sed -i.bak 's/^BRANCH=.*/BRANCH=release/' "$R/update.conf" && rm -f "$R/update.conf.bak"
mkdir -p "$R/dist"; cp dist/Lupik-app.zip "$R/dist/Lupik-app.zip"
(
  cd "$R"
  git init -q -b release
  git config user.name "lupik-build"
  git config user.email "lupik-build@users.noreply.github.com"
  git add -A
  git commit -q -m "ЛУПИК v$VER (сборка $BN)"
  git push -q -f "$REMOTE" release
)
echo "== ветка release обновлена"

# 5) Страница «Releases»: оттуда скачивают установочный файл
if [ -f "$DMG" ] && command -v gh >/dev/null 2>&1 && [ -n "${GITHUB_REPOSITORY:-}" ]; then
  TAG="v$VER"
  gh release delete "$TAG" --yes --cleanup-tag >/dev/null 2>&1 || true
  gh release create "$TAG" "$DMG" --title "ЛУПИК v$VER" --latest \
    --notes "Установка: скачайте файл Lupik-v$VER.dmg, откройте его и перетащите ЛУПИК в папку «Программы»." \
    || echo "::warning::не получилось создать страницу релиза"
fi
echo "== готово"
