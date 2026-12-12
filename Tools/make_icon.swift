import AppKit

// 生成 1024×1024 应用图标：暗房极光底 + 照片卡片 + 轮换箭头徽章
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let S: CGFloat = 1024
let image = NSImage(size: NSSize(width: S, height: S))
image.lockFocus()
guard let ctx = NSGraphicsContext.current?.cgContext else { exit(1) }

func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
            blue: CGFloat(v & 255) / 255, alpha: a).cgColor
}

// 圆角矩形底（macOS 图标留白）
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let bg = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.addPath(bg)
ctx.clip()
let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                     colors: [hex(0x2743C9), hex(0x0A0F1E)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sky, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// 极光辉光
let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                      colors: [hex(0x2FE6C8, 0.5), hex(0x2FE6C8, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 760, y: 780), startRadius: 0,
                       endCenter: CGPoint(x: 760, y: 780), endRadius: 520, options: [])
let glow2 = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [hex(0xFF4D8D, 0.35), hex(0xFF4D8D, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow2, startCenter: CGPoint(x: 260, y: 260), startRadius: 0,
                       endCenter: CGPoint(x: 260, y: 260), endRadius: 460, options: [])
// 星点
ctx.setFillColor(hex(0xF2F5FA, 0.8))
var seed: UInt64 = 42
func rnd() -> CGFloat {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return CGFloat((seed >> 11) & 0xFFFF) / 65535.0
}
for _ in 0..<40 {
    let x = 140 + rnd() * 744, y = 500 + rnd() * 380, r = 2 + rnd() * 4
    ctx.fillEllipse(in: CGRect(x: x, y: y, width: r, height: r))
}

// 后层照片卡（微旋转）
func card(center: CGPoint, size: CGSize, angle: CGFloat, fill: CGColor, stroke: CGColor, draw: ((CGRect) -> Void)? = nil) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle)
    let r = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    let p = CGPath(roundedRect: r, cornerWidth: 36, cornerHeight: 36, transform: nil)
    ctx.addPath(p); ctx.setFillColor(fill); ctx.fillPath()
    ctx.addPath(p); ctx.setStrokeColor(stroke); ctx.setLineWidth(6); ctx.strokePath()
    draw?(r)
    ctx.restoreGState()
}
card(center: CGPoint(x: 430, y: 560), size: CGSize(width: 420, height: 300), angle: 0.14,
     fill: hex(0xF2F5FA, 0.14), stroke: hex(0xF2F5FA, 0.3))
// 前层照片卡：天空 + 太阳 + 山
card(center: CGPoint(x: 540, y: 520), size: CGSize(width: 460, height: 330), angle: -0.06,
     fill: hex(0xF4F7FF), stroke: hex(0xFFFFFF, 0.9)) { r in
    ctx.saveGState()
    let clip = CGPath(roundedRect: r.insetBy(dx: 16, dy: 16), cornerWidth: 24, cornerHeight: 24, transform: nil)
    ctx.addPath(clip); ctx.clip()
    let inner = r.insetBy(dx: 16, dy: 16)
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [hex(0x4D7CFE), hex(0x2FE6C8)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: inner.midX, y: inner.maxY), end: CGPoint(x: inner.midX, y: inner.minY), options: [])
    ctx.setFillColor(hex(0xFFB347))
    ctx.fillEllipse(in: CGRect(x: inner.minX + 70, y: inner.maxY - 120, width: 74, height: 74))
    let m1 = CGMutablePath()
    m1.move(to: CGPoint(x: inner.minX, y: inner.minY))
    m1.addLine(to: CGPoint(x: inner.minX + 130, y: inner.minY + 150))
    m1.addLine(to: CGPoint(x: inner.minX + 250, y: inner.minY))
    m1.closeSubpath()
    ctx.addPath(m1); ctx.setFillColor(hex(0x1B2542)); ctx.fillPath()
    let m2 = CGMutablePath()
    m2.move(to: CGPoint(x: inner.minX + 160, y: inner.minY))
    m2.addLine(to: CGPoint(x: inner.minX + 320, y: inner.minY + 190))
    m2.addLine(to: CGPoint(x: inner.maxX, y: inner.minY))
    m2.closeSubpath()
    ctx.addPath(m2); ctx.setFillColor(hex(0x0A0F1E)); ctx.fillPath()
    ctx.restoreGState()
}

// 轮换徽章：渐变圆 + 白色循环箭头
let badgeC = CGPoint(x: 750, y: 280)
let badgeR: CGFloat = 132
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: badgeC.x - badgeR, y: badgeC.y - badgeR, width: badgeR * 2, height: badgeR * 2))
ctx.clip()
let bgGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: [hex(0xFF4D8D), hex(0xFF7A59)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bgGrad, start: CGPoint(x: badgeC.x - badgeR, y: badgeC.y + badgeR),
                       end: CGPoint(x: badgeC.x + badgeR, y: badgeC.y - badgeR), options: [])
ctx.restoreGState()
ctx.setStrokeColor(hex(0xFFFFFF))
ctx.setLineWidth(22)
ctx.setLineCap(.round)
ctx.addArc(center: badgeC, radius: 66, startAngle: .pi * 0.15, endAngle: .pi * 1.55, clockwise: false)
ctx.strokePath()
// 箭头头部
let tipAngle = CGFloat.pi * 1.55
let tip = CGPoint(x: badgeC.x + cos(tipAngle) * 66, y: badgeC.y + sin(tipAngle) * 66)
let head = CGMutablePath()
head.move(to: CGPoint(x: tip.x - 34, y: tip.y + 6))
head.addLine(to: CGPoint(x: tip.x + 30, y: tip.y + 10))
head.addLine(to: CGPoint(x: tip.x - 6, y: tip.y - 44))
head.closeSubpath()
ctx.addPath(head); ctx.setFillColor(hex(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()

image.unlockFocus()
guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let data = rep.representation(using: .png, properties: [:]) else { exit(1) }
try! data.write(to: URL(fileURLWithPath: out))
print("icon written: \(out)")