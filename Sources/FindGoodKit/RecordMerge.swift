import Foundation

/// One writer's change to a record, laid over the record as it is on disk now (`Library.save(_:changedFrom:)`).
///
/// A writer that read a record, worked on it for a while (a classification, a transcript, a mirror's journal) and saves
/// it back must not write over what others saved meanwhile: a use recorded through the API, an arrival's verified master
/// copy and hash, a rating from a mirror. So only what this writer changed is taken from its copy (what differs from the
/// record as it read it), and everything else stays as it is now:
///
/// - each top-level field this writer changed is its value (a field it took away is taken away);
/// - `locations` go copy by copy (by location and role): a copy this writer added, changed or removed, and no other;
/// - `usage` and the classification's `tags` are lists: what this writer added is added, what it removed is removed;
/// - the classification's other fields go one by one, so a tag added meanwhile survives a reclassification of the rest;
/// - `facts` go as deep as they go (`nested`): a 360 bundle's member hashes written meanwhile survive a new index pass;
/// - `rev` is never taken from either: the save gives the next one.
enum RecordMerge {
    static func merge(original: ClipRecord?, mine: ClipRecord, current: ClipRecord) throws -> ClipRecord {
        let before = try original.map(object) ?? [:]
        let after = try object(mine)
        var now = try object(current)
        for key in Set(before.keys).union(after.keys) where key != "rev" {
            let was = before[key], wants = after[key]
            guard !same(was, wants) else { continue }
            switch key {
            case "locations":
                now[key] = list(was, wants, now[key]) { element in
                    let copy = element as? [String: Any]
                    return "\(copy?["at"] as? String ?? "")|\(copy?["role"] as? String ?? "")"
                }
            case "usage":
                now[key] = list(was, wants, now[key], key: text)
            case "classification":
                now[key] = classification(was, wants, now[key])
            case "facts":
                now[key] = nested(was, wants, now[key])
            default:
                now[key] = wants
            }
        }
        let data = try JSONSerialization.data(withJSONObject: now, options: [.sortedKeys])
        return try FileIO.decoder.decode(ClipRecord.self, from: data)
    }

    /// The record as JSON, as the catalogue keeps it.
    static func object(_ record: ClipRecord) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: FileIO.encoder.encode(record)) as? [String: Any] else {
            throw FindGoodError.invalid("The record \(record.id) couldn't be read as JSON.")
        }
        return object
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case (let a?, let b?): (a as AnyObject).isEqual(b)
        default: false
        }
    }

    /// A value's JSON text, to tell list items apart.
    static func text(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys]) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// A list this writer changed from `was` to `wants`, applied to the list as it is `now`: items (told apart by `key`)
    /// it added or changed are put in (in place, else at the end), items it removed are taken out, the rest stay. Nil
    /// when the list ends up empty and the writer left none.
    static func list(_ was: Any?, _ wants: Any?, _ now: Any?, key: (Any) -> String) -> Any? {
        // Nobody else changed it: exactly this writer's list, in its order.
        if same(was, now) { return wants }
        let before = (was as? [Any]) ?? [], after = (wants as? [Any]) ?? []
        var result = (now as? [Any]) ?? []
        let oldItems = Dictionary(before.map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        let newItems = Dictionary(after.map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        for item in after {
            let k = key(item)
            if let old = oldItems[k], same(old, item) { continue }
            if let at = result.firstIndex(where: { key($0) == k }) { result[at] = item }
            // An item this writer only changed, which another writer took away meanwhile, stays away (a location a
            // journal's evict removed doesn't come back because a verify pass touched it).
            else if oldItems[k] == nil { result.append(item) }
        }
        for item in before where newItems[key(item)] == nil {
            let k = key(item)
            result.removeAll { key($0) == k }
        }
        if result.isEmpty, wants == nil { return nil }
        return result
    }

    /// A value laid over as deep as it goes: objects key by key (only what this writer changed), lists of objects named
    /// by `relativePath` (a 360 bundle's members) item by item, anything else whole. So an index pass refreshing `facts`
    /// keeps the member hashes an arrival wrote meanwhile.
    static func nested(_ was: Any?, _ wants: Any?, _ now: Any?) -> Any? {
        if same(was, now) { return wants }
        if same(was, wants) { return now }
        if let before = was as? [String: Any], let after = wants as? [String: Any], var current = now as? [String: Any] {
            for key in Set(before.keys).union(after.keys) where !same(before[key], after[key]) {
                current[key] = nested(before[key], after[key], current[key])
            }
            return current
        }
        func named(_ value: Any?) -> [String: Any]? {
            guard let items = value as? [[String: Any]], !items.isEmpty, items.allSatisfy({ $0["relativePath"] is String }) else { return nil }
            return Dictionary(items.map { ($0["relativePath"] as! String, $0 as Any) }, uniquingKeysWith: { a, _ in a })
        }
        if let after = wants as? [[String: Any]], let wanted = named(wants), let current = named(now) {
            let before = named(was) ?? [:]
            var out: [Any] = after.map { item in
                let path = item["relativePath"] as! String
                return nested(before[path], item, current[path] ?? item) ?? item
            }
            // Added by another writer meanwhile: kept.
            for item in (now as? [[String: Any]]) ?? [] {
                let path = item["relativePath"] as! String
                if wanted[path] == nil, before[path] == nil { out.append(item) }
            }
            return out
        }
        return wants
    }

    /// The classification field by field (its `tags` as a list). A classification made or taken away whole is taken whole.
    static func classification(_ was: Any?, _ wants: Any?, _ now: Any?) -> Any? {
        if same(was, now) { return wants }
        guard let before = was as? [String: Any], let after = wants as? [String: Any], var current = now as? [String: Any] else { return wants }
        for key in Set(before.keys).union(after.keys) {
            guard !same(before[key], after[key]) else { continue }
            current[key] = key == "tags" ? (list(before[key], after[key], current[key], key: text) ?? []) : after[key]
        }
        return current
    }
}

extension Library {
    /// Saves `record` as this writer's change to `original` (the record as the writer read it; nil for one it made
    /// new), under the catalog's lock: the record is read again as it is now and only what this writer changed is laid
    /// over it (`RecordMerge`), so a use, a verified copy, a hash or a rating another writer saved since is kept. Saved
    /// as `write` saves (the next revision on the base's own folder). Returns the record as written: carry on from it.
    ///
    /// Every writer that reads a record, changes it and writes it back saves this way (or with `update`).
    @discardableResult
    public func save(_ record: ClipRecord, changedFrom original: ClipRecord?, sidecar: Bool = true, revision: RevisionRule = .next) throws -> ClipRecord {
        let written = try update(record.id, orCreate: record, sidecar: sidecar, revision: revision) { current in
            current = try RecordMerge.merge(original: original, mine: record, current: current)
        }
        return written ?? record
    }
}
