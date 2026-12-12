import AppKit

/// 生成演示壁纸（离屏预览渲染与自测共用）：极光山景系列
enum DemoArt {
    struct Palette {
        let skyTop: NSColor, skyBottom: NSColor, sun: NSColor, far: NSColor, near: NSColor
    }

    static let palettes: [Palette] = [
        Palette(skyTop: NSColor(hex: 0x1B2A6B), skyBottom: NSColor(hex: 0x4D7CFE), sun: NSColor(hex: 0xFFB347), far: NSColor(hex: 0x2FE6C8), near: NSColor(hex: 0x0A0F1E)),
        Palette(skyTop: NSColor(hex: 0x2A1E3F), skyBottom: NSColor(hex: 0xFF4D8D), sun: NSColor(hex: 0xFFD9A0), far: NSColor(hex: 0x7A3B8F), near: NSColor(hex: 0x14091F)),
        Palette(skyTop: NSColor(hex: 0x03202F), skyBottom: NSColor(hex: 0x2FE6C8), sun: NSColor(hex: 0xF2F5FA), far: NSColor(hex: 0x0E6E63), near: NSColor(hex: 0x04121C)),
        Palette(skyTop: NSColor(hex: 0x3A1D0E), skyBottom: NSColor(hex: 0xFF7A59), sun: NSColor(hex: 0xFFE9C2), far: NSColor(hex: 0x8F4A2B), near: NSColor(hex: 0x1C0D06)),
        Palette(skyTop: NSColor(hex: 0x0B1226), skyBottom: NSColor(hex: 0x3DDC97), sun: NSColor(hex: 0xB8FFE9), far: NSColor(hex: 0x155E46), near: NSColor(hex: 0x06110C)),
        Palette(skyTop: NSColor(hex: 0x101C44), skyBottom: NSColor(hex: 0x8E9AB8), sun: NSColor(hex: 0xF2F5FA), far: NSColor(hex: 0x33406B), near: NSColor(hex: 0x0A0F1E)),
        Palette(skyTop: NSColor(hex: 0x40123A), skyBottom: NSColor(hex: 0x4D7CFE), sun: NSColor(hex: 0xFF4D8D), far: NSColor(hex: 0x2A2A72), near: NSColor(hex: 0x0D0620)),
        Palette(skyTop: NSColor(hex: 0x0E3A34), skyBottom: NSColor(hex: 0xFFB347), sun: NSColor(hex: 0xFFF4D6), far: NSColor(hex: 0x1F6E5C), near: NSColor(hex: 0x071E1A)),
    ]

    /// 画一张 w×h 的演示壁纸并写入磁盘；ext 决定 png/jpg
    @discardableResult
    static func writeImage(to url: URL, width: Int, height: Int, seed: Int) -> Bool {
        let p = palettes[abs(seed) % palettes.count]
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        guard let ctx = NSGraphicsContext.current?.cgContext else { image.unlockFocus(); return false }
        let W = CGFloat(width), H = CGFloat(height)

        // 天空
        let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                             colors: [p.skyTop.cgColor, p.skyBottom.cgColor] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: H), options: [])

        // 星点
        var rng = SplitMix64(seed: UInt64(bitPattern: Int64(seed)) &* 6364136223846793005 &+ 1442695040888963407)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.7).cgColor)
        for _ in 0..<60 {
            let x = CGFloat(rng.nextUnit()) * W
            let y = H * 0.45 + CGFloat(rng.nextUnit()) * H * 0.55
            let r = 0.6 + CGFloat(rng.nextUnit()) * 1.6
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: r, height: r))
        }

        // 太阳/月亮 + 光晕
        let sunX = W * (0.25 + 0.5 * CGFloat(rng.nextUnit()))
        let sunY = H * 0.62
        let sunR = min(W, H) * 0.09
        let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [p.sun.withAlphaComponent(0.55).cgColor, p.sun.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: sunX, y: sunY), startRadius: 0,
                               endCenter: CGPoint(x: sunX, y: sunY), endRadius: sunR * 3.2, options: [])
        ctx.setFillColor(p.sun.cgColor)
        ctx.fillEllipse(in: CGRect(x: sunX - sunR, y: sunY - sunR, width: sunR * 2, height: sunR * 2))

        // 远山 / 近山
        drawRange(ctx, W: W, H: H, base: H * 0.34, amp: H * 0.22, color: p.far, rng: &rng, peaks: 5)
        drawRange(ctx, W: W, H: H, base: H * 0.16, amp: H * 0.18, color: p.near, rng: &rng, peaks: 4)

        // 水面反光
        ctx.setFillColor(p.skyBottom.withAlphaComponent(0.25).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H * 0.1))

        image.unlockFocus()

        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return false }
        let ext = url.pathExtension.lowercased()
        let data: Data?
        if ext == "jpg" || ext == "jpeg" {
            data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        } else {
            data = rep.representation(using: .png, properties: [:])
        }
        guard let data else { return false }
        do { try data.write(to: url); return true } catch { return false }
    }

    private static func drawRange(_ ctx: CGContext, W: CGFloat, H: CGFloat, base: CGFloat, amp: CGFloat,
                                  color: NSColor, rng: inout SplitMix64, peaks: Int) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: base))
        let step = W / CGFloat(peaks)
        for i in 0..<peaks {
            let peakX = step * (CGFloat(i) + 0.5)
            let peakY = base + amp * (0.5 + 0.5 * CGFloat(rng.nextUnit()))
            path.addLine(to: CGPoint(x: peakX, y: peakY))
            path.addLine(to: CGPoint(x: step * CGFloat(i + 1), y: base + amp * 0.15 * CGFloat(rng.nextUnit())))
        }
        path.addLine(to: CGPoint(x: W, y: 0))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
    }

    /// 建一个演示图库目录：8 张不同尺寸/格式 + 干扰文件
    static func makeLibrary(in dir: URL) -> [URL] {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let sub = dir.appendingPathComponent("子目录")
        try? fm.createDirectory(at: sub, withIntermediateDirectories: true)
        var urls: [URL] = []
        let specs: [(String, Int, Int, String)] = [
            ("aurora-01", 1920, 1080, "png"), ("aurora-02", 2560, 1440, "jpg"),
            ("aurora-03", 1600, 900, "png"), ("aurora-04", 3840, 2160, "jpg"),
            ("aurora-05", 1280, 800, "png"), ("aurora-06", 2048, 1152, "jpg"),
        ]
        for (i, s) in specs.enumerated() {
            let u = dir.appendingPathComponent("\(s.0).\(s.3)")
            if writeImage(to: u, width: s.1, height: s.2, seed: i) { urls.append(u) }
        }
        for (i, name) in ["nested-07", "nested-08"].enumerated() {
            let u = sub.appendingPathComponent("\(name).png")
            if writeImage(to: u, width: 1920, height: 1080, seed: i + 6) { urls.append(u) }
        }
        // 干扰项：文本文件、隐藏图、低分辨率图
        try? "not an image".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        _ = writeImage(to: dir.appendingPathComponent(".hidden.png"), width: 64, height: 64, seed: 3)
        _ = writeImage(to: dir.appendingPathComponent("tiny.png"), width: 320, height: 180, seed: 4)
        return urls
    }
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}