// Draws the Dualis app icon and writes a 1024 px PNG. Usage: swift scripts/make-icon.swift <out.png>
import AppKit

let side = 1024
let space = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Top-left origin, like the sketch the numbers come from.
ctx.translateBy(x: 0, y: CGFloat(side))
ctx.scaleBy(x: 1, y: -1)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }
func fill(_ r: CGRect, _ radius: CGFloat, _ color: CGColor) { ctx.addPath(rounded(r, radius)); ctx.setFillColor(color); ctx.fillPath() }
func gradient(_ colors: [CGColor]) -> CGGradient { CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)! }

let amber: UInt32 = 0xF5B83D, blue: UInt32 = 0x2F7BF6

// Plate: the macOS icon shape (824 px on a 1024 px canvas) with a soft shadow.
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: rgb(0x000000, 0.45))
fill(plate, 186, rgb(0x10151C))
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(rounded(plate, 186)); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0x243244), rgb(0x0B0F15)]), start: CGPoint(x: 0, y: plate.minY), end: CGPoint(x: 0, y: plate.maxY), options: [])
ctx.drawRadialGradient(gradient([rgb(blue, 0.28), rgb(blue, 0)]), startCenter: CGPoint(x: 300, y: 180), startRadius: 0,
                       endCenter: CGPoint(x: 300, y: 180), endRadius: 560, options: [])
ctx.restoreGState()
ctx.addPath(rounded(plate.insetBy(dx: 2, dy: 2), 184)); ctx.setStrokeColor(rgb(0xFFFFFF, 0.10)); ctx.setLineWidth(4); ctx.strokePath()

// Two panes. The left one is the active pane: accent frame and a selected row.
func pane(_ r: CGRect, active: Bool, rows: [(folder: Bool, width: CGFloat)], selected: Int?) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: rgb(0x000000, 0.5))
    fill(r, 40, rgb(0x141A22))
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(rounded(r, 40)); ctx.clip()
    ctx.setFillColor(rgb(active ? 0x1E3558 : 0x202936)); ctx.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: 76))
    fill(CGRect(x: r.minX + 30, y: r.minY + 28, width: r.width * 0.46, height: 20), 10, rgb(0xFFFFFF, active ? 0.85 : 0.35))
    var y = r.minY + 108
    for (i, row) in rows.enumerated() {
        let isSelected = i == selected
        if isSelected { fill(CGRect(x: r.minX + 14, y: y - 15, width: r.width - 28, height: 62), 16, rgb(blue)) }
        fill(CGRect(x: r.minX + 32, y: y, width: 34, height: 32), 9, isSelected ? rgb(0xFFFFFF) : rgb(row.folder ? amber : 0x5F7187))
        fill(CGRect(x: r.minX + 84, y: y + 5, width: (r.width - 118) * row.width, height: 22), 11, rgb(0xFFFFFF, isSelected ? 0.95 : row.folder ? 0.62 : 0.34))
        y += 72
    }
    ctx.restoreGState()
    ctx.addPath(rounded(r.insetBy(dx: 3, dy: 3), 37)); ctx.setStrokeColor(active ? rgb(blue) : rgb(0xFFFFFF, 0.12)); ctx.setLineWidth(6); ctx.strokePath()
}
pane(CGRect(x: 168, y: 232, width: 326, height: 560), active: true,
     rows: [(true, 0.62), (true, 0.86), (false, 0.74), (false, 0.52), (false, 0.90), (false, 0.66)], selected: 2)
pane(CGRect(x: 530, y: 232, width: 326, height: 560), active: false,
     rows: [(true, 0.78), (true, 0.50), (false, 0.84), (false, 0.60), (false, 0.72), (false, 0.44)], selected: nil)

// The copy arrow bridging the panes at the selected row: what a commander is for.
let hub = CGPoint(x: 512, y: 500)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: rgb(0x000000, 0.55))
ctx.setFillColor(rgb(amber)); ctx.fillEllipse(in: CGRect(x: hub.x - 78, y: hub.y - 78, width: 156, height: 156))
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: hub.x - 78, y: hub.y - 78, width: 156, height: 156)); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0xFFD46A), rgb(0xE99A1C)]), start: CGPoint(x: 0, y: hub.y - 78), end: CGPoint(x: 0, y: hub.y + 78), options: [])
ctx.restoreGState()
ctx.setStrokeColor(rgb(0x1A1206)); ctx.setLineWidth(22); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: hub.x - 40, y: hub.y)); ctx.addLine(to: CGPoint(x: hub.x + 38, y: hub.y))
ctx.move(to: CGPoint(x: hub.x + 8, y: hub.y - 32)); ctx.addLine(to: CGPoint(x: hub.x + 40, y: hub.y)); ctx.addLine(to: CGPoint(x: hub.x + 8, y: hub.y + 32))
ctx.strokePath()

let image = ctx.makeImage()!
let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"))
