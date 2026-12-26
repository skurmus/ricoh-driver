// CUPS filter for the driverless queue. The printer silently drops PDFs that contain JPEG 2000 images,
// so pages with such images are sent as plain 600 dpi gray images. Every other PDF passes through unchanged.
// Arguments: job user title copies options [file]. Reads the file or stdin, writes the PDF to stdout.
import CoreGraphics
import Foundation
import ImageIO

let troublesome: Set<String> = ["JPXDecode", "JBIG2Decode"]

/// Looks through a resource dictionary, including forms, patterns and masks, for a troublesome image.
final class Finder {
    var found = false
    private var seen = Set<CGPDFDictionaryRef>()

    func resources(_ dictionary: CGPDFDictionaryRef) {
        for key in ["XObject", "Pattern"] {
            var group: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dictionary, key, &group), let group else { continue }
            CGPDFDictionaryApplyBlock(group, { _, object, _ in
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream { self.stream(stream) }
                return !self.found
            }, nil)
        }
    }

    private func stream(_ stream: CGPDFStreamRef) {
        guard let dictionary = CGPDFStreamGetDictionary(stream), seen.insert(dictionary).inserted else { return }
        var name: UnsafePointer<CChar>?, list: CGPDFArrayRef?, inner: CGPDFDictionaryRef?, mask: CGPDFStreamRef?
        if CGPDFDictionaryGetName(dictionary, "Filter", &name), let name { check(name) }
        if CGPDFDictionaryGetArray(dictionary, "Filter", &list), let list {
            for i in 0..<CGPDFArrayGetCount(list) where CGPDFArrayGetName(list, i, &name) { check(name!) }
        }
        for key in ["SMask", "Mask"] where CGPDFDictionaryGetStream(dictionary, key, &mask) { self.stream(mask!) }
        if CGPDFDictionaryGetDictionary(dictionary, "Resources", &inner), let inner { resources(inner) }
    }

    private func check(_ name: UnsafePointer<CChar>) { if troublesome.contains(String(cString: name)) { found = true } }
}

func needsFlattening(_ page: CGPDFPage) -> Bool {
    var node = page.dictionary
    while let dictionary = node {  // resources can be inherited from a parent
        var resources: CGPDFDictionaryRef?, parent: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
            let finder = Finder()
            finder.resources(resources)
            return finder.found
        }
        node = CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent) ? parent : nil
    }
    return false
}

func render(_ page: CGPDFPage, _ box: CGRect, jpeg: Bool) -> CGImage? {
    let scale = 600.0 / 72
    let width = Int((box.width * scale).rounded()), height = Int((box.height * scale).rounded())
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.interpolationQuality = .high
    context.scaleBy(x: Double(width) / box.width, y: Double(height) / box.height)
    context.translateBy(x: -box.minX, y: -box.minY)
    context.drawPDFPage(page)
    guard let image = context.makeImage(), jpeg else { return context.makeImage() }
    let data = NSMutableData()
    guard let target = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(target), let source = CGDataProvider(data: data) else { return nil }
    return CGImage(jpegDataProviderSource: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

func convert(_ document: CGPDFDocument, _ flagged: Set<Int>, jpeg: Bool) -> Data? {
    let output = NSMutableData()
    guard let consumer = CGDataConsumer(data: output), var first = document.page(at: 1)?.getBoxRect(.mediaBox),
          let context = CGContext(consumer: consumer, mediaBox: &first, nil) else { return nil }
    for number in 1...document.numberOfPages {
        guard let page = document.page(at: number) else { return nil }
        var box = page.getBoxRect(.mediaBox)
        let info = [kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)]
        context.beginPDFPage(info as CFDictionary)
        if flagged.contains(number) {
            guard let image = render(page, box, jpeg: jpeg) else { return nil }
            context.draw(image, in: box)
        } else {
            context.drawPDFPage(page)
        }
        context.endPDFPage()
    }
    context.closePDF()
    return output as Data
}

func note(_ text: String) { FileHandle.standardError.write(Data("INFO: \(text)\n".utf8)) }

let arguments = CommandLine.arguments
let input = arguments.count > 6 ? FileManager.default.contents(atPath: arguments[6]) : FileHandle.standardInput.readDataToEndOfFile()
guard let input, !input.isEmpty else {
    FileHandle.standardError.write(Data("ERROR: No print data.\n".utf8))
    exit(1)
}
var output = input
if let source = CGDataProvider(data: input as CFData), let document = CGPDFDocument(source), document.numberOfPages > 0 {
    let flagged = Set((1...document.numberOfPages).filter { document.page(at: $0).map(needsFlattening) ?? false })
    if !flagged.isEmpty {
        note("Converting \(flagged.count) page(s) with images this printer cannot read.")
        var converted = convert(document, flagged, jpeg: false)
        if let size = converted?.count, size > 30_000_000 { converted = convert(document, flagged, jpeg: true) }  // the printer takes 32 MB
        if let converted { output = converted } else { note("Conversion failed, sending the original.") }
    }
}
FileHandle.standardOutput.write(output)
