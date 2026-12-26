#!/bin/sh
# Builds "Install Ricoh Tools.pkg" (Apple silicon, macOS 13 or later). Needs Xcode Command Line Tools.
set -e
cd "$(dirname "$0")"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
APP="$WORK/root/Applications/Ricoh Scan.app/Contents"
mkdir -p "$APP/MacOS" "$APP/Resources" "$WORK/root/usr/local/bin" "$WORK/scripts"
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 src/*.swift -o "$APP/MacOS/ricoh"
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 filter/pdf-compat.swift -o "$APP/Resources/pdf-compat"
codesign --force --sign - "$APP/Resources/pdf-compat"
cp src/Info.plist "$APP/"
cp src/Ricoh_Driverless.ppd src/AppIcon.icns "$APP/Resources/"
codesign --force --sign - "$WORK/root/Applications/Ricoh Scan.app"
ln -s "/Applications/Ricoh Scan.app/Contents/MacOS/ricoh" "$WORK/root/usr/local/bin/ricoh"
cp pkg-scripts/postinstall "$WORK/scripts/"; chmod 755 "$WORK/scripts/postinstall"
pkgbuild --analyze --root "$WORK/root" "$WORK/parts.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$WORK/parts.plist"
pkgbuild --root "$WORK/root" --component-plist "$WORK/parts.plist" --scripts "$WORK/scripts" \
    --identifier local.ricoh-scan --version 1.3 --ownership recommended "$WORK/ricoh.pkg" >/dev/null
cat > "$WORK/dist.xml" <<X
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>Ricoh Tools</title>
  <options customize="never" hostArchitectures="arm64" require-scripts="false"/>
  <volume-check><allowed-os-versions><os-version min="13.0"/></allowed-os-versions></volume-check>
  <choices-outline><line choice="all"/></choices-outline>
  <choice id="all" title="Ricoh Tools"><pkg-ref id="local.ricoh-scan"/></choice>
  <pkg-ref id="local.ricoh-scan" version="1.3">ricoh.pkg</pkg-ref>
</installer-gui-script>
X
productbuild --distribution "$WORK/dist.xml" --package-path "$WORK" "$WORK/named.pkg" >/dev/null
# Repack without file owners: productbuild records the name of the user who built it
mkdir "$WORK/flat"
(cd "$WORK/flat" && xar -xf "$WORK/named.pkg" && xar --distribution --compression none -cf "$WORK/clean.pkg" *)
mv "$WORK/clean.pkg" "Install Ricoh Tools.pkg"
echo "Built: $(pwd)/Install Ricoh Tools.pkg"
