#!/bin/zsh
# Compila Repisa.app. Uso:
#   ./build.sh            → compila en build.noindex/Repisa.app
#   ./build.sh install    → además la instala en /Applications y la abre
#   ./build.sh check      → solo pasa las pruebas del modelo (no toca la app ni sus preferencias)
set -euo pipefail
cd "${0:A:h}"

if [[ "${1:-}" == "check" ]]; then
  OUT=$(mktemp -d)
  trap 'rm -rf "$OUT"' EXIT
  swiftc -target arm64-apple-macos14.0 Sources/{ShelfView,Store,Scanner,StatsUsage,Shortcut}.swift \
    tools/check-store.swift -o "$OUT/check"
  "$OUT/check"
  exit
fi

APP=build.noindex/Repisa.app   # .noindex: Spotlight no la indexa como una app más
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# macOS asocia el permiso de Accesibilidad a la firma: con un certificado estable se conserva
# al recompilar (con firma ad hoc se pierde cada vez).
IDENTITY="SnapAnswer Local Signing"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework Carbon -framework ApplicationServices -framework ScreenCaptureKit \
  Sources/*.swift -o "$APP/Contents/MacOS/Repisa"

[[ -f Resources/AppIcon.icns ]] || swift tools/make-icon.swift "$PWD"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Repisa</string>
  <key>CFBundleDisplayName</key><string>Repisa</string>
  <key>CFBundleIdentifier</key><string>local.repisa</string>
  <key>CFBundleExecutable</key><string>Repisa</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>UTExportedTypeDeclarations</key>
  <array><dict>
    <key>UTTypeIdentifier</key><string>local.repisa.shelf-item</string>
    <key>UTTypeDescription</key><string>Icono de Repisa</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string></array>
  </dict></array>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

if security find-identity -p codesigning 2>/dev/null | grep -q "$IDENTITY" && codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null; then
  echo "✓ Firmada con «$IDENTITY»"
else
  codesign --force --sign - "$APP"
  echo "⚠︎ Firma ad hoc: macOS pedirá de nuevo el permiso de Accesibilidad tras cada compilación"
fi
echo "✓ Compilada: $APP"

if [[ "${1:-}" == "install" ]]; then
  # Cierre ordenado: así termina con éxito y el arranque automático (KeepAlive) no la relanza
  # con la versión vieja antes de copiar la nueva.
  osascript -e 'tell application id "local.repisa" to quit' >/dev/null 2>&1 || true
  for _ in {1..30}; do pgrep -x Repisa >/dev/null || break; sleep 0.1; done
  pkill -x Repisa 2>/dev/null || true
  sleep 0.3
  rm -rf /Applications/Repisa.app
  cp -R "$APP" /Applications/
  touch /Applications/Repisa.app
  "$LSREGISTER" -f /Applications/Repisa.app
  "$LSREGISTER" -u "$PWD/$APP" 2>/dev/null || true
  open /Applications/Repisa.app
  echo "✓ Instalada en /Applications y en ejecución"
fi
