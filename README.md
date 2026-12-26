# Ricoh SP 150SUw on an Apple silicon Mac

Native printing and scanning, with no Ricoh software and no Rosetta.

## Why this exists

The printer still works fine, but Ricoh's Mac drivers for it are built only for Intel processors. On an Apple silicon Mac they run through Rosetta, Apple's translation layer, and [Apple has said](https://developer.apple.com/news/?id=w5ngl9k2) that macOS 27 is the last release with general Rosetta support. After that, a perfectly good printer and scanner could stop working for no better reason than old software. It turns out the printer accepts PDF directly, and its scanner speaks a simple network protocol, so this project replaces both drivers with small native ones. It also shows the toner level, works around the ways the printer's firmware tends to hang, and writes down how everything works.

**Who made it:** the code, tests, icon and documentation were written by Claude Opus 5.6 (medium effort), Anthropic's AI model, working in Claude Code. The printer's owner directed the work and tested it on the real printer.

This is an independent project, not affiliated with or endorsed by Ricoh or Apple. It has been tested with one SP 150SUw on WiFi. Use it at your own risk.

## Install

Needs an Apple silicon Mac with macOS 13 or later, on the same WiFi as the printer.

1. Turn the printer on and wait until it is on WiFi.
2. Download [Install Ricoh Tools.pkg](ricoh-mac-kit/Install%20Ricoh%20Tools.pkg) and open it.
3. Follow the installer. macOS may block it first, because it is not signed with a paid Apple developer certificate. If you are comfortable with that, open System Settings, Privacy & Security, scroll down, choose Open Anyway, and open it again. You can also build it yourself, see below.
4. Open **Ricoh Scan** from Applications. When macOS asks to allow access to devices on the local network, choose Allow. Without it, scanning cannot work.
5. Print something and pick **Ricoh Driverless**.

If you clicked Don't Allow by mistake: System Settings, Privacy & Security, Local Network, turn on Ricoh Scan.

The package installs the Ricoh Scan app, the `ricoh` command, and the Ricoh Driverless printer with a small converter for PDFs the printer cannot read. If Ricoh Driverless is already there from an earlier version, it is updated.

## Use

**Ricoh Scan app:** put the page face down on the glass, choose quality and PDF or JPG, press Scan. Files go to Pictures, in the folder Ricoh Scans. The top line shows printer state and toner.

**Terminal:**

    ricoh scan page.pdf
    ricoh scan --dpi 150 page.jpg
    ricoh status
    ricoh status --raw

Scans are A4, color, one page at a time. The scanner always runs at 300 or 600 dpi; other sizes are made on the Mac. A page takes about 36 seconds at 300 dpi or less, and about 2.5 minutes at 600.

## When something is wrong

| Problem | Do this |
|---|---|
| "Cannot find the printer" or "not answering" | Turn the printer off, wait 10 seconds, turn it on, wait a minute |
| Still not found after that | WiFi may be switched off on the printer: hold its power key for 1 second |
| "The scanner stayed busy" | Another Mac may be scanning. If not, restart the printer |
| Red light, and a PDF does not print | Install version 1.3 or later. If it still happens, press the button on the printer, export the page as PNG and print that |
| Print job waits forever | Restart the printer; the job retries by itself |

Do not force quit the app during a scan. Press Cancel, or the scanner can hang.

## Remove

    sudo sh ricoh-mac-kit/uninstall.sh

## Rebuild and test

    cd ricoh-mac-kit
    sh build.sh
    python3 tests/filter_test.py "/Library/Printers/Ricoh_Driverless/pdf-compat"
    python3 tests/test.py "/Applications/Ricoh Scan.app/Contents/MacOS/ricoh"

The tests use a fake printer on the Mac itself; the real printer is not touched. Technical details are in [HOW-IT-WORKS.md](ricoh-mac-kit/HOW-IT-WORKS.md).

The icon is drawn by `icon/make-icon.swift`; the finished `src/AppIcon.icns` leaves out the 16 and 32 pixel versions, because macOS put those on a gray tile.

## License

[MIT](LICENSE)
