import AppKit

let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size)
image.lockFocus()

let canvas = NSRect(origin: .zero, size: size)
let background = NSBezierPath(roundedRect: canvas.insetBy(dx: 28, dy: 28), xRadius: 220, yRadius: 220)
let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.05, green: 0.12, blue: 0.28, alpha: 1),
    NSColor(calibratedRed: 0.02, green: 0.58, blue: 0.60, alpha: 1)
])!
gradient.draw(in: background, angle: -45)

func drawPill(_ rect: NSRect, text: String, color: NSColor) {
    color.withAlphaComponent(0.92).setFill()
    NSBezierPath(roundedRect: rect, xRadius: 64, yRadius: 64).fill()
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 104, weight: .heavy),
        .foregroundColor: NSColor.white,
        .paragraphStyle: paragraph
    ]
    let textRect = NSRect(x: rect.minX, y: rect.midY - 65, width: rect.width, height: 140)
    text.draw(in: textRect, withAttributes: attrs)
}

drawPill(NSRect(x: 120, y: 390, width: 330, height: 250), text: "GPT", color: .systemBlue)
drawPill(NSRect(x: 574, y: 390, width: 330, height: 250), text: "DS", color: .systemTeal)

let arrow = NSBezierPath()
arrow.lineWidth = 34
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
NSColor.white.withAlphaComponent(0.95).setStroke()
arrow.move(to: NSPoint(x: 405, y: 700))
arrow.line(to: NSPoint(x: 620, y: 700))
arrow.line(to: NSPoint(x: 575, y: 745))
arrow.move(to: NSPoint(x: 620, y: 320))
arrow.line(to: NSPoint(x: 405, y: 320))
arrow.line(to: NSPoint(x: 450, y: 275))
arrow.stroke()

image.unlockFocus()
guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("Unable to create icon")
}
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
try png.write(to: destination)
