#!/bin/sh
# Сборка SemaMac.app («Сёма у часов»): универсальный бинарник (arm64 и x86_64), бандл с
# номером версии и ad-hoc подпись. «./build.sh dist» — ещё и выпуск:
# dist/sema-mac.zip и dist/SHA256SUMS, их скачивает житель машины.
#
# Бандл нужен не для красоты: без него Центр уведомлений не принимает
# записи, а LSUIElement — единственный способ не показывать значок в Dock.
# Подпись ad-hoc: без неё arm64 не запускает бинарник вовсе, а Центр
# уведомлений отказывает бандлу. Карантина у приложения нет — его качает
# житель машины, а не браузер.
set -eu
cd "$(dirname "$0")"
VERSION=${VERSION:-$(./version.sh 2>/dev/null || echo 0.0.0-dev)}
BUILD=${VERSION%%-*}
# имя файла латиницей: кириллица в путях ломает архивы и скрипты
APP="build/SemaMac.app"
MIN=13.0

rm -rf build
mkdir -p "$APP/Contents/MacOS"
for arch in arm64 x86_64; do
	swiftc -O -target "$arch-apple-macos$MIN" -o "build/semadesk-$arch" Sources/desk.swift
done
lipo -create -output "$APP/Contents/MacOS/semadesk" build/semadesk-arm64 build/semadesk-x86_64
rm -f build/semadesk-arm64 build/semadesk-x86_64
sed -e "s/@ВЕРСИЯ@/$VERSION/g" -e "s/@СБОРКА@/$BUILD/g" Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "собрано: $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/semadesk"))"

if [ "${1:-}" = dist ]; then
	rm -rf dist
	mkdir -p dist
	# без ресурсных вилок и расширенных атрибутов: в архиве только файлы
	# бандла, иначе рядом легли бы служебные «._*»
	ditto -c -k --norsrc --noextattr --noacl --keepParent "$APP" dist/sema-mac.zip
	(cd dist && shasum -a 256 sema-mac.zip > SHA256SUMS)
	echo "выпуск: dist/sema-mac.zip"
fi
