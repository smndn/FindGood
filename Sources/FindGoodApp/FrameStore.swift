import AppKit
import CryptoKit
import FindGoodKit

/// Contact-sheet frames for thumbnails and skimming. Sheets are read off the main thread and kept
/// twice: decoded in memory, and as files in the Mac's cache folder, so a sheet comes off a
/// spinning drive once and from the SSD after that.
@MainActor
final class FrameStore {
    private let images = NSCache<NSString, NSImage>()
    private let pages = NSCache<NSString, CGImageBox>()
    private var loading: [String: Task<NSImage?, Never>] = [:]
    private var loadingPages: [String: Task<CGImageBox?, Never>] = [:]
    private var generation = 0
    nonisolated static let cacheFolder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("org.cutgood.findgood/sheets", isDirectory: true)
    }()

    /// Memory is capped by bytes, not counts: a decoded sheet is 8–15 MB, a thumbnail about 0.4 MB.
    init() {
        images.totalCostLimit = 160 << 20
        pages.totalCostLimit = 64 << 20
        Task.detached(priority: .background) { Self.trimCache(to: 2 << 30) }
    }

    /// Keeps the sheet cache on the Mac under `limit` bytes, dropping the sheets looked at longest ago.
    nonisolated static func trimCache(to limit: Int) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentAccessDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheFolder, includingPropertiesForKeys: keys)) ?? []
        var entries = files.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentAccessDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        entries.sort { $0.2 < $1.2 }
        for (url, size, _) in entries where total > limit * 3 / 4 {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }

    func removeAll() {
        generation += 1
        for task in loading.values { task.cancel() }
        for task in loadingPages.values { task.cancel() }
        loading.removeAll()
        loadingPages.removeAll()
        images.removeAllObjects()
        pages.removeAllObjects()
    }

    func cached(_ id: String, index: Int) -> NSImage? { images.object(forKey: "\(id)@\(index)" as NSString) }

    func load(_ id: String, index: Int, layout: ClipRecord.Sheet, sheetURL: @escaping @Sendable (Int) -> URL) async -> NSImage? {
        guard layout.columns > 0, layout.rows > 0, index >= 0, layout.timesSeconds.indices.contains(index) else { return nil }
        let key = "\(id)@\(index)"
        let generation = generation
        if let image = images.object(forKey: key as NSString) { return image }
        if let running = loading[key] { return await running.value }
        let page = index / layout.perPage + 1, at = index % layout.perPage
        let pageKey = "\(id)#\(page)"
        let decoded = pages.object(forKey: pageKey as NSString)
        let task = Task<NSImage?, Never> {
            let sheet: CGImageBox?
            if let decoded { sheet = decoded }
            else {
                let read: Task<CGImageBox?, Never>
                if let running = loadingPages[pageKey] { read = running }
                else {
                    read = Task.detached(priority: .userInitiated) { Self.readSheet(id: id, page: page, from: sheetURL(page)) }
                    loadingPages[pageKey] = read
                }
                sheet = await read.value
                guard !Task.isCancelled, self.generation == generation else { return nil }
                loadingPages[pageKey] = nil
                if let sheet { pages.setObject(sheet, forKey: pageKey as NSString, cost: sheet.bytes) }
            }
            guard let sheet, !Task.isCancelled, self.generation == generation else { return nil }
            // Drawing/downsampling forces bitmap work; keep it off the UI thread too.
            let frame = await Task.detached(priority: .userInitiated) { () -> CGImageBox? in
                let cg = sheet.image
                let width = cg.width / layout.columns, height = cg.height / layout.rows
                guard width > 4, height > 4 else { return nil }
                let rect = CGRect(x: (at % layout.columns) * width, y: (at / layout.columns) * height, width: width, height: height).insetBy(dx: 2, dy: 2)
                guard let cropped = cg.cropping(to: rect), let frame = Self.copy(cropped, maxWidth: 480) else { return nil }
                return CGImageBox(frame)
            }.value
            guard let frame, !Task.isCancelled, self.generation == generation else { return nil }
            let image = NSImage(cgImage: frame.image, size: NSSize(width: frame.image.width, height: frame.image.height))
            images.setObject(image, forKey: key as NSString, cost: frame.bytes)
            return image
        }
        loading[key] = task
        let image = await task.value
        if self.generation == generation { loading[key] = nil }
        return image
    }

    /// A frame in its own small bitmap. A plain crop keeps the whole decoded sheet alive behind it,
    /// so a few hundred thumbnails would hold gigabytes.
    nonisolated static func copy(_ image: CGImage, maxWidth: Int) -> CGImage? {
        let scale = min(1, Double(maxWidth) / Double(image.width))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// The sheet from the Mac's cache, else from the drive (copied into the cache on the way).
    nonisolated static func readSheet(id: String, page: Int, from url: URL) -> CGImageBox? {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        let local = cacheFolder.appendingPathComponent(page == 1 ? "\(name).jpg" : "\(name)-p\(page).jpg")
        var data = try? Data(contentsOf: local)
        if data == nil, let remote = try? Data(contentsOf: url) {
            data = remote
            try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
            try? remote.write(to: local, options: .atomic)
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        return CGImageBox(image)
    }
}

/// A decoded sheet, for NSCache (which needs a class).
final class CGImageBox: @unchecked Sendable {
    let image: CGImage
    var bytes: Int { image.bytesPerRow * image.height }
    init(_ image: CGImage) { self.image = image }
}
