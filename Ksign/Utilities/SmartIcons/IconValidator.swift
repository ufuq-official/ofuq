import Foundation
#if canImport(ImageIO)
import ImageIO
import CoreGraphics
#endif

enum IconQuality: Int, Comparable {
    case poor, acceptable, good, high, excellent
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct IconBitmap: @unchecked Sendable {
    #if canImport(ImageIO)
    let image: CGImage
    #endif
    let width, height: Int
    let quality: IconQuality
    let fingerprint: UInt64
    var cost: Int {
        #if canImport(ImageIO)
        image.bytesPerRow * image.height
        #else
        width * height * 4
        #endif
    }
}

enum IconValidator {
    static func safe(_ w: Int, _ h: Int) -> Bool {
        (1...8192).contains(w) && (1...8192).contains(h) && w * h <= 20_000_000
    }

    /// RGBA 32x32, premultiplied. Edge strength is a weak signal only. Preserve low
    /// detail, legitimate designs as last choices instead of calling them corrupt.
    static func inspect(_ rgba: [UInt8], width: Int, height: Int) -> (IconQuality, UInt64)? {
        guard safe(width, height), rgba.count == 4096 else { return nil }
        var visible = 0, contrast = 0, edges = 0
        var hash: UInt64 = 14695981039346656037
        for offset in stride(from: 0, to: rgba.count, by: 4) {
            if rgba[offset + 3] > 8 { visible += 1 }
            var delta = 0
            for c in 0..<4 {
                let v = Int(rgba[offset + c])
                hash = (hash ^ UInt64(v >> 3)) &* 1099511628211
                contrast = max(contrast, abs(v - Int(rgba[c])))
                if offset % 128 != 0 { delta = max(delta, abs(v - Int(rgba[offset + c - 4]))) }
                if offset >= 128 { delta = max(delta, abs(v - Int(rgba[offset + c - 128]))) }
            }
            if delta > 27 { edges += 1 }
        }
        guard visible >= 5, contrast > 3 else { return nil }
        let side = min(width, height)
        if side < 128 || edges < 8 { return (.poor, hash) }
        if side < 256 { return (.acceptable, hash) }
        if side < 512 { return (.good, hash) }
        return (side < 1024 ? .high : .excellent, hash)
    }

    #if canImport(ImageIO)
    static func decode(_ data: Data, target: Int) -> IconBitmap? {
        guard !data.isEmpty, data.count <= IconTransport.maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int, safe(w, h) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(w, h), target)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4096)
        let ok = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 32, height: 32, bitsPerComponent: 8,
                                          bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
            return true
        }
        guard ok, let (quality, hash) = inspect(rgba, width: w, height: h) else { return nil }
        return IconBitmap(image: image, width: w, height: h, quality: quality, fingerprint: hash)
    }
    #endif
}

/// A generic icon shared by many unrelated titles is not a reliable identity.
struct IconRepetition {
    private var names = [UInt64: Set<String>]()
    mutating func register(_ hash: UInt64, title: String) -> Bool {
        if names.count >= 4096 && names[hash] == nil { names.removeAll(keepingCapacity: true) }
        if !repeated(hash) { names[hash, default: []].insert(title) }
        return repeated(hash)
    }
    func repeated(_ hash: UInt64) -> Bool { (names[hash]?.count ?? 0) >= 6 }
}
