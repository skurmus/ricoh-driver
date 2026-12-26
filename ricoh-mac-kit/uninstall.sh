#!/bin/sh
# Removes everything the package installed. Usage: sudo sh uninstall.sh
[ "$(id -u)" = 0 ] || { echo "Run it with: sudo sh uninstall.sh"; exit 1; }
lpadmin -x Ricoh_Driverless
rm -f /usr/local/bin/ricoh
rm -rf "/Applications/Ricoh Scan.app" /Library/Printers/Ricoh_Driverless
pkgutil --forget local.ricoh-scan
echo "Removed. Your scans in Pictures are untouched."
