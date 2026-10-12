// Generates the HiraMenuBar / HiraMenuBarAttention template assets natively at 1x/2x/3x.
// Usage: swift Scripts/assets/generate-menubar-icon.swift <output-dir>
import AppKit
import CoreGraphics

// All geometry in points on an 18 pt canvas; rendered natively per scale (no downscaling).
func render(variant: String, scale: CGFloat, attention: Bool) -> CGImage {
    let size = Int(18 * scale)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)
    let black = CGColor(gray: 0, alpha: 1)
    let center = CGPoint(x: 9, y: 9)
    let radius: CGFloat = 7.9
    ctx.setFillColor(black)
    ctx.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    ctx.fillPath()
    ctx.setBlendMode(.clear)
    switch variant {
    case "orb":
        // Glass-orb highlight: a crescent inside the upper-left rim (inset disc minus an offset disc),
        // cleared in one clipped fill so there is no seam.
        ctx.saveGState()
        let inset = CGRect(x: center.x - 6.0, y: center.y - 6.0, width: 12.0, height: 12.0)
        ctx.addEllipse(in: inset)
        ctx.clip()
        let outside = CGMutablePath()
        outside.addRect(CGRect(x: 0, y: 0, width: 18, height: 18))
        outside.addEllipse(in: inset.offsetBy(dx: 2.1, dy: -2.1))
        ctx.addPath(outside)
        ctx.clip(using: .evenOdd)
        ctx.fill(CGRect(x: 0, y: 0, width: 18, height: 18))
        ctx.restoreGState()
    default: break
    }
    if attention {
        // Needs-attention: a small notch cut at the top right holding a dot.
        ctx.addEllipse(in: CGRect(x: 11.6, y: 11.6, width: 7.0, height: 7.0))
        ctx.fillPath()
        ctx.setBlendMode(.normal)
        ctx.setFillColor(black)
        ctx.addEllipse(in: CGRect(x: 13.1, y: 13.1, width: 4.0, height: 4.0))
        ctx.fillPath()
    }
    return ctx.makeImage()!
}

func write(_ image: CGImage, _ path: String) {
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/menubar"
let variants = CommandLine.arguments.count > 2 ? [CommandLine.arguments[2]] : ["orb"]
for variant in variants {
    for (scale, suffix) in [(1.0, ""), (2.0, "@2x"), (3.0, "@3x")] {
        write(render(variant: variant, scale: scale, attention: false), "\(outDir)/\(variant)\(suffix).png")
        write(render(variant: variant, scale: scale, attention: true), "\(outDir)/\(variant)-attention\(suffix).png")
    }
}
// Preview sheet: each variant at 2x on a light and a dark bar, enlarged 4x (nearest neighbour).
let sheetW = 3 * 2 * 60 + 40, sheetH = 2 * 60 + 20
let sheet = CGContext(data: nil, width: sheetW * 4, height: sheetH * 4, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.interpolationQuality = .none
for (row, bar) in [(0, CGColor(gray: 0.93, alpha: 1)), (1, CGColor(gray: 0.12, alpha: 1))] {
    sheet.setFillColor(bar)
    sheet.fill(CGRect(x: 0, y: row * 60 * 4, width: sheetW * 4, height: 60 * 4))
    let fg = row == 0 ? CGColor(gray: 0, alpha: 0.85) : CGColor(gray: 1, alpha: 0.9)
    for (index, variant) in variants.enumerated() {
        for (sub, attention) in [false, true].enumerated() {
            let img = render(variant: variant, scale: 2, attention: attention)
            let x = (index * 120 + sub * 60 + 12) * 4, y = (row * 60 + 12) * 4
            let rect = CGRect(x: x, y: y, width: 36 * 4, height: 36 * 4)
            sheet.saveGState()
            sheet.clip(to: rect, mask: img)
            sheet.setFillColor(fg)
            sheet.fill(rect)
            sheet.restoreGState()
        }
    }
}
write(sheet.makeImage()!, "\(outDir)/sheet.png")
