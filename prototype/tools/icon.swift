// 앱 그림을 그린다. 화면의 연결 선과 같은 그림이다. 사용법: swift tools/icon.swift <만들 iconset 폴더>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let scale = NSAffineTransform()
    scale.scale(by: CGFloat(pixels) / 1024)
    scale.concat()
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.36, blue: 0.76, alpha: 1), ending: NSColor(srgbRed: 0.16, green: 0.55, blue: 0.95, alpha: 1))!.draw(in: plate, angle: 90)
    NSColor.white.setStroke()
    let lines = NSBezierPath()
    (lines.lineWidth, lines.lineCapStyle, lines.lineJoinStyle) = (38, .round, .round)
    lines.appendRoundedRect(NSRect(x: 220, y: 450, width: 290, height: 200), xRadius: 26, yRadius: 26) // 맥
    lines.move(to: NSPoint(x: 185, y: 375)); lines.line(to: NSPoint(x: 545, y: 375))
    lines.appendRoundedRect(NSRect(x: 660, y: 330, width: 180, height: 360), xRadius: 42, yRadius: 42) // 휴대폰
    lines.move(to: NSPoint(x: 730, y: 395)); lines.line(to: NSPoint(x: 770, y: 395))
    lines.move(to: NSPoint(x: 545, y: 550)); lines.line(to: NSPoint(x: 625, y: 550)) // 잇는 선
    lines.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
