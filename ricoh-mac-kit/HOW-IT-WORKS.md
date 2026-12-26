# How the RICOH SP 150SUw works

Everything found from 22 to 26 December 2026. Each part says how sure we are:

- **Tested**: seen working on the real printer.
- **From code**: read out of Ricoh's own Mac software, not yet seen on the printer.
- **Idea**: reasoning, not tested.

## 1. Short version

- **Printing:** the printer accepts PDF directly over standard network printing (IPP). No driver needed. Tested.
- **Scanning:** Ricoh's own simple protocol on TCP port 53010. We speak it natively. Tested with full A4 pages at 300 and 600 dpi.
- **Toner and state:** one SNMP question. Tested.
- **Firmware:** fragile, and there is no update to install. We avoid what upsets it.

## 2. The printer

| | |
|---|---|
| Type | Mono laser, 18 ppm, one sided, 600 dpi, flatbed color scanner |
| Name on the network | `Ricoh.local`, shown as "RICOH SP 150 (WiFi)" |
| Open TCP ports | 23, 80, 443, 515, 631 (IPP), 9100 (raw print), 53010 (scan) |
| Web page | `https://Ricoh.local/setipp.asp`, needs the admin password |
| AirPrint | Announces `_ipp`, `_ipps`, `_pdl-datastream` |
| AirScan | No. `/eSCL/ScannerCapabilities` returns 404 |
| WiFi | 2.4 GHz only, WPA2 (reported by the xoss project, section 8) |

When asleep it can refuse the first connection. A ping or a second try wakes it.

## 3. Printing

### What we use (tested)

`ipp://Ricoh.local:631/ipp/print`. It takes PDF (up to 32 MB), JPEG (up to 16 MB) and URF. A4 default, 4 mm margins. The PDF is passed through untouched, except for the case below. Test page: about 28 seconds, correct.

**Firmware bug that hides this:** `lpadmin -m everywhere` fails with "Unable to create PPD file". macOS asks for `all,media-col-database` in one request and this printer answers with only the second part. The way around it:

    /System/Library/Printers/Libraries/ipp2ppd ipp://Ricoh.local:631/ipp/print \
      "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/PrintCore.framework/Versions/A/Resources/AirPrint.ppd" > d.ppd
    lpadmin -p Ricoh_Driverless -D "Ricoh Driverless" -E -v ipp://Ricoh.local:631/ipp/print -P d.ppd

The result is saved as `src/Ricoh_Driverless.ppd`, so the installer works even when the printer is off.

**PDFs the printer drops:** a PDF with JPEG 2000 images (`/JPXDecode`) made the red light come on; after pressing the button nothing was printed. The printer still reported the job as completed, with 0 pages after about 3 seconds, so the Mac shows no error. Seen twice with one PDF, on 26 December 2026. JPEG 2000 is the likely cause but not proven alone: the same page also had a 1 bit mask.

Since version 1.3 the queue runs every PDF through `/Library/Printers/Ricoh_Driverless/pdf-compat` (source: `filter/pdf-compat.swift`). Pages with JPEG 2000 or JBIG2 images are sent as 600 dpi gray images. All other PDFs pass through byte for byte. The page that failed then printed.

To see what was really sent for a job, fetch it from CUPS with the operation CUPS-Get-Document and look at the `/Filter` entries.

Limits: no toner saving or darkness setting, and grays print dark (80 to 100% look nearly alike). Ricoh's old queue has those settings.

### Ricoh's own driver (v1.163)

All of it is Intel only and needs Rosetta. Apple has said macOS 27 is the last release with general Rosetta support: https://developer.apple.com/news/?id=w5ngl9k2

It sends "LHPL" to port 9100: a PJL header, `@PJL ENTER LANGUAGE=LHPL`, then `ESC LH@sj` (job), `ESC LH@sp` (page), a JBIG1 image, `ESC LH@ep` (end of page). If we ever need it, two open source projects already produce it natively (section 8).

## 4. Scanning

### Why Ricoh's scanning was slow

The driver scans at 300 dpi whatever you ask for (600 above 300), sends the page uncompressed (about 26 MB for A4 color) and shrinks it on the Mac. Rosetta adds only 0.1 to 1.1 seconds. The time goes to the scan head and WiFi, so a native app is not dramatically faster. What it buys is independence from Rosetta and fewer hangs.

### Protocol (tested, except where noted)

TCP 53010, little endian, not encrypted, one client at a time.

**Commands**, 8 bytes: `S`, letter, 0, 0, then payload length as u32.

| Letter | Meaning |
|---|---|
| `l` | Lock the scanner |
| `i` | Settings, 160 byte payload. This also starts the scan |
| `a` | Abort |
| `u` | Unlock |

`V` (version), `M` (gamma) and `f` also exist in Ricoh's library. Not used.

**Replies**, 8 bytes:

- `s`, status, detail, zeros. Status 0 is OK.
- `d`, 0, 0, 0, u32 length, then that much image data.

**One scan:** `l`, OK, `i`, OK, many `d` blocks, OK, `u`, OK.

**Busy replies to a lock:** `73 03 06` while warming up after power on, `73 02 04` while the head returns. The scanner then closes the connection, so reconnect and try again each second.

**Settings**, 40 u32 words:

| Word | Value |
|---|---|
| 0 | 0 = glass, 1 = document feeder |
| 1 to 4 | 0 (3 and 4 are a timestamp in Ricoh's version) |
| 5, 6 | 8500, 11690 (page size in 1/1000 inch) |
| 7 to 12 | -127, 127, 1, -127, 127, 1 |
| 13 | 0 = uncompressed, 1 = JPEG |
| 14 to 17 | 7, 5100, -945, 1000 |
| 18, 19 | 4 = color, 24 bits (2 = gray, 1 = line art) |
| 22, 23 | dpi, dpi |
| 24, 25 | x and y offset |
| 26, 27 | width (multiple of 32), height (multiple of 4) in pixels |
| 34 | same as word 13 |
| 35, 37 | 1, 1 |
| others | 0 |

Image data is plain RGB, 3 bytes per pixel, rows of width x 3. A4 at 300 dpi is 2496 x 3508.

### What works on the real scanner

| Setting | Result |
|---|---|
| 300 dpi uncompressed, 2 inch strip | Works, clean. First data at 1.4 s, done at 5.9 s |
| 300 dpi, full A4 page | Works with the native app: 2481 x 3507, sharp, 5 pt text readable. Takes about 36 s in all. With the paper in the marked corner all four edges are captured; a shifted first scan was only paper placement |
| 600 dpi, full A4 page | Works with the native app: 4962 x 7014, takes 2 min 29 s. Edges slightly smoother than 300 dpi; on ordinary text the gain is small |
| 150 dpi | Data arrives but the picture is garbage |
| 75 dpi | No answer, then the printer left the network |
| JPEG mode | Accepted, then no data ever. Same with Ricoh's own library |

So: **only 300 and 600 dpi uncompressed, and resize on the Mac.**

## 5. Toner and state (reading tested, most state codes from code)

SNMP v1 GET, community `public`, UDP 161, OID **1.3.6.1.4.1.26266.86.10.1.1.1.1.0**.

The answer is a text containing `STS:` and 144 base64 characters, which decode to 108 bytes:

| Byte | Meaning |
|---|---|
| 0 | Black toner percent, low 7 bits |
| 1, 2, 3 | Cyan, magenta, yellow. Meaningless on this printer |
| 5 | Low 4 bits: used only when byte 9 is not a known code |
| 9 | State, see below |
| 103 | Extra detail for some states |

Why byte 0 is black: Ricoh's monitor stores the four values in the order of its labels Y, M, C, K, and prints them as C, M, Y, K. Both orders put byte 0 at K.

| Byte 9 | State |
|---|---|
| 00 | Ready |
| 01 | Printing |
| 02 | Power saver |
| 03 | Warming up |
| 04 | Canceling a job |
| 07, 60, 62 to 64, 6a to 6c | Processing |
| 6d | Not in Ricoh's table. Seen on the real printer right after a scan, back to Ready within a minute; meaning unknown |
| 7f, 80, c5 | Out of toner |
| 81 | Toner low |
| 82 | Starting up |
| bc to c0 | Paper jam |
| c1 | Cover is open |
| c2 | Out of memory |
| c3 | Out of paper |
| c4 | Paper problem |
| ca | Needs attention |
| cf | Error |

**Seen on the real printer, 24 December 2026:** toner 70% (byte 0 = 0x46), bytes 1 to 3 all zero as expected for a black only printer, state 02 (Power saver) while idle. The other states have not been seen live. The 70% has not been compared with another source.

IPP does not help here: this printer reports no toner over IPP and calls itself "MFG:Test;MDL:Printer".

Worth one careful, read only try later: the standard printer counters, `1.3.6.1.2.1.43.11.1.1` (supplies) and `1.3.6.1.2.1.43.10.2.1.4` (page count).

## 6. Other maintenance functions (from code, not used)

Ricoh's app at `/Applications/RICOH/RICOH SP 150SU_SP 150/RICOH Printer.app` sends small binary commands:

    4d 3c 2b 1a | group | code | length (u16) | payload

The network version uses TCP port 9100 (`0x238c` in the code). How the length and the replies work was only partly decoded.

| Function | Get / set group | Code | Size |
|---|---|---|---|
| Printer information | 1 / 2 | 1 | 0x1a0 |
| Page counters | 1 / 2 | 0x15 | 0x14 |
| Non genuine toner setting | 1 / 2 | 7 | 4 |
| Print density | 1 / 2 | 0x14 | 4 |
| Temperature and humidity | 6 | 1 | 8 |
| WiFi status | 1 / 2 | 0x24 | 0x28 |
| WiFi settings | 6 | 1 | 0xb7 |

The code is shared with other printer models, so some of these may do nothing here. Independent support: the xoss project found the same `4d 3c 2b 1a` header over USB, with toner end, power save and power off settings behind command 0x107.

**Never send set commands or guessed commands.** The network port is also the print port, so a wrong byte could print garbage, hang the printer or change its WiFi settings. Over USB, the xoss tool is the safer route.

## 7. Can the firmware problems be improved?

**The firmware itself: no.** Ricoh lists no firmware for the SP 150SUw. There is one for the USB only SP 150SU (01.03.00, 2016, Windows). Do not install it: it is for a different model and could kill the printer. Writing our own firmware is not realistic without source code, documentation or a way to recover from a failure.

**What triggers trouble: yes, mostly avoidable.**

| Trigger seen | What the kit does |
|---|---|
| Client disappears during a scan | Always sends abort and unlock, also on Cancel, quit and Ctrl-C |
| 75 and 150 dpi, JPEG mode | Never requested |
| Asleep, first tries rejected | Tries 4 times, 1 second apart (since version 1.1) |
| Connecting while busy | Waits and retries once a second, 30 times |
| Printer drops off during a print | The installed queue keeps the job and retries instead of pausing |
| Constant background checking | Toner is read only when the app opens or you press Refresh |

It cannot help if the app is force quit, the Mac sleeps or WiFi drops in the middle of a scan.

Ricoh's background status monitor was not running and has no startup item on the Mac we checked, so it is not the cause of the drops there.

**Worth doing at home, in this order (ideas, not tested):**

1. **Fixed address.** In the router, reserve an address for the printer. This removes problems with renewing or changing the address.
2. **Steady 2.4 GHz.** Use a fixed channel (1, 6 or 11) at 20 MHz, WPA2, and turn off band steering for this device if the router allows it.
3. **Check the power key.** Ricoh's app says holding it for 1 second switches WiFi on. The same press may switch it off, which looks exactly like "dropped off the network".
4. **Sleep settings.** On the printer's web page, look for a longer sleep delay, and turn off automatic power off if it is there. Needs the admin password.
5. **Smart plug.** Restarting it is the known cure, so a plug makes that easy from a distance. Do not cut power while it prints or on a tight schedule: a laser printer should cool down first.
6. **USB, the real fix.** If it still drops, connect it by USB to an always on small computer that shares it on the network. That removes its weakest part, the WiFi. It costs a device and some setup, and scanning over USB would need new work: we only know the network scan protocol.

Start with 1 to 3; they are free. Go to 6 only if that is not enough.

## 8. Other people's work

- https://github.com/xoss/ricoh-sp150-lhpl : native USB print driver and WiFi setup tool for this family, GPL-2.0
- https://github.com/Wiredframe/ricoh-sp150-macos-tahoe : native USB printing for the SP 150, MIT plus GPL parts
- https://bbs.archlinux.org/viewtopic.php?id=221160 : Linux scanning with Ricoh's SANE driver over USB
- Ricoh downloads: https://support.ricoh.com/bb/html/dr_ut_e/re2/model/sp150suw/sp150suwen.htm

No code from any of them, or from Ricoh, is in this kit.

## 9. What was tested

| | |
|---|---|
| Driverless printing | Real printer |
| PDF converter | Real printer, 26 December 2026: the PDF that failed twice printed from Preview with version 1.3 installed |
| Scan protocol, 300 dpi strip | Real printer, with the earlier Python version |
| Ricoh Scan app and `ricoh` command 1.1, full page at 300 dpi | Real printer, 24 December 2026 |
| `ricoh` command 1.1, full page at 600 dpi | Real printer, 24 December 2026 |
| Cancel and sleep retries | Fake printer only |
| Toner and state | Real printer: toner 70%, Power saver. Other states: fake printer only |
| Installer | Built, unpacked, checked; its printer setup step was run on this Mac. Then installed on this Mac |

## 10. Mistakes not to repeat

- Do not probe port 53010 with `nc` or a port scanner. It can hang the scanner.
- Do not kill a program in the middle of a scan.
- A lock reply is the safe way to ask if the scanner is free. Unlock afterwards.
- Data arriving does not mean the scan is good: at 150 dpi the byte count looked fine and the picture was garbage.
