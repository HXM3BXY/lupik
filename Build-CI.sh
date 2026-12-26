#!/bin/bash
# =====================================================================
#  Автосборка ЛУПИК на GitHub.
#  Два канала (переменная LUPIK_CHANNEL, ставится в файле workflow):
#    test    — обычная загрузка файлов в main (workflow/build.yml).
#              Публикуется в ветку test. Её читает только тот ЛУПИК,
#              у которого в update.conf прописан канал test (обычно —
#              твой собственный, рабочий экземпляр).
#    release — запуск руками, кнопка "Run workflow" (workflow/release.yml,
#              "Отдать Руслану"). Публикуется в ветку release и обновляет
#              страницу "Releases" со значком .dmg. Её читает ЛУПИК
#              с каналом release — то есть Руслан. Пока ты не нажал эту
#              кнопку сам, обычные загрузки файлов до него не доходят.
#  Если переменная не задана — считаем, что это test (безопасный выбор
#  по умолчанию: без явной команды наружу, к Руслану, ничего не уходит).
# =====================================================================
set -euo pipefail
cd "$(dirname "$0")"

CHANNEL="${LUPIK_CHANNEL:-test}"
if [ "$CHANNEL" != "test" ] && [ "$CHANNEL" != "release" ]; then
  echo "::error::неизвестный канал LUPIK_CHANNEL=$CHANNEL (нужно test или release)"
  exit 1
fi

APP_NAME="ЛУПИК.app"
VOL="ЛУПИК"
OUT="out"

read -r VER BN _ < version.txt || true   # у последней строки может не быть перевода строки: read тогда возвращает 1, а set -e это убивал
[ -n "${VER:-}" ] && [ -n "${BN:-}" ] || { echo "::error::version.txt пустой или в неверном формате (пример: 2.29 40)"; exit 1; }
PL_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
PL_BN=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Info.plist)
if [ "$VER" != "$PL_VER" ] || [ "$BN" != "$PL_BN" ]; then
  echo "::error::version.txt ($VER $BN) не совпадает с Info.plist ($PL_VER $PL_BN)"
  exit 1
fi
echo "== ЛУПИК v$VER (сборка $BN), канал $CHANNEL"

# Подстраховка: если при загрузке файлы из папки ui случайно легли в корень репозитория,
# а не в ui, и они новее (по номеру версии в index.html) — берём их оттуда, как будто они лежат в ui.
IDX_FILES="index.html radio-tracks.js bogdan-voice-data.js gena-voice-data.js danilkin-voice-data.js radio-sfx-data.js gena.jpg danilkin.jpg"
ver_of() { local v; v=$(grep -o "U={cur:'[0-9.]*'" "$1" 2>/dev/null | head -1 | tr -cd '0-9.') || true; echo "${v:-0.0}"; }
newer() { awk -v a="$1" -v b="$2" 'BEGIN{split(a,x,".");split(b,y,".");exit !((x[1]*1000+x[2])>(y[1]*1000+y[2]))}'; }
if [ -f index.html ] && [ -d ui ]; then
  RV=$(ver_of index.html); UV=$(ver_of ui/index.html)
  if newer "$RV" "$UV"; then
    echo "== файлы интерфейса из корня новее (v$RV, а в ui v$UV): кладу их в ui"
    for f in $IDX_FILES; do [ -f "$f" ] && cp -f "$f" "ui/$f"; done
  fi
fi

# Старые картинки покадровой анимации речи кентов больше не нужны (анимацию убрали): не кладём их в приложение.
rm -f ui/*-typing.jpg 2>/dev/null || true

# Проверка перед сборкой: интерфейс должен быть той же версии, что и version.txt, а все файлы,
# которые он подключает (голоса, картинки, треки), должны лежать в ui. Иначе сборка останавливается
# с ошибкой и НИЧЕГО не публикуется: ни тебе, ни Руслану уйти кривая версия не может.
IV=$(ver_of ui/index.html)
if [ "$IV" != "$VER" ]; then
  echo "::error::в ui/index.html версия $IV, а в version.txt $VER: файлы интерфейса не загрузились или лежат не в своей папке. Сборка остановлена, ничего не опубликовано."
  exit 1
fi
# Если нужный файл не нашёлся в ui, но лежит в корне репозитория (так бывает, когда его когда-то загрузили не в ту папку), берём его оттуда.
for f in $(grep -o '<script[^>]*src="[^"]*"' ui/index.html | sed 's/.*src="//;s/"$//') $(grep -o "[A-Za-z0-9_-][A-Za-z0-9_-]*\.\(jpg\|png\)" ui/index.html | sort -u); do
  if [ ! -f "ui/$f" ] && [ -f "$f" ]; then cp -f "$f" "ui/$f" && echo "== файла ui/$f не было, взял из корня"; fi
done
MISS=""
for f in $(grep -o '<script[^>]*src="[^"]*"' ui/index.html | sed 's/.*src="//;s/"$//'); do [ -f "ui/$f" ] || MISS="$MISS $f"; done
for f in $(grep -o "[A-Za-z0-9_-][A-Za-z0-9_-]*\.\(jpg\|png\)" ui/index.html | sort -u); do [ -f "ui/$f" ] || MISS="$MISS $f"; done
if [ -f ui/radio-tracks.js ]; then
  for f in $(grep -o '"f":"[^"]*"' ui/radio-tracks.js | sed 's/"f":"//;s/"$//'); do [ -f "ui/tracks/$f" ] || MISS="$MISS tracks/$f"; done
fi
if [ -n "$MISS" ]; then
  echo "::error::в ui не хватает файлов:$MISS. Сборка остановлена, ничего не опубликовано."
  exit 1
fi
echo "== файлы интерфейса на месте, версия ui $IV"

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
# эта сборка будет обновляться из своей ветки ($CHANNEL) и только из неё
sed "s/^BRANCH=.*/BRANCH=$CHANNEL/" update.conf > "$APP/Contents/Resources/update.conf"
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

# 4) Ветка канала ($CHANNEL): исходники + готовая сборка в одном коммите
REMOTE="${LUPIK_REMOTE:-https://x-access-token:${GITHUB_TOKEN:-}@github.com/${GITHUB_REPOSITORY:-}.git}"
R="$OUT/relrepo"; rm -rf "$R"; mkdir -p "$R"
git archive HEAD | tar -x -C "$R"
rm -rf "$R/.github"
# Исходники в ветке нужны только для проверки файлов; программа берётся из готовой сборки dist/Lupik-app.zip.
# Тяжёлое (голоса, картинки, треки) в копию не кладём: иначе скачиваемый архив получается вдвое больше.
if [ -d "$R/ui" ]; then
  find "$R/ui" -mindepth 1 -maxdepth 1 ! -name index.html -exec rm -rf {} +
fi
# случайно попавшие в корень файлы интерфейса в копию ветки не нужны; index.html в ui берём уже исправленный
for f in $IDX_FILES; do rm -f "$R/$f"; done
[ -d "$R/ui" ] && cp -f ui/index.html "$R/ui/index.html"
sed -i.bak "s/^BRANCH=.*/BRANCH=$CHANNEL/" "$R/update.conf" && rm -f "$R/update.conf.bak"
mkdir -p "$R/dist"; cp dist/Lupik-app.zip "$R/dist/Lupik-app.zip"
(
  cd "$R"
  git init -q -b "$CHANNEL"
  git config user.name "lupik-build"
  git config user.email "lupik-build@users.noreply.github.com"
  git add -A
  git commit -q -m "ЛУПИК v$VER (сборка $BN, канал $CHANNEL)"
  git push -q -f "$REMOTE" "$CHANNEL"
)
echo "== ветка $CHANNEL обновлена"

# 5) Страница «Releases» (значок .dmg для Руслана) — только когда это
#    настоящая отдача в канал release, не обычный тестовый пуш
if [ "$CHANNEL" = "release" ] && [ -f "$DMG" ] && command -v gh >/dev/null 2>&1 && [ -n "${GITHUB_REPOSITORY:-}" ]; then
  TAG="v$VER"
  gh release delete "$TAG" --yes --cleanup-tag >/dev/null 2>&1 || true
  gh release create "$TAG" "$DMG" --title "ЛУПИК v$VER" --latest \
    --notes "Установка: скачайте файл Lupik-v$VER.dmg, откройте его и перетащите ЛУПИК в папку «Программы»." \
    || echo "::warning::не получилось создать страницу релиза"
fi
echo "== готово (канал $CHANNEL)"
