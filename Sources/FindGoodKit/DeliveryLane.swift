import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import CutGoodCore

/// An option FindGood sent to CutGood, asked for as a file (Good Junk's docs/contracts/goodjunk.deliveries.v1.md):
/// CutGood's agent on the iPhone has no drives, so when it picks a clip from a hunt, the Mac that has the clip's library
/// sends the stretch it wants. A lane of its own, beside the hunt lane and the link lane, claims each one, finds the
/// file in the library, exports it (`DeliveryExport`), streams it up and says it's done, or why it couldn't, in plain
/// words. Nothing in the library changes.
public enum DeliveryExport {
    /// What a delivery is sent as.
    public struct Made: Sendable, Equatable {
        public var file: URL
        public var contentType: String
        public var duration: Double?
        public var width: Int?
        public var height: Int?
        public init(file: URL, contentType: String, duration: Double? = nil, width: Int? = nil, height: Int? = nil) {
            self.file = file; self.contentType = contentType; self.duration = duration; self.width = width; self.height = height
        }
    }

    /// Why a delivery couldn't be sent, in a sentence for CutGood's agent.
    public struct Problem: Error, LocalizedError, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Good Junk takes at most this much: its Worker's request limit, less a little.
    public static let limit = 95 * 1024 * 1024
    /// The presets tried in turn for a video: 1080p HEVC, then 720p H.264 when that is over the limit.
    static let presets = [AVAssetExportPresetHEVC1920x1080, AVAssetExportPreset1280x720]
    /// The picture types Good Junk takes as they are, by extension.
    static let stillTypes = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "heic": "image/heic", "webp": "image/webp",
                             "gif": "image/gif", "tif": "image/tiff", "tiff": "image/tiff"]

    /// A file name Good Junk takes (letters, digits, spaces and a little punctuation), from the clip's title.
    public static func fileName(_ title: String?, fallback: String, ext: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _().,'+-"))
        let words = (title ?? "").folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.map { $0.isASCII && allowed.contains($0) ? Character($0) : " " }
        let collapsed = String(words).split(separator: " ").joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let stem = String((collapsed.isEmpty ? fallback : collapsed).prefix(100)).trimmingCharacters(in: .whitespaces)
        return "\(stem.isEmpty ? "clip" : stem).\(ext)"
    }

    /// The delivery's file from `source`: a still as it is (as a JPEG when Good Junk doesn't take its type), a video's
    /// stretch `from`…`to` (nil ends are the clip's own) as an MP4 of at most 1080p, HEVC, else 720p H.264 when that is
    /// over `limit`. Written into `folder`.
    public static func make(from source: URL, media: String, from: Double?, to: Double?, title: String?, into folder: URL,
                            limit: Int = limit) async throws -> Made {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = source.pathExtension.lowercased()
        let isStill = media == "still" || UTType(filenameExtension: ext)?.conforms(to: .image) == true
        if isStill { return try still(source, title: title, into: folder, limit: limit) }
        let asset = AVURLAsset(url: source)
        let length = try await asset.load(.duration).seconds
        guard length.isFinite, length > 0 else { throw Problem("FindGood couldn't read \(source.lastPathComponent) as a video.") }
        let start = min(max(0, from ?? 0), length)
        let end = min(length, to ?? length)
        guard end - start >= 0.05 else { throw Problem("That stretch (\(seconds(from ?? 0))–\(seconds(to ?? length))) is past the clip's end (\(seconds(length))).") }
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
        let out = folder.appendingPathComponent(fileName(title, fallback: source.deletingPathExtension().lastPathComponent, ext: "mp4"))
        for preset in presets {
            try? FileManager.default.removeItem(at: out)
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            session.timeRange = range
            session.shouldOptimizeForNetworkUse = true
            do { try await session.export(to: out, as: .mp4) } catch {
                throw Problem("FindGood couldn't export \(source.lastPathComponent): \(error.localizedDescription)")
            }
            let size = (try? out.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size > 0 else { continue }
            if size <= limit {
                let made = AVURLAsset(url: out)
                let duration = try? await made.load(.duration).seconds
                var width: Int?, height: Int?
                if let track = try? await made.loadTracks(withMediaType: .video).first,
                   let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                    let upright = natural.applying(transform)
                    width = Int(abs(upright.width).rounded()); height = Int(abs(upright.height).rounded())
                }
                return Made(file: out, contentType: "video/mp4", duration: duration, width: width, height: height)
            }
        }
        try? FileManager.default.removeItem(at: out)
        throw Problem("That stretch is too long to send (over \(limit / 1_048_576) MB even at 720p): ask for a shorter one.")
    }

    /// A picture as it is, or as a JPEG when Good Junk doesn't take its type.
    static func still(_ source: URL, title: String?, into folder: URL, limit: Int) throws -> Made {
        let ext = source.pathExtension.lowercased()
        let (width, height) = pixels(source)
        let stem = source.deletingPathExtension().lastPathComponent
        if let type = stillTypes[ext] {
            let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= limit else { throw Problem("\(source.lastPathComponent) is over \(limit / 1_048_576) MB, too big to send.") }
            let out = folder.appendingPathComponent(fileName(title, fallback: stem, ext: ext))
            try? FileManager.default.removeItem(at: out)
            try FileManager.default.copyItem(at: source, to: out)
            return Made(file: out, contentType: type, width: width, height: height)
        }
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) else {
            throw Problem("FindGood couldn't read \(source.lastPathComponent) as a picture.")
        }
        let out = folder.appendingPathComponent(fileName(title, fallback: stem, ext: "jpg"))
        guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Problem("FindGood couldn't write \(out.lastPathComponent).")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Problem("FindGood couldn't write \(out.lastPathComponent).") }
        return Made(file: out, contentType: "image/jpeg", width: image.width, height: image.height)
    }

    /// A picture's upright size in pixels.
    static func pixels(_ url: URL) -> (Int?, Int?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return (nil, nil) }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (height, width) : (width, height)
    }

    static func seconds(_ value: Double) -> String { String(format: "%.1f s", value) }
}

// MARK: - The delivery lane

extension GoodJunkWorker {
    /// Exports a claimed delivery's file from where it is in its library; tests put a stub here.
    public typealias MakeDelivery = @Sendable (_ source: URL, _ delivery: GJDelivery, _ folder: URL) async throws -> DeliveryExport.Made

    /// Deliveries, one at a time, beside the hunt and link lanes: polls every `poll` while nothing comes, at once after
    /// one was sent. A Good Junk without deliveries rests the lane for half an hour.
    func deliveryLane(poll: Duration = .seconds(15), events: @escaping @Sendable (Event) -> Void) async {
        while !Task.isCancelled {
            do {
                if try await claimAndDeliver(events: events) { continue }
            } catch is CancellationError {
                return
            } catch {
                events(.note("Files for CutGood: \(error.localizedDescription)"))
            }
            try? await Task.sleep(for: poll)
        }
    }

    /// Claims the next delivery and sends it: found in its library, exported, streamed up, finished; or failed with why.
    /// The lease is renewed every `deliveryRenewEvery` throughout the export and the upload, with the claim's token; a
    /// renewal answered `lease_lost` stops it there (another Mac has it now, or it was finished). False when there was
    /// nothing to send.
    @discardableResult
    public func claimAndDeliver(events: @escaping @Sendable (Event) -> Void) async throws -> Bool {
        if let until = deliveriesPausedUntil, until > Date() { return false }
        let id: String
        if let known = workerId { id = known } else { id = try await heartbeat() }
        let delivery: GJDelivery
        do {
            guard let claimed = try await client.claimDelivery(workerId: id) else { return false }
            delivery = claimed
        } catch let error as GoodJunkError where error.status == 404 && error.code != "worker_not_found" {
            setDeliveriesPaused(Date().addingTimeInterval(30 * 60))
            events(.note("Good Junk can't send files to CutGood yet: the lane waits for its update."))
            return false
        }
        let claim = delivery.claim
        let title = delivery.clip?.title ?? delivery.clip?.relative_path.map { ($0 as NSString).lastPathComponent } ?? "A clip"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FindGood deliveries", isDirectory: true)
            .appendingPathComponent(delivery.id, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = self.client
        do {
            let source = try Self.deliverySource(delivery, libraries: libraries)
            let make = makeDelivery
            let sending = Task { () throws -> DeliveryExport.Made in
                let made: DeliveryExport.Made
                if let make { made = try await make(source, delivery, folder) } else {
                    made = try await DeliveryExport.make(from: source, media: delivery.clip?.media ?? "video", from: delivery.from_s, to: delivery.to_s,
                                                         title: delivery.clip?.title, into: folder)
                }
                try Task.checkCancellation()
                try await client.putDeliveryFile(delivery.id, workerId: id, claim: claim, name: made.file.lastPathComponent,
                                                 contentType: made.contentType, file: made.file)
                return made
            }
            // A long export or a slow upload outlasts the 10-minute lease: it's renewed throughout.
            let lost = LostLease()
            let every = deliveryRenewEvery
            let keepalive = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: every)
                    if Task.isCancelled { break }
                    do {
                        try await client.renewDelivery(delivery.id, workerId: id, claim: claim)
                    } catch let error as GoodJunkError where error.code == "lease_lost" {
                        await lost.set(error)
                        sending.cancel()
                        break
                    } catch {
                        // Offline for a moment, or a Good Junk without renewals: tried again next time, while the lease lasts.
                    }
                }
            }
            defer { keepalive.cancel() }
            let made: DeliveryExport.Made
            do {
                made = try await withTaskCancellationHandler { try await sending.value } onCancel: { sending.cancel() }
            } catch {
                if let error = await lost.error { throw error }
                throw error
            }
            keepalive.cancel()
            if let error = await lost.error { throw error }
            try await client.finishDelivery(delivery.id, workerId: id, claim: claim, duration: made.duration, width: made.width, height: made.height)
            events(.note("Sent \(title) to CutGood\(Self.stretchWords(delivery, made: made))."))
        } catch let error as GoodJunkError where error.code == "lease_lost" {
            events(.note("Stopped sending \(title): it finished, or another Mac has it now."))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let why = (error as? DeliveryExport.Problem)?.message ?? (error as? GoodJunkError)?.message ?? error.localizedDescription
            events(.note("Couldn't send \(title) to CutGood: \(why)"))
            try? await client.finishDelivery(delivery.id, workerId: id, claim: claim, failed: why)
        }
        return true
    }

    /// " (12.0–19.5 s, 7.5 s)" for a video's stretch; nothing for a still.
    static func stretchWords(_ delivery: GJDelivery, made: DeliveryExport.Made) -> String {
        guard made.contentType.hasPrefix("video/") else { return "" }
        let from = delivery.from_s ?? 0
        let range = delivery.to_s.map { String(format: "%.1f–%.1f s", from, $0) } ?? String(format: "from %.1f s", from)
        return made.duration.map { String(format: " (%@, %.1f s)", range, $0) } ?? " (\(range))"
    }

    /// Where a delivery's clip is on this Mac: its library (the Overlay library, or B-roll for a B-roll result), checked
    /// to be the one the delivery names (its kind and name, as this Mac's heartbeat gives them), then the file under its
    /// root by the result's path, or by its record when the path is gone. Only a regular media file whose real place
    /// (every symlink followed) is inside the library's real root is sent. Throws, in plain words, when the drive isn't
    /// attached, the library isn't the one asked for, or the file isn't there.
    static func deliverySource(_ delivery: GJDelivery, libraries: Libraries) throws -> URL {
        guard let clip = delivery.clip else { throw DeliveryExport.Problem("Good Junk didn't say which clip to send.") }
        let library: Library
        switch clip.library_kind {
        case "broll":
            guard let broll = libraries.broll else { throw DeliveryExport.Problem("This Mac has no B-roll library chosen in FindGood.") }
            library = broll
        case "overlay":
            library = libraries.overlay
        default:
            throw DeliveryExport.Problem("FindGood doesn't send clips from a library of kind “\(clip.library_kind)”.")
        }
        let wanted = clip.library_name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = wanted.flatMap { $0.isEmpty ? nil : $0 } ?? library.info()?.name ?? library.root.lastPathComponent
        guard FileManager.default.fileExists(atPath: library.root.path), let root = realPath(library.root) else {
            throw DeliveryExport.Problem("The \(name) drive isn't attached.")
        }
        // The library this Mac would read from must be the one the delivery names, else it's another Mac's clip.
        let info = library.info()
        let ours = info?.name ?? library.root.lastPathComponent
        if let kind = info?.kind, kind.rawValue != clip.library_kind {
            let asked = clip.library_kind == "broll" ? "B-roll" : "Overlay"
            throw DeliveryExport.Problem("That clip is in a \(asked) library, but \(ours) is this Mac's \(kind.title) library, so it isn't this Mac's to send.")
        }
        if let wanted, !wanted.isEmpty, wanted.compare(ours, options: [.caseInsensitive]) != .orderedSame {
            throw DeliveryExport.Problem("That clip is on \(wanted), not this Mac's \(ours), so it isn't this Mac's to send.")
        }
        func inside(_ relative: String?) -> URL? {
            guard let relative, !relative.isEmpty, !relative.hasPrefix("/"),
                  let real = realPath(library.root.appendingPathComponent(relative)), real.hasPrefix(root + "/"), isMediaFile(real) else { return nil }
            return URL(fileURLWithPath: real)
        }
        if let file = inside(clip.relative_path) { return file }
        // A clip id names a record in the catalog: only a plain one is read.
        let record = isClipId(clip.clip_id) ? try? library.record(clip.clip_id) : nil
        if let file = inside(record?.library?.relativePath) ?? inside(record?.source.relativePath) { return file }
        throw DeliveryExport.Problem("\(clip.title ?? clip.relative_path ?? "That clip") isn't on \(name) any more.")
    }

    /// Where `url` really is, every symlink followed; nil when it isn't there.
    static func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A regular file (not a folder, a device or a socket) of a video or picture type.
    static func isMediaFile(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        let ext = (path as NSString).pathExtension.lowercased()
        if SourceScan.videoExtensions.contains(ext) || OwnMedia.stillExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .image)
    }

    /// A clip id as FindGood makes them ("fg1-…"): letters, digits, dots, dashes and underscores, never a path.
    static func isClipId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128, !id.hasPrefix("."), !id.contains("..") else { return false }
        return id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }
}

/// The lease a delivery lost while it was being sent, as its renewal heard.
private actor LostLease {
    private(set) var error: GoodJunkError?
    func set(_ error: GoodJunkError) { if self.error == nil { self.error = error } }
}
