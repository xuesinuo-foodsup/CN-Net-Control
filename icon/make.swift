// 生成 App 图标：swift icon/make.swift icon/avatar.png 输出.icns
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let src = NSImage(contentsOfFile: args[1]),
      let avatar = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fatalError("用法：make.swift 头像.png 输出.icns") }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ h: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(h >> 16 & 255) / 255, CGFloat(h >> 8 & 255) / 255, CGFloat(h & 255) / 255, a])!
}

/// 在 1024 画布上绘制，再缩放到目标尺寸。小尺寸线条加粗，否则看不清
func draw(_ px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let small = px <= 64
    let body = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(px) / 1024), blur: 24 * CGFloat(px) / 1024, color: rgb(0, 0.35))
    c.addPath(body); c.setFillColor(rgb(0x1E2A78)); c.fillPath(); c.restoreGState()
    c.saveGState(); c.addPath(body); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [rgb(0x3D6BFF), rgb(0x1B1F6B)] as CFArray, locations: [0, 1])!,
                         start: CGPoint(x: 200, y: 924), end: CGPoint(x: 800, y: 100), options: [])
    // 地球
    let o = CGPoint(x: 470, y: 554), r: CGFloat = 262
    func ellipse(_ rx: CGFloat) { c.strokeEllipse(in: CGRect(x: o.x - rx, y: o.y - r, width: rx * 2, height: r * 2)) }
    c.setLineCap(.round)
    c.setStrokeColor(rgb(0xFFFFFF, small ? 0.75 : 0.55)); c.setLineWidth(small ? 30 : 16)
    ellipse(r)
    ellipse(r * 0.45)
    if !small { c.move(to: CGPoint(x: o.x, y: o.y - r)); c.addLine(to: CGPoint(x: o.x, y: o.y + r)); c.strokePath() }
    for dy in small ? [0] : [-r * 0.5, 0, r * 0.5] {
        let w = (r * r - dy * dy).squareRoot()
        c.move(to: CGPoint(x: o.x - w, y: o.y + dy)); c.addLine(to: CGPoint(x: o.x + w, y: o.y + dy)); c.strokePath()
    }
    // 节点与连线
    let p = [CGPoint(x: 262, y: 440), CGPoint(x: 400, y: 716), CGPoint(x: 716, y: 700)]
    c.setStrokeColor(rgb(0x5CF2C4)); c.setLineWidth(small ? 44 : 28); c.setLineJoin(.round)
    c.addLines(between: p); c.strokePath()
    for q in p {
        let d: CGFloat = small ? 60 : 50
        c.setFillColor(rgb(0x5CF2C4)); c.fillEllipse(in: CGRect(x: q.x - d, y: q.y - d, width: d * 2, height: d * 2))
        c.setFillColor(rgb(0xFFFFFF)); c.fillEllipse(in: CGRect(x: q.x - d / 2, y: q.y - d / 2, width: d, height: d))
    }
    // 头像：面积约为图标的 1/5
    let R: CGFloat = 208, a = CGPoint(x: 924 - 14 - 14 - R, y: 100 + 14 + 14 + R)
    c.setFillColor(rgb(0xFFFFFF)); c.fillEllipse(in: CGRect(x: a.x - R - 14, y: a.y - R - 14, width: (R + 14) * 2, height: (R + 14) * 2))
    let box = CGRect(x: a.x - R, y: a.y - R, width: R * 2, height: R * 2)
    c.addEllipse(in: box); c.clip()
    c.setFillColor(rgb(0x94DBFF)); c.fill(box); c.draw(avatar, in: box)
    c.restoreGState()
    return c.makeImage()!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for s in [16, 32, 128, 256, 512] {
    for k in [1, 2] {
        let d = NSBitmapImageRep(cgImage: draw(s * k)).representation(using: .png, properties: [:])!
        try d.write(to: set.appendingPathComponent("icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png"))
    }
}
let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); t.arguments = ["-c", "icns", set.path, "-o", args[2]]
try t.run(); t.waitUntilExit()
guard t.terminationStatus == 0 else { fatalError("iconutil 失败") }
