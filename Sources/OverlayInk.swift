import SwiftUI

// ─────────────────────────────────────────────────────────────────────────
// Nét vẽ của lớp phủ chọn vùng chỉ có TRẮNG hoặc ĐEN, chọn theo đúng dải pixel
// nằm dưới nét: trắng là mặc định, đổi sang đen khi trắng không đạt tương phản
// 3:1 (mức WCAG cho nét đồ hoạ) trên phần lớn nền.
// ─────────────────────────────────────────────────────────────────────────
enum OverlayInk {
    /// `current` = đang vẽ đen: phải dư hẳn mới về trắng, để kéo qua nền lưng
    /// chừng không bị nhấp nháy.
    static func isDark(on backdrop: [SIMD3<Float>], current: Bool = false) -> Bool {
        guard !backdrop.isEmpty else { return current }
        let lum = backdrop.map { 0.2126 * linear($0.x) + 0.7152 * linear($0.y) + 0.0722 * linear($0.z) }.sorted()
        let whiteContrast = 1.05 / (lum[lum.count / 2] + 0.05)
        return whiteContrast < (current ? 3.6 : 3)
    }

    private static func linear(_ v: Float) -> Float {
        v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
    }
}

// ─────────────────────────────────────────────────────────────────────────
// Bản thu nhỏ của ảnh đóng băng (1 ô = 4pt), để hỏi "dưới đường này nền màu gì" mà không phải đọc từng pixel của ảnh gốc.
// ─────────────────────────────────────────────────────────────────────────
struct BackdropSampler: Sendable {
    private static let cell: CGFloat = 4
    private let w: Int, h: Int
    private let pixels: [UInt8]      // RGBA sRGB, hàng 0 = trên cùng

    /// `scale` = pixel ảnh / point màn hình. An toàn khi gọi ngoài main thread.
    init?(_ cg: CGImage, scale: CGFloat) {
        let w = Int(CGFloat(cg.width) / scale / Self.cell), h = Int(CGFloat(cg.height) / scale / Self.cell)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            let full = CGRect(x: 0, y: 0, width: w, height: h)
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: full)
            return true
        }
        guard ok else { return nil }
        self.w = w; self.h = h; pixels = buf
    }

    /// Màu gốc (không phủ tối) sát mép trong của khung. Lùi vào hơn nửa ô để
    /// không lẫn màu bên ngoài.
    func colors(justInside rect: CGRect) -> [SIMD3<Float>] {
        let d = min(Self.cell, min(rect.width, rect.height) / 2)
        let r = rect.insetBy(dx: d, dy: d)
        let tl = r.origin, br = CGPoint(x: r.maxX, y: r.maxY)
        let tr = CGPoint(x: br.x, y: tl.y), bl = CGPoint(x: tl.x, y: br.y)
        return colors(along: [(tl, tr), (bl, br), (tl, bl), (tr, br)], dimmed: false)
    }

    /// Màu nền dọc theo các đoạn thẳng (point, gốc trên-trái), tối đa ~64 điểm
    /// mỗi đoạn; phần nằm ngoài màn hình bị bỏ. `dimmed` = tính cả lớp phủ tối
    /// (mọi thứ ngoài vùng chọn).
    func colors(along lines: [(from: CGPoint, to: CGPoint)], dimmed: Bool) -> [SIMD3<Float>] {
        let dim = (OverlayChrome.dimColor.components ?? [0, 0, 0]).map(Float.init)
        let alpha = dimmed ? Float(OverlayChrome.dimAlpha) : 0
        var out: [SIMD3<Float>] = []
        for (a, b) in lines {
            let length = max(abs(b.x - a.x), abs(b.y - a.y))
            let n = max(1, min(64, Int(length / Self.cell)))
            for i in 0..<n {
                let t = (CGFloat(i) + 0.5) / CGFloat(n)
                let x = Int(((a.x + (b.x - a.x) * t) / Self.cell).rounded(.down))
                let y = Int(((a.y + (b.y - a.y) * t) / Self.cell).rounded(.down))
                guard x >= 0, y >= 0, x < w, y < h else { continue }
                let p = (y * w + x) * 4
                let c = SIMD3(Float(pixels[p]), Float(pixels[p + 1]), Float(pixels[p + 2])) / 255
                out.append(c * (1 - alpha) + SIMD3(dim[0], dim[1], dim[2]) * alpha)
            }
        }
        return out
    }
}
