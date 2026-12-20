#!/bin/sh
# Сборка SemaDesk.app (приложение Sema Desk): универсальный бинарник (arm64 и x86_64), бандл с
# номером версии и ad-hoc подпись. «./build.sh dist» — ещё и выпуск:
# dist/sema-desk.zip и dist/SHA256SUMS, их скачивает агент.
#
# Бандл нужен не для красоты: без него Центр уведомлений не принимает
# записи, а LSUIElement — единственный способ не показывать значок в Dock.
# Подпись ad-hoc: без неё arm64 не запускает бинарник вовсе, а Центр
# уведомлений отказывает бандлу. Карантина у приложения нет — его качает
# агент, а не браузер.
set -eu
cd "$(dirname "$0")"
VERSION=${VERSION:-$(./version.sh 2>/dev/null || echo 0.0.0-dev)}
BUILD=${VERSION%%-*}
# имя файла латиницей: кириллица в путях ломает архивы и скрипты
APP="build/SemaDesk.app"
MIN=13.0

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Brand/SemaDesk.icns Brand/SemaTemplate.png Brand/SemaTemplate@2x.png \
    Brand/SemaOfflineTemplate.png Brand/SemaOfflineTemplate@2x.png "$APP/Contents/Resources/"
for arch in arm64 x86_64; do
	swiftc -O -target "$arch-apple-macos$MIN" -o "build/SemaDesk-$arch" Sources/desk.swift
done
lipo -create -output "$APP/Contents/MacOS/SemaDesk" build/SemaDesk-arm64 build/SemaDesk-x86_64
rm -f build/SemaDesk-arm64 build/SemaDesk-x86_64
sed -e "s/@ВЕРСИЯ@/$VERSION/g" -e "s/@СБОРКА@/$BUILD/g" Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "собрано: $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/SemaDesk"))"

if [ "${1:-}" = dist ]; then
	rm -rf dist
	mkdir -p dist
	# без ресурсных вилок и расширенных атрибутов: в архиве только файлы
	# бандла, иначе рядом легли бы служебные «._*»
	ditto -c -k --norsrc --noextattr --noacl --keepParent "$APP" dist/sema-desk.zip
	(cd dist && shasum -a 256 sema-desk.zip > SHA256SUMS)
	echo "выпуск: dist/sema-desk.zip"
fi
