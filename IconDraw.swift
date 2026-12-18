import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/fanmini-icon-1024.png"
let size = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()

let bounds = NSRect(x: 0, y: 0, width: size, height: size)
NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.13, alpha: 1).setFill()
bounds.fill()

let center = NSPoint(x: 512, y: 500)
let blade = NSColor(calibratedRed: 0.98, green: 0.55, blue: 0.20, alpha: 1)
let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 250, y: center.y - 250, width: 500, height: 500))
ring.lineWidth = 28
NSColor.white.withAlphaComponent(0.9).setStroke()
ring.stroke()

for index in 0..<3 {
    let angle = CGFloat(index) * (.pi * 2 / 3) - .pi / 2
    let path = NSBezierPath()
    path.move(to: center)
    let tip = NSPoint(x: center.x + cos(angle) * 210, y: center.y + sin(angle) * 210)
    let left = angle + 0.55
    let right = angle - 0.55
    path.curve(
        to: tip,
        controlPoint1: NSPoint(x: center.x + cos(left) * 90, y: center.y + sin(left) * 90),
        controlPoint2: NSPoint(x: center.x + cos(angle + 0.35) * 190, y: center.y + sin(angle + 0.35) * 190)
    )
    path.curve(
        to: center,
        controlPoint1: NSPoint(x: center.x + cos(angle - 0.35) * 190, y: center.y + sin(angle - 0.35) * 190),
        controlPoint2: NSPoint(x: center.x + cos(right) * 90, y: center.y + sin(right) * 90)
    )
    path.close()
    blade.setFill()
    path.fill()
}

NSColor.white.setFill()
NSBezierPath(ovalIn: NSRect(x: center.x - 42, y: center.y - 42, width: 84, height: 84)).fill()
blade.setFill()
NSBezierPath(ovalIn: NSRect(x: center.x - 22, y: center.y - 22, width: 44, height: 44)).fill()

image.unlockFocus()
guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fputs("icon encode failed\n", stderr)
    exit(1)
}
do {
    try png.write(to: URL(fileURLWithPath: out))
} catch {
    fputs("icon write failed\n", stderr)
    exit(1)
}
