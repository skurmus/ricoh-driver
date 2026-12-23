import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct PrinterError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

let powerCycleHint = "Turn the printer off, wait 10 seconds, turn it on, and give it a minute to rejoin WiFi."

/// Host name the printer announces. Override with RICOH_HOST or `ricoh --host`.
var printerHost = ProcessInfo.processInfo.environment["RICOH_HOST"] ?? "Ricoh.local"

// MARK: - Sockets

/// Small blocking socket with timeouts. `cancelled` is polled while waiting.
final class Socket {
    private let fd: Int32
    var cancelled: () -> Bool = { false }

    init(host: String, port: UInt16, udp: Bool = false, timeout: Double = 6) throws {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = udp ? SOCK_DGRAM : SOCK_STREAM
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let info = list else {
            throw PrinterError("Cannot find the printer (\(host)) on this network. \(powerCycleHint)")
        }
        defer { freeaddrinfo(list) }
        fd = socket(AF_INET, info.pointee.ai_socktype, 0)
        guard fd >= 0 else { throw PrinterError("Cannot open a network socket.") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        if connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) != 0 {
            var problem: Int32 = 0, size = socklen_t(4)
            if errno != EINPROGRESS || !ready(POLLOUT, timeout)
                || getsockopt(fd, SOL_SOCKET, SO_ERROR, &problem, &size) != 0 || problem != 0 {
                throw PrinterError("The printer is not answering. \(powerCycleHint)")
            }
        }
    }

    deinit { close(fd) }

    private func ready(_ events: Int32, _ timeout: Double) -> Bool {
        var p = pollfd(fd: fd, events: Int16(events), revents: 0)
        return poll(&p, 1, Int32(timeout * 1000)) > 0
    }

    func send(_ data: Data) throws {
        var rest = data
        while !rest.isEmpty {
            guard ready(POLLOUT, 6) else { throw PrinterError("The printer stopped accepting data.") }
            let n = rest.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            guard n > 0 else { throw PrinterError("The connection to the printer was lost.") }
            rest = Data(rest.dropFirst(n))
        }
    }

    /// Up to `max` bytes. Empty data means the printer closed the connection.
    func receive(max: Int, timeout: Double) throws -> Data {
        let end = Date().addingTimeInterval(timeout)
        while !ready(POLLIN, 0.25) {
            if cancelled() { throw CancellationError() }
            if Date() > end { throw PrinterError("The printer stopped responding. \(powerCycleHint)") }
        }
        if cancelled() { throw CancellationError() }
        var buffer = [UInt8](repeating: 0, count: max)
        let n = recv(fd, &buffer, max, 0)
        guard n >= 0 else { throw PrinterError("The connection to the printer was lost (\(String(cString: strerror(errno)))).") }
        return Data(buffer.prefix(n))
    }

    func read(_ count: Int, timeout: Double) throws -> Data {
        var data = Data(capacity: count)
        while data.count < count {
            let part = try receive(max: min(65536, count - data.count), timeout: timeout)
            if part.isEmpty { throw PrinterError("The printer closed the connection.") }
            data.append(part)
        }
        return data
    }
}

// MARK: - Scanner (TCP 53010, see HOW-IT-WORKS.md)

final class Scanner {
    private static let port: UInt16 = 53010
    private let lock = NSLock()
    private var stop = false
    func cancel() { lock.lock(); stop = true; lock.unlock() }
    private var stopped: Bool { lock.lock(); defer { lock.unlock() }; return stop }

    /// Scans an A4 color page. Only 300 and 600 dpi: the scanner hangs at 75 dpi and returns garbage at 150.
    func scan(dpi wanted: Int, progress: (String, Double) -> Void) throws -> CGImage {
        let dpi = wanted <= 300 ? 300 : 600
        let width = (Int(Double(dpi) * 8.27) + 31) & ~31, height = (Int(Double(dpi) * 11.69) + 3) & ~3
        let expected = width * height * 3

        progress("Connecting…", 0)
        let socket = try lockScanner(progress)
        // From here on always abort and unlock on failure: the scanner can hang if a client just vanishes.
        var pixels = Data(capacity: expected)
        do {
            try command(socket, "i", Self.settings(dpi, width, height))
            let reply = try socket.read(8, timeout: 30)
            guard reply[0] == 0x73, reply[1] == 0 else { throw PrinterError("The scanner refused the settings (\(reply.hex)).") }
            progress("Scanning…", 0)
            while true {
                let header = try socket.read(8, timeout: 45)
                guard header[0] == 0x64 else {
                    guard header[0] == 0x73, header[1] == 0 else { throw PrinterError("The scan failed (\(header.hex)).") }
                    break
                }
                let size = Int(header.little32(4))
                guard size <= 16 << 20 else { throw PrinterError("Unexpected data from the scanner.") }
                pixels.append(try socket.read(size, timeout: 30))
                progress("Scanning…", min(1, Double(pixels.count) / Double(expected)))
            }
        } catch {
            socket.cancelled = { false }
            try? command(socket, "a")
            unlock(socket)
            throw error
        }
        socket.cancelled = { false }
        unlock(socket)
        guard pixels.count >= expected else { throw PrinterError("The scan was incomplete (\(pixels.count) of \(expected) bytes).") }
        progress("Saving…", 1)
        return try Self.image(pixels, width, height, scanned: dpi, wanted: wanted)
    }

    private func lockScanner(_ progress: (String, Double) -> Void) throws -> Socket {
        var failures = 0
        for _ in 0..<30 {
            if stopped { throw CancellationError() }
            let socket: Socket
            do { socket = try Socket(host: printerHost, port: Self.port) } catch {
                failures += 1  // a sleeping printer can reject the first tries
                if failures == 4 { throw error }
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            try command(socket, "l")
            let reply = try socket.read(8, timeout: 8)
            if reply[0] == 0x73, reply[1] == 0 {
                socket.cancelled = { [unowned self] in self.stopped }
                return socket
            }
            progress("Waiting for the scanner…", 0)  // warming up, or the scan head is returning
            Thread.sleep(forTimeInterval: 1)         // it hangs up after a refusal, so reconnect
        }
        throw PrinterError("The scanner stayed busy. \(powerCycleHint)")
    }

    private func command(_ socket: Socket, _ op: String, _ payload: Data = Data()) throws {
        try socket.send(Data("S\(op)".utf8) + Data([0, 0]) + UInt32(payload.count).littleData + payload)
    }

    private func unlock(_ socket: Socket) {
        guard (try? command(socket, "u")) != nil else { return }
        while let header = try? socket.read(8, timeout: 5), header[0] == 0x64 {  // skip leftover image data
            guard (try? socket.read(Int(header.little32(4)), timeout: 5)) != nil else { return }
        }
    }

    /// 40 little endian words, identical to what Ricoh's driver sends (its timestamp left at zero).
    static func settings(_ dpi: Int, _ width: Int, _ height: Int) -> Data {
        let d = Int32(dpi), w = Int32(width), h = Int32(height)
        let words: [Int32] = [0, 0, 0, 0, 0, 8500, 11690, -127, 127, 1, -127, 127, 1, 0, 7, 5100, -945, 1000, 4, 24,
                              0, 0, d, d, 0, 0, w, h, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0]
        return words.reduce(into: Data()) { $0.append(UInt32(bitPattern: $1).littleData) }
    }

    /// Crops the padding and resizes on the Mac.
    private static func image(_ rgb: Data, _ width: Int, _ height: Int, scanned: Int, wanted: Int) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let plain = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
        let crop = CGRect(x: 0, y: 0, width: Int(Double(scanned) * 8.27), height: Int(Double(scanned) * 11.69))
        guard let source = CGDataProvider(data: rgb as CFData),
              let full = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3,
                                 space: space, bitmapInfo: plain, provider: source, decode: nil, shouldInterpolate: false,
                                 intent: .defaultIntent)?.cropping(to: crop) else { throw PrinterError("Cannot read the scan.") }
        if wanted == scanned { return full }
        let w = full.width * wanted / scanned, h = full.height * wanted / scanned
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw PrinterError("Cannot resize the scan.") }
        context.interpolationQuality = .high
        context.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = context.makeImage() else { throw PrinterError("Cannot resize the scan.") }
        return small
    }
}

/// Writes jpg, png or pdf, chosen by the file extension.
func save(_ image: CGImage, dpi: Int, to url: URL) throws {
    let kind = url.pathExtension.lowercased()
    let data = NSMutableData()
    let type = kind == "png" ? UTType.png : UTType.jpeg
    guard ["jpg", "jpeg", "png", "pdf"].contains(kind) else { throw PrinterError("Use a .jpg, .png or .pdf file name.") }
    guard let target = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw PrinterError("Cannot save the scan.") }
    CGImageDestinationAddImage(target, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi,
                                               kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(target) else { throw PrinterError("Cannot save the scan.") }
    if kind == "pdf" {
        var page = CGRect(x: 0, y: 0, width: Double(image.width) * 72 / Double(dpi), height: Double(image.height) * 72 / Double(dpi))
        guard let source = CGDataProvider(data: data),
              let jpeg = CGImage(jpegDataProviderSource: source, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let context = CGContext(url as CFURL, mediaBox: &page, nil) else { throw PrinterError("Cannot save the PDF.") }
        context.beginPDFPage(nil); context.draw(jpeg, in: page); context.endPDFPage(); context.closePDF()
    } else {
        try (data as Data).write(to: url)
    }
}

// MARK: - Status and toner (SNMP, read only)

struct Status {
    let raw: Data  // 108 bytes
    /// Black toner, percent. Offset and mask come from Ricoh's status monitor and match the real printer.
    var toner: Int { Int(raw[0] & 0x7f) }
    var text: String {
        switch raw[9] {
        case 0x00: return "Ready"
        case 0x01: return "Printing"
        case 0x02: return "Power saver"
        case 0x03: return "Warming up"
        case 0x04: return "Canceling a job"
        case 0x07, 0x60, 0x62, 0x63, 0x64, 0x6a, 0x6b, 0x6c: return "Processing"
        case 0x7f, 0x80, 0xc5: return "Out of toner"
        case 0x81: return "Toner low"
        case 0x82: return "Starting up"
        case 0xbc...0xc0: return "Paper jam"
        case 0xc1: return "Cover is open"
        case 0xc2: return "Out of memory"
        case 0xc3: return "Out of paper"
        case 0xc4: return "Paper problem"
        case 0xca: return "Needs attention"
        case 0xcf: return "Error"
        default: return "Unknown (code \(String(raw[9], radix: 16)))"
        }
    }

    static func read() throws -> Status {
        let port = UInt16(ProcessInfo.processInfo.environment["RICOH_SNMP_PORT"] ?? "") ?? 161
        var last: Error = PrinterError("No status.")
        for attempt in 0..<4 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 1) }  // a sleeping printer can reject the first tries
            do {
                let socket = try Socket(host: printerHost, port: port, udp: true)
                try socket.send(request)
                return try parse(try socket.receive(max: 4096, timeout: 3))
            } catch { last = error }
        }
        throw last
    }

    /// SNMP v1 GET, community "public", 1.3.6.1.4.1.26266.86.10.1.1.1.1.0
    static let request: Data = {
        func tlv(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag, UInt8(body.count)] + body }
        let oid: [UInt8] = [0x2b, 6, 1, 4, 1, 0x81, 0xcd, 0x1a, 0x56, 10, 1, 1, 1, 1, 0]
        let item = tlv(0x30, tlv(0x30, tlv(6, oid) + [5, 0]))
        let pdu = tlv(0xa0, [2, 1, 1, 2, 1, 0, 2, 1, 0] + item)
        return Data(tlv(0x30, [2, 1, 0] + tlv(4, Array("public".utf8)) + pdu))
    }()

    /// The answer holds a device ID string with "STS:" and 144 base64 characters.
    static func parse(_ reply: Data) throws -> Status {
        guard let mark = reply.range(of: Data("STS:".utf8)),
              let raw = Data(base64Encoded: reply[mark.upperBound...].prefix(144)), raw.count == 108 else {
            throw PrinterError("The printer sent no readable status.")
        }
        return Status(raw: raw)
    }
}

// MARK: - Helpers

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
    func little32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(self[startIndex + at + $1]) << (8 * UInt32($1)) } }
}
extension UInt32 {
    var littleData: Data { Data((0..<4).map { UInt8(truncatingIfNeeded: self >> (8 * UInt32($0))) }) }
}
