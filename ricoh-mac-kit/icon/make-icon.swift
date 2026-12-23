// Draws the app icon. Usage: swift icon/make-icon.swift OUT.png   (1024 x 1024)
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, alpha])!
}
func gradient(_ colors: [CGColor]) -> CGGradient { CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)! }

let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)

// Tile with a soft shadow
c.saveGState()
c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0.35))
c.addPath(tile); c.setFillColor(color(0x1B2A6B)); c.fillPath()
c.restoreGState()
c.addPath(tile); c.clip()
c.drawLinearGradient(gradient([color(0x3B6BFF), color(0x2A2F9E), color(0x15123F)]), start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100),
                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// Page with a folded corner
let left: CGFloat = 312, right: CGFloat = 712, bottom: CGFloat = 212, top: CGFloat = 812, fold: CGFloat = 104, beam: CGFloat = 448
let page = CGMutablePath()
page.move(to: CGPoint(x: left, y: bottom + 30))
page.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: right, y: top), radius: 30)
page.addLine(to: CGPoint(x: right - fold, y: top))
page.addLine(to: CGPoint(x: right, y: top - fold))
page.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: left, y: bottom), radius: 30)
page.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: top), radius: 30)
page.closeSubpath()

func lines(_ fill: CGColor) {
    c.setFillColor(fill)
    for (y, width) in [(706, 190), (636, 290), (572, 290), (508, 230), (386, 290), (322, 290), (258, 170)] as [(CGFloat, CGFloat)] {
        c.addPath(CGPath(roundedRect: CGRect(x: left + 55, y: y - 14, width: width, height: 28), cornerWidth: 14, cornerHeight: 14, transform: nil))
    }
    c.fillPath()
}

// Not scanned yet: glass
c.addPath(page); c.setFillColor(color(0xFFFFFF, 0.13)); c.fillPath()
c.addPath(page); c.setStrokeColor(color(0xFFFFFF, 0.38)); c.setLineWidth(5); c.strokePath()
c.saveGState(); c.clip(to: CGRect(x: 0, y: 0, width: 1024, height: beam)); lines(color(0xFFFFFF, 0.28)); c.restoreGState()

// Scanned: solid paper
c.saveGState()
c.clip(to: CGRect(x: 0, y: beam, width: 1024, height: 1024))
c.setShadow(offset: CGSize(width: 0, height: -8), blur: 30, color: color(0, 0.4))
c.addPath(page); c.setFillColor(color(0xFFFFFF)); c.fillPath()
c.setShadow(offset: .zero, blur: 0, color: nil)
lines(color(0x2B3A8C))
c.move(to: CGPoint(x: right - fold, y: top)); c.addLine(to: CGPoint(x: right - fold, y: top - fold)); c.addLine(to: CGPoint(x: right, y: top - fold))
c.closePath(); c.setFillColor(color(0xB9C8F5)); c.fillPath()
c.restoreGState()

// Beam: light falling on the unscanned part, then the bright bar
c.saveGState()
c.addPath(page); c.clip()
c.drawLinearGradient(gradient([color(0x35F2E0, 0.55), color(0x35F2E0, 0)]), start: CGPoint(x: 0, y: beam), end: CGPoint(x: 0, y: beam - 150), options: [])
c.restoreGState()
let bar = CGPath(roundedRect: CGRect(x: 196, y: beam - 15, width: 632, height: 30), cornerWidth: 15, cornerHeight: 15, transform: nil)
for blur in [90, 45] as [CGFloat] {
    c.setShadow(offset: .zero, blur: blur, color: color(0x35F2E0))
    c.addPath(bar); c.setFillColor(color(0x5FFFF0)); c.fillPath()
}
c.setShadow(offset: .zero, blur: 0, color: nil)
c.addPath(CGPath(roundedRect: CGRect(x: 216, y: beam - 5, width: 592, height: 10), cornerWidth: 5, cornerHeight: 5, transform: nil))
c.setFillColor(color(0xFFFFFF)); c.fillPath()

let png = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
