// Renders Tetherfile's icon art from its vector description (the same shapes as Design/icon.svg).
//   swift script/render-icon.swift <out-dir>
// Writes art.png (the ticket, transparent background, for AppIcon.icon) and preview.png (on the mint tile).
import AppKit
import CoreGraphics

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let mint = CGColor(srgbRed: 0.369, green: 0.839, blue: 0.659, alpha: 1)     // #5ED6A8
let paper = CGColor(srgbRed: 1.0, green: 0.973, blue: 0.925, alpha: 1)     // #FFF8EC
let charcoal = CGColor(srgbRed: 0.137, green: 0.153, blue: 0.176, alpha: 1) // #23272D
let deepMint = CGColor(srgbRed: 0.090, green: 0.522, blue: 0.392, alpha: 1) // #178564

func draw(_ ctx: CGContext, size: CGFloat, tile: Bool) {
    let s = size / 1024
    ctx.scaleBy(x: s, y: s)
    // Flip so y runs down like the SVG.
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)
    if tile {
        let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil))
        ctx.setFillColor(mint)
        ctx.fillPath()
    }
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 512)
    ctx.rotate(by: -8 * .pi / 180)
    ctx.translateBy(x: -512, y: -512)

    // Ticket with two notches at the perforation.
    let body = CGRect(x: 172, y: 330, width: 680, height: 364)
    let perfX: CGFloat = 632
    let cut = CGMutablePath()
    cut.addRect(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    cut.addEllipse(in: CGRect(x: perfX - 34, y: body.minY - 34, width: 68, height: 68))
    cut.addEllipse(in: CGRect(x: perfX - 34, y: body.maxY - 34, width: 68, height: 68))
    ctx.saveGState()
    ctx.addPath(cut)
    ctx.clip(using: .evenOdd)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 42, cornerHeight: 42, transform: nil))
    ctx.setFillColor(paper)
    ctx.fillPath()
    ctx.restoreGState()

    // Perforation.
    ctx.setStrokeColor(deepMint)
    ctx.setLineWidth(10)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: [1, 26])
    ctx.move(to: CGPoint(x: perfX, y: body.minY + 58))
    ctx.addLine(to: CGPoint(x: perfX, y: body.maxY - 58))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])

    // Two arrows: to the phone, and back.
    ctx.setStrokeColor(charcoal)
    ctx.setLineWidth(42)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let top: CGFloat = 456, bottom: CGFloat = 568, left: CGFloat = 262, right: CGFloat = 532, head: CGFloat = 58
    ctx.move(to: CGPoint(x: left, y: top)); ctx.addLine(to: CGPoint(x: right, y: top))
    ctx.move(to: CGPoint(x: right - head, y: top - head)); ctx.addLine(to: CGPoint(x: right, y: top)); ctx.addLine(to: CGPoint(x: right - head, y: top + head))
    ctx.move(to: CGPoint(x: right, y: bottom)); ctx.addLine(to: CGPoint(x: left, y: bottom))
    ctx.move(to: CGPoint(x: left + head, y: bottom - head)); ctx.addLine(to: CGPoint(x: left, y: bottom)); ctx.addLine(to: CGPoint(x: left + head, y: bottom + head))
    ctx.strokePath()

    // The stub: storage as a punched strip, three used and one free.
    let holeX: CGFloat = 742
    for (index, y) in [420.0, 482.0, 544.0, 606.0].enumerated() {
        let rect = CGRect(x: holeX - 21, y: y - 21, width: 42, height: 42)
        if index < 3 {
            ctx.setFillColor(charcoal)
            ctx.fillEllipse(in: rect)
        } else {
            ctx.setStrokeColor(charcoal)
            ctx.setLineWidth(9)
            ctx.strokeEllipse(in: rect.insetBy(dx: 4.5, dy: 4.5))
        }
    }
    ctx.restoreGState()
}

func render(_ name: String, size: Int, tile: Bool) throws {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx, size: CGFloat(size), tile: tile)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try render("art.png", size: 1024, tile: false)
try render("preview.png", size: 1024, tile: true)
try render("preview-64.png", size: 64, tile: true)
try render("preview-16.png", size: 16, tile: true)
print("Rendered icon art to \(out.path)")
