// xcrun swift Scripts/Icon.swift /absolute/path/AppIcon.iconset
// Pure vector artwork. No source images, fonts or external tools required.
import AppKit
import CoreGraphics

private enum Art {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func color(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
        let r = CGFloat((hex >> 16) & 255) / 255
        let g = CGFloat((hex >> 8) & 255) / 255
        let b = CGFloat(hex & 255) / 255
        return CGColor(colorSpace: space, components: [r, g, b, alpha])!
    }

    // Continuous corners on the standard 824-point macOS tile.
    static func tile() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 356, y: 100))
        p.addLine(to: CGPoint(x: 668, y: 100))
        p.addCurve(to: CGPoint(x: 874, y: 150), control1: CGPoint(x: 769, y: 100), control2: CGPoint(x: 825, y: 101))
        p.addCurve(to: CGPoint(x: 924, y: 356), control1: CGPoint(x: 923, y: 199), control2: CGPoint(x: 924, y: 255))
        p.addLine(to: CGPoint(x: 924, y: 668))
        p.addCurve(to: CGPoint(x: 874, y: 874), control1: CGPoint(x: 924, y: 769), control2: CGPoint(x: 923, y: 825))
        p.addCurve(to: CGPoint(x: 668, y: 924), control1: CGPoint(x: 825, y: 923), control2: CGPoint(x: 769, y: 924))
        p.addLine(to: CGPoint(x: 356, y: 924))
        p.addCurve(to: CGPoint(x: 150, y: 874), control1: CGPoint(x: 255, y: 924), control2: CGPoint(x: 199, y: 923))
        p.addCurve(to: CGPoint(x: 100, y: 668), control1: CGPoint(x: 101, y: 825), control2: CGPoint(x: 100, y: 769))
        p.addLine(to: CGPoint(x: 100, y: 356))
        p.addCurve(to: CGPoint(x: 150, y: 150), control1: CGPoint(x: 100, y: 255), control2: CGPoint(x: 101, y: 199))
        p.addCurve(to: CGPoint(x: 356, y: 100), control1: CGPoint(x: 199, y: 101), control2: CGPoint(x: 255, y: 100))
        p.closeSubpath()
        return p
    }

    // The inner return curve follows the opposite tip, leaving a strip of navy.
    static func arrow(reversed: Bool, gap: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 240, y: 520))
        p.addLine(to: CGPoint(x: 240, y: 476))
        p.addCurve(to: CGPoint(x: 408, y: 297), control1: CGPoint(x: 240, y: 375), control2: CGPoint(x: 314, y: 297))
        p.addLine(to: CGPoint(x: 538, y: 297))
        p.addQuadCurve(to: CGPoint(x: 556, y: 279), control: CGPoint(x: 556, y: 297))
        p.addLine(to: CGPoint(x: 556, y: 242))
        p.addQuadCurve(to: CGPoint(x: 584, y: 228), control: CGPoint(x: 556, y: 208))
        p.addLine(to: CGPoint(x: 785, y: 378))
        p.addQuadCurve(to: CGPoint(x: 785, y: 422), control: CGPoint(x: 814, y: 400))
        p.addLine(to: CGPoint(x: 584, y: 572))
        p.addQuadCurve(to: CGPoint(x: 556, y: 558), control: CGPoint(x: 556, y: 592))
        p.addLine(to: CGPoint(x: 556, y: 504))
        p.addQuadCurve(to: CGPoint(x: 539, y: 487), control: CGPoint(x: 556, y: 487))
        p.addLine(to: CGPoint(x: 509, y: 487))
        p.addQuadCurve(to: CGPoint(x: 496, y: 474), control: CGPoint(x: 496, y: 487))
        p.addLine(to: CGPoint(x: 496, y: 466))
        p.addCurve(to: CGPoint(x: 415, y: 424), control1: CGPoint(x: 496, y: 416), control2: CGPoint(x: 450, y: 398))
        p.addLine(to: CGPoint(x: 268, y: 534))
        p.addQuadCurve(to: CGPoint(x: 240, y: 520), control: CGPoint(x: 240, y: 554))
        p.closeSubpath()
        var transform = reversed
            ? CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1024 - gap, ty: 1024 + gap)
            : CGAffineTransform(translationX: gap, y: -gap)
        return p.copy(using: &transform)!
    }

    static func canvas(_ pixels: Int) throws -> CGContext {
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw IconError.render }
        context.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
        context.setShouldAntialias(true)
        return context
    }

    static func render(_ pixels: Int) throws -> Data {
        // Supersample the Dock and Finder sizes, and widen the negative space
        // at the smallest scales so the two arrows never fuse into a diamond.
        let n = pixels * (pixels < 128 ? 4 : 2)
        let scale = CGFloat(n) / 1024
        let ctx = try canvas(n)
        ctx.translateBy(x: 0, y: CGFloat(n))
        ctx.scaleBy(x: scale, y: -scale)
        let gap: CGFloat = pixels <= 16 ? 15 : (pixels <= 32 ? 7 : 0)

        func gradient(_ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
            let fill = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
            ctx.drawLinearGradient(fill, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        func glow(_ tint: Int, _ point: CGPoint, _ radius: CGFloat, _ alpha: CGFloat) {
            let colors = [color(tint, alpha: alpha), color(tint, alpha: 0)]
            let fill = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
            ctx.drawRadialGradient(fill, startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
        }
        func shadow(_ path: CGPath, _ distance: CGFloat, _ radius: CGFloat, _ opacity: CGFloat) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -distance * scale), blur: radius * scale,
                          color: color(0x010B1B, alpha: opacity))
            ctx.setFillColor(color(0x07192F))
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()
        }
        func rim(_ path: CGPath, _ width: CGFloat, _ strength: CGFloat) {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setLineWidth(width)
            ctx.setLineJoin(.round)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            gradient([color(0xFFFFFF, alpha: strength), color(0xC4E8FF, alpha: 0.04), color(0x030F28, alpha: 0.20)],
                     CGPoint(x: 512, y: path.boundingBoxOfPath.minY), CGPoint(x: 512, y: path.boundingBoxOfPath.maxY))
            ctx.restoreGState()
        }

        let background = tile()
        shadow(background, 15, 32, 0.27)
        shadow(background, 4, 7, 0.16)
        ctx.saveGState()
        ctx.addPath(background)
        ctx.clip()
        gradient([color(0x193958), color(0x0A213D), color(0x051227)],
                 CGPoint(x: 244, y: 98), CGPoint(x: 734, y: 937))
        glow(0x39DABD, CGPoint(x: 680, y: 264), 413, 0.09)
        glow(0x437FFF, CGPoint(x: 330, y: 757), 449, 0.16)
        rim(background, 10, 0.28)
        let mint = arrow(reversed: false, gap: gap)
        let blue = arrow(reversed: true, gap: gap)
        for path in [mint, blue] { shadow(path, 9, 19, 0.43) }
        for (path, palette) in [(mint, [0xADFFF2, 0x64F7D2, 0x2ADAA6]), (blue, [0xA2EDFF, 0x61C2FF, 0x368AFF])] {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            gradient(palette.map { color($0) },
                     CGPoint(x: 350, y: path.boundingBoxOfPath.minY), CGPoint(x: 681, y: path.boundingBoxOfPath.maxY))
            rim(path, 7, 0.52)
            ctx.restoreGState()
        }
        ctx.restoreGState()
        guard let artwork = ctx.makeImage() else { throw IconError.render }
        let target = try canvas(pixels)
        target.interpolationQuality = .high
        target.draw(artwork, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let image = target.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw IconError.render }
        return png
    }
}

private enum IconError: Error { case render, arguments }

private func generate() throws {
    guard CommandLine.arguments.count == 2, CommandLine.arguments[1].hasPrefix("/") else { throw IconError.arguments }
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    guard folder.pathExtension == "iconset" else { throw IconError.arguments }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var cache = [Int: Data]()
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            if cache[pixels] == nil { cache[pixels] = try autoreleasepool { try Art.render(pixels) } }
            let suffix = scale == 2 ? "@2x" : ""
            let file = folder.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
            guard let data = cache[pixels] else { throw IconError.render }
            try data.write(to: file, options: .atomic)
        }
    }
}

do {
    try generate()
} catch {
    let message = "Не удалось собрать значок ZAB Restore. Укажите абсолютный путь к AppIcon.iconset. " + String(describing: error) + "\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}
