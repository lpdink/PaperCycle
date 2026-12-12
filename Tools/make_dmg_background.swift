import AppKit

// DMG 安装窗口背景 660×420：暗房极光 + 拖拽指引箭头
// 注意：lockFocus 的 CG 上下文为 y-up（原点左下），文案坐标统一经 Y() 换算
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "dmg-bg.png"
let W: CGFloat = 660, H: CGFloat = 420
func Y(_ y: CGFloat) -> CGFloat { H - y }   // 设计坐标（y-down）→ 上下文坐标（y-up）

let image = NSImage(size: NSSize(width: W, height: H))
image.lockFocus()
guard let ctx = NSGraphicsContext.current?.cgContext else { exit(1) }
func nscolor(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
            blue: CGFloat(v & 255) / 255, alpha: a)
}
func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor { nscolor(v, a).cgColor }

// 底
let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [hex(0x0C1428), hex(0x0A0F1E), hex(0x0B1226)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: Y(0)), end: CGPoint(x: 0, y: Y(H)), options: [])
let glow1 = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [hex(0x4D7CFE, 0.20), hex(0x4D7CFE, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow1, startCenter: CGPoint(x: 60, y: Y(0)), startRadius: 0,
                       endCenter: CGPoint(x: 60, y: Y(0)), endRadius: 360, options: [])
let glow2 = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [hex(0x2FE6C8, 0.14), hex(0x2FE6C8, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow2, startCenter: CGPoint(x: 620, y: Y(420)), startRadius: 0,
                       endCenter: CGPoint(x: 620, y: Y(420)), endRadius: 340, options: [])
// 星点
ctx.setFillColor(hex(0xF2F5FA, 0.5))
var seed: UInt64 = 7
func rnd() -> CGFloat {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return CGFloat((seed >> 11) & 0xFFFF) / 65535.0
}
for _ in 0..<26 {
    let x = rnd() * W, y = rnd() * H, r = 0.8 + rnd() * 1.4
    ctx.fillEllipse(in: CGRect(x: x, y: y, width: r, height: r))
}
// 文案（center 为设计坐标 y-down）
func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, center: CGPoint) {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let str = NSAttributedString(string: s, attributes: attrs)
    let sz = str.size()
    str.draw(at: CGPoint(x: center.x - sz.width / 2, y: Y(center.y) - sz.height / 2))
}
text("安装 PaperCycle", 21, .heavy, nscolor(0xF2F5FA), center: CGPoint(x: W / 2, y: 52))
text("把左边的 App 拖进右边的 Applications 文件夹", 12.5, .medium, nscolor(0x8E9AB8), center: CGPoint(x: W / 2, y: 84))
// 拖拽箭头（图标中心设计坐标 y=210）
let arrow = CGMutablePath()
arrow.move(to: CGPoint(x: 252, y: Y(210)))
arrow.addCurve(to: CGPoint(x: 402, y: Y(210)), control1: CGPoint(x: 300, y: Y(196)), control2: CGPoint(x: 354, y: Y(196)))
ctx.addPath(arrow)
ctx.setStrokeColor(hex(0x2FE6C8))
ctx.setLineWidth(5)
ctx.setLineCap(.round)
ctx.setLineDash(phase: 0, lengths: [10, 8])
ctx.strokePath()
ctx.setLineDash(phase: 0, lengths: [])
let head = CGMutablePath()
head.move(to: CGPoint(x: 416, y: Y(210)))
head.addLine(to: CGPoint(x: 394, y: Y(199)))
head.addLine(to: CGPoint(x: 394, y: Y(221)))
head.closeSubpath()
ctx.addPath(head)
ctx.setFillColor(hex(0x2FE6C8))
ctx.fillPath()
// 底部提示
text("首次打开：在 App 上右键 → 打开（未公证应用，仅首次需要）", 11, .regular, nscolor(0x8E9AB8), center: CGPoint(x: W / 2, y: 352))
text("PaperCycle v1.1 · macOS 13+ · 菜单栏常驻，无 Dock 图标", 10.5, .regular, nscolor(0x8E9AB8, 0.7), center: CGPoint(x: W / 2, y: 378))
image.unlockFocus()
guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let data = rep.representation(using: .png, properties: [:]) else { exit(1) }
try! data.write(to: URL(fileURLWithPath: out))
print("dmg background written: \(out)")