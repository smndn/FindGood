import Foundation

extension UploadQueue {
    /// Whether the queue saved at `stateURL` still has a trip to send or a receipt to collect: a batch without its
    /// receipt that has a file waiting, sending or paused, or every file arrived. Only reads the file, so the app can
    /// decide at launch whether to carry on sending without making a queue (or opening a window).
    public static func hasUnfinishedWork(at stateURL: URL = UploadQueue.defaultStateURL) -> Bool {
        guard let data = try? Data(contentsOf: stateURL), let saved = try? IngestWire.decoder.decode(Saved.self, from: data) else { return false }
        return saved.batches.contains { batch in
            guard batch.receipt == nil, batch.stranded == nil, !batch.jobs.isEmpty else { return false }
            return batch.jobs.allSatisfy { $0.state == .arrived } || batch.jobs.contains { $0.state != .arrived && $0.state != .failed }
        }
    }
}
