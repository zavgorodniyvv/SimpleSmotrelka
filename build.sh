#!/bin/bash
# Сборка SimpleSmotrelka.app без Xcode — только Command Line Tools.
# build.sh            — только собрать в build/
# build.sh --install  — собрать, заменить /Applications/SimpleSmotrelka.app и сделать просмотрщиком картинок по умолчанию
set -euo pipefail

cd "$(dirname "$0")"

NAME="SimpleSmotrelka"
APP="build/$NAME.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Постоянная подпись: с ней macOS не спрашивает доступ к папкам заново после каждой пересборки.
# Сертификат самоподписанный, лежит в отдельной связке ~/Library/Keychains/smotrelka-signing.keychain-db
# (пароль связки: smotrelka) — так codesign не спрашивает разрешения в окне.
SIGN_ID="Smotrelka Local Signing"
SIGN_KC="$HOME/Library/Keychains/smotrelka-signing.keychain-db"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 \
	-target arm64-apple-macos14.0 \
	-sdk "$(xcrun --show-sdk-path)" \
	-o "$APP/Contents/MacOS/$NAME" \
	Sources/*.swift

cp Info.plist "$APP/Contents/Info.plist"
[[ -f AppIcon.icns ]] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

if [[ -f "$SIGN_KC" ]] && security unlock-keychain -p smotrelka "$SIGN_KC" 2>/dev/null; then
	codesign --force --keychain "$SIGN_KC" --sign "$SIGN_ID" "$APP"
else
	echo "Нет связки $SIGN_KC — подписываю ad-hoc (после пересборки macOS снова спросит доступ к папкам)"
	codesign --force --sign - "$APP"
fi

echo "Собрано: $APP"

if [[ "${1:-}" == "--install" ]]; then
	pkill -x "$NAME" 2>/dev/null || true
	pkill -x Smotrelka 2>/dev/null || true   # старое имя (до переименования)
	if [[ -d /Applications/Smotrelka.app ]]; then
		"$LSREGISTER" -u /Applications/Smotrelka.app 2>/dev/null || true
		rm -rf /Applications/Smotrelka.app
	fi
	rm -rf "/Applications/$NAME.app"
	cp -R "$APP" "/Applications/$NAME.app"
	# Копия в build/ с тем же bundle ID иначе может перехватить регистрацию у /Applications.
	"$LSREGISTER" -u "$PWD/$APP" 2>/dev/null || true
	"$LSREGISTER" -f -R "/Applications/$NAME.app"
	"/Applications/$NAME.app/Contents/MacOS/$NAME" --register
	echo "Установлено: /Applications/$NAME.app"
fi
