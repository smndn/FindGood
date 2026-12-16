import Foundation

// The maths of the scene-change signal (CUTTING_ROOM_PLAN.md §5.1): one small frame
// per second, a colour histogram each, and the share of seconds where the histogram
// moved a lot. A talking head barely moves; a montage cuts every second or two.
// Pure so it is tested anywhere; `SceneChange` supplies the pixels.

public enum SceneChangeMath {
    /// Bins per channel. Coarse on purpose: camera noise and small motion stay in
    /// their bin, a cut to a different shot does not.
    public static let binsPerChannel = 16
    /// Half-L1 histogram distance (0 identical, 1 disjoint) at or above which two
    /// consecutive samples count as a change of scene.
    public static let changeThreshold = 0.3

    /// A normalised histogram: R, G and B bins in turn, each channel summing to 1.
    public struct Histogram: Equatable, Sendable {
        public var bins: [Double]
        public init(bins: [Double]) { self.bins = bins }
    }

    /// Histogram of 8-bit RGBA (or RGBX) pixels; alpha is ignored.
    public static func histogram(rgba: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) -> Histogram {
        let bins = binsPerChannel, binWidth = 256 / bins
        var counts = [Int](repeating: 0, count: bins * 3)
        guard width > 0, height > 0, bytesPerRow >= width * 4, rgba.count >= bytesPerRow * (height - 1) + width * 4 else {
            return Histogram(bins: [Double](repeating: 0, count: bins * 3))
        }
        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                let i = row + x * 4
                counts[Int(rgba[i]) / binWidth] += 1
                counts[bins + (Int(rgba[i + 1]) / binWidth)] += 1
                counts[2 * bins + (Int(rgba[i + 2]) / binWidth)] += 1
            }
        }
        let total = Double(width * height)
        return Histogram(bins: counts.map { Double($0) / total })
    }

    public static func histogram(rgba: [UInt8], width: Int, height: Int) -> Histogram {
        rgba.withUnsafeBytes { histogram(rgba: $0, width: width, height: height, bytesPerRow: width * 4) }
    }

    /// Mean over the three channels of half the L1 distance: 0…1.
    public static func distance(_ a: Histogram, _ b: Histogram) -> Double {
        guard a.bins.count == b.bins.count, !a.bins.isEmpty else { return 0 }
        return zip(a.bins, b.bins).reduce(0) { $0 + abs($1.0 - $1.1) } / 2 / 3
    }
}
