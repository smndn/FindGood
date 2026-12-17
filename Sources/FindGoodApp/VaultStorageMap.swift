import Foundation
import FindGoodKit

// Where everything lives (docs/VAULT.md): this Mac's part in the vault, what each place holds, each library's four
// parts, and what's left to set up. Pure: built from `VaultThisMac` and the libraries the page already has, so the
// Settings › Libraries, Settings › Home base and the tests all read the same words. Nothing here reads a drive or the network.

/// This Mac's part in the vault.
enum VaultMacRole: Equatable {
    /// Keeps the RAID and every library's catalogue, takes trips in, backs up, and stays on.
    case homeBase(running: Bool)
    /// Paired with the home base; carries a travel mirror and sends its changes and trips home.
    case travelMac(base: String, reachable: Bool)
    /// Neither yet: everything it shows is on this Mac's own drives.
    case standalone

    var title: String {
        switch self {
        case .homeBase: "Home base"
        case .travelMac: "Travel Mac"
        case .standalone: "On its own"
        }
    }

    /// "This Mac is the home base · answering".
    var headline: String {
        switch self {
        case .homeBase(let running): "This Mac is the home base" + (running ? "" : " · stopped")
        case .travelMac(let base, _): "This Mac travels, paired with \(LibraryWords.spoken(base, kind: .base))"
        case .standalone: "This Mac is on its own"
        }
    }

    var detail: String {
        switch self {
        case .homeBase:
            "It keeps the master archive and every library's catalogue, takes trips in, backs up to Google Drive, and answers your other Macs and apps. It needs to stay on."
        case .travelMac(let base, let reachable):
            "Originals and the master catalogue stay on \(LibraryWords.spoken(base, kind: .base)). Your travel drive carries a copy of the catalogue and the clips you chose; what you change on it goes home when you sync"
                + (reachable ? "." : ", next time \(LibraryWords.spoken(base, kind: .base)) can be reached.")
        case .standalone:
            "No home base yet: every library here lives on this Mac's own drives. Make this Mac the home base if it keeps the RAID and stays on, or pair it with the one that does."
        }
    }

    var symbol: String {
        switch self {
        case .homeBase: "macstudio"
        case .travelMac: "laptopcomputer"
        case .standalone: "desktopcomputer"
        }
    }

    var isHomeBase: Bool { if case .homeBase = self { true } else { false } }
    var isTravelMac: Bool { if case .travelMac = self { true } else { false } }
    /// The home base's name as said in a sentence ("the Studio"), or "the home base".
    var baseWords: String {
        if case .travelMac(let base, _) = self { return LibraryWords.spoken(base, kind: .base) }
        return "the home base"
    }
}

/// What Settings › Libraries knows about this Mac beyond its libraries: its part, and what the home base keeps where.
struct VaultThisMac: Equatable {
    enum Backup: Equatable {
        /// No Google Drive folder, or no rclone, on the home base.
        case notSetUp
        /// Set up: so much of so much copied so far (0 of 0 before the first run), to this folder on Drive.
        case ready(done: Int64, total: Int64, remote: String?)
    }

    var role: VaultMacRole = .standalone
    /// On the home base: the RAID folder trips are filed into (`HomeBaseSettings.masterRoot`).
    var tripsGoTo: String?
    /// On the home base: where its working state lives; nil = Application Support on this Mac's own disk.
    var stateFolder: String?
    /// On the home base: other Macs with FindGood paired with it (each may carry a travel mirror).
    var pairedMacs: [String] = []
    var backup: Backup = .notSetUp
}

/// The plain words every vault screen uses for what each place holds.
enum VaultWhereWords {
    static let goodJunk = "Good Junk holds none of your library: no footage, no catalogue, no ratings or tags. It only signs you in and passes CutGood's web hunts along."
    static let catalogue = "The library's brain: ratings, tags, contact sheets, transcripts and what to look for, in its .findgood folder."

    static let baseHolds = [
        "Every original, on the master archive. Only ever added to.",
        "Each library's catalogue (.findgood): ratings, tags, sheets.",
        "Its working state: trips arriving, exports, the backup's log.",
    ]
    static let mirrorHolds = [
        "A copy of the catalogue, so search works anywhere.",
        "The clips you chose to carry: a cached subset.",
        "What you change on the road, until it syncs home.",
    ]
    /// What a place holds, in one line (Settings › Libraries).
    static func short(_ kind: VaultStorageMap.Place.Kind) -> String {
        switch kind {
        case .homeBase: "Every original (add-only), each catalogue, the base's state"
        case .travelMirror: "A catalogue copy and the clips you carry; syncs home"
        case .driveBackup: "A copy of the footage only; nothing is deleted there"
        }
    }

    static let driveHolds = [
        "A plain copy of RawFootage, in the same folders.",
        "Footage only: no catalogue, ratings or tags.",
        "Upload only: nothing is ever deleted there.",
    ]
}

/// Where everything lives (Settings › Libraries): three places and what's left to set up.
struct VaultStorageMap: Equatable {
    /// How a drive or folder in a place is right now.
    enum State: Equatable {
        /// Attached to this Mac and readable.
        case here
        /// Somewhere else, as it should be ("at the Studio", "with your travel Mac").
        case away(String)
        /// Should be here but isn't ("switched off", "not plugged in").
        case off(String)
        /// Asked for, not set up.
        case notSetUp
    }

    /// One drive or folder in a place: "LocalRAID · /Volumes/LocalRAID/… · Master archive for Flight Formula B-roll".
    struct Drive: Identifiable, Equatable {
        var id: String
        var name: String
        var path: String?
        /// What it holds, in a few words.
        var holds: String
        var state: State
    }

    /// A line that needs a look, or just says how it's going.
    struct Note: Equatable {
        var text: String
        var caution: Bool
    }

    struct Place: Identifiable, Equatable {
        enum Kind: String { case travelMirror, homeBase, driveBackup }
        var kind: Kind
        var title: String
        /// "This Mac · answering", "PNYSSD", "32% of 13 TB".
        var subtitle: String
        var holds: [String]
        var drives: [Drive]
        /// This Mac is (or carries) this place.
        var isThisMac: Bool
        /// False: there's nothing here yet (drawn dashed).
        var isSetUp: Bool
        var notes: [Note] = []
        var id: String { kind.rawValue }
        var symbol: String {
            switch kind {
            case .travelMirror: "externaldrive"
            case .homeBase: "house"
            case .driveBackup: "externaldrive.badge.icloud"
            }
        }
    }

    /// One thing to do (or done) to set the vault up, in order.
    struct Step: Identifiable, Equatable {
        enum State: Equatable { case done, next, optional, later }
        enum Action: Equatable {
            /// A Settings tab (`VaultSettingsTab`).
            case settings(String)
            /// Set Up for the Vault on this library.
            case setUp(String)
        }
        var id: String
        var title: String
        var detail: String
        var state: State
        var action: Action?
        var actionTitle: String?
    }

    var role: VaultMacRole
    /// Travel mirror, home base, Drive backup: left to right, the road, home, and the copy off-site.
    var places: [Place]
    var steps: [Step]

    /// Nothing left that has to be done (optional steps may still be open).
    var isSetUp: Bool { !steps.contains { $0.state == .next } }
    var stepsDone: Int { steps.filter { $0.state == .done }.count }

    func place(_ kind: Place.Kind) -> Place? { places.first { $0.kind == kind } }

    // MARK: Making it

    static func make(_ mac: VaultThisMac, libraries: [VaultLibrarySummary]) -> VaultStorageMap {
        let own = libraries.filter { !$0.readOnly }
        return VaultStorageMap(role: mac.role, places: [mirror(mac, own), base(mac, own), backup(mac, own)], steps: steps(mac, own))
    }

    /// "Flight Formula B-roll", "Flight Formula B-roll and Overlay", "3 libraries".
    static func names(_ libraries: [String]) -> String {
        switch libraries.count {
        case 0: ""
        case 1: libraries[0]
        case 2: libraries[0] + " and " + libraries[1]
        default: "\(libraries.count) libraries"
        }
    }

    /// One drive as several libraries list it, once (by its name, so one RAID holding two libraries' archives is one
    /// line), with the libraries that use it and every folder they use on it.
    struct Grouped {
        var summary: VaultLocationSummary
        var libraries: [String] = []
        var roots: [String] = []
        var allAddOnly = true
        /// The folder, when there's just one.
        var path: String? { roots.count == 1 ? roots[0] : nil }
    }

    private static func grouped(_ libraries: [VaultLibrarySummary], where keep: (VaultLocationSummary) -> Bool) -> [Grouped] {
        var order: [String] = [], found: [String: Grouped] = [:]
        for library in libraries {
            for summary in library.locations where keep(summary) {
                let key = summary.location.name
                if found[key] == nil { order.append(key); found[key] = Grouped(summary: summary) }
                if found[key]?.libraries.contains(library.name) == false { found[key]?.libraries.append(library.name) }
                if let root = summary.location.root ?? summary.location.addresses?.first, found[key]?.roots.contains(root) == false {
                    found[key]?.roots.append(root)
                }
                if summary.location.addOnly != true { found[key]?.allAddOnly = false }
                // A drive counts as here when any of its folders is.
                if summary.online { found[key]?.summary.online = true }
            }
        }
        return order.compactMap { found[$0] }
    }

    private static func base(_ mac: VaultThisMac, _ libraries: [VaultLibrarySummary]) -> Place {
        var drives: [Drive] = []
        for group in grouped(libraries, where: { $0.location.role == .master && $0.location.kind == .volume }) {
            let summary = group.summary
            let state: State = switch mac.role {
            case .travelMac(let base, _): summary.online ? .here : .away("at \(LibraryWords.spoken(base, kind: .base))")
            default: summary.online ? .here : .off("switched off")
            }
            drives.append(Drive(id: "master-" + summary.location.name, name: summary.location.name, path: group.path,
                                holds: (group.allAddOnly ? "Master archive (add-only) for " : "Originals for ") + Self.names(group.libraries), state: state))
        }
        if !mac.role.isTravelMac {
            // The catalogues live where the library folders are; on a travel Mac those are the mirror's copies.
            var order: [String] = [], byDrive: [String: (path: String, online: Bool, names: [String])] = [:]
            for library in libraries {
                guard let catalogue = library.catalogue else { continue }
                let key = catalogue.drive ?? catalogue.path
                if byDrive[key] == nil { order.append(key); byDrive[key] = (catalogue.path, catalogue.online, []) }
                byDrive[key]?.names.append(library.name)
            }
            for key in order {
                guard let item = byDrive[key] else { continue }
                drives.append(Drive(id: "catalogue-" + key, name: key, path: item.names.count == 1 ? item.path : nil,
                                    holds: "Catalogue for " + Self.names(item.names), state: item.online ? .here : .off("switched off")))
            }
        }
        if mac.role.isHomeBase {
            drives.append(Drive(id: "state", name: mac.stateFolder.flatMap { VaultStorageMap.volume(of: $0) } ?? "This Mac's disk",
                                path: mac.stateFolder ?? "Application Support/FindGood/HomeBase",
                                holds: "Base state: trips arriving, exports, the backup's log", state: .here))
        }

        var notes: [Note] = []
        if mac.role.isHomeBase, mac.tripsGoTo == nil {
            notes.append(Note(text: "Trips have nowhere to go yet: choose the RAID's RawFootage folder in Settings › Home base.", caution: true))
        }
        let off = drives.filter { if case .off = $0.state { true } else { false } }.map(\.name)
        if !off.isEmpty {
            notes.append(Note(text: Set(off).sorted().joined(separator: " and ") + (Set(off).count == 1 ? " is" : " are")
                              + " switched off. Search still works; originals open when it's back.", caution: true))
        }

        let subtitle: String = switch mac.role {
        case .homeBase(let running): running ? "This Mac · answering" : "This Mac · stopped"
        case .travelMac(let base, let reachable): base + (reachable ? " · reachable" : " · out of reach right now")
        case .standalone: "No home base yet"
        }
        return Place(kind: .homeBase, title: mac.role == .standalone ? "This Mac" : "Home base", subtitle: subtitle, holds: VaultWhereWords.baseHolds, drives: drives,
                     isThisMac: !mac.role.isTravelMac, isSetUp: !(mac.role == .standalone), notes: notes)
    }

    private static func mirror(_ mac: VaultThisMac, _ libraries: [VaultLibrarySummary]) -> Place {
        var drives: [Drive] = []
        for group in grouped(libraries, where: { $0.location.role == .mirror }) {
            let summary = group.summary
            let state: State = summary.online ? .here : (mac.role.isHomeBase ? .away("with your travel Mac") : .off("not plugged in"))
            let bytes = libraries.flatMap(\.locations).filter { $0.location.role == .mirror && $0.location.name == summary.location.name }
                .reduce(Int64(0)) { sum, location in if case .bytes(let b) = location.holds { sum + b } else { sum } }
            let size = bytes > 0 ? LibraryWords.size(bytes) + " of clips" : "no clips yet"
            drives.append(Drive(id: "mirror-" + summary.location.name, name: summary.location.name, path: group.path,
                                holds: "Catalogue copy and \(size), for " + Self.names(group.libraries), state: state))
        }
        let pending = libraries.reduce(0) { $0 + $1.pendingSync }
        let only = libraries.reduce(0) { $0 + $1.onlyOnMirror }
        let driveName = drives.first?.name ?? "the travel drive"
        var notes: [Note] = []
        if pending > 0 {
            notes.append(Note(text: "\(LibraryWords.count(pending)) \(pending == 1 ? "change" : "changes") on \(driveName) waiting to sync to \(mac.role.baseWords).",
                              caution: false))
        }
        if only > 0 {
            notes.append(Note(text: "\(LibraryWords.count(only)) \(only == 1 ? "clip is" : "clips are") only on \(driveName): not on \(mac.role.baseWords) or Google Drive yet.",
                              caution: true))
        }
        if pending == 0, only == 0, mac.role.isTravelMac, drives.contains(where: { $0.state == .here }) {
            notes.append(Note(text: "Everything changed here is safe on \(mac.role.baseWords).", caution: false))
        }
        var driveNames: [String] = []
        for drive in drives where !driveNames.contains(drive.name) { driveNames.append(drive.name) }
        let subtitle: String = if !drives.isEmpty { Self.names(driveNames) }
            else if mac.role.isHomeBase { mac.pairedMacs.isEmpty ? "No travel Mac paired yet" : "Paired: " + Self.names(mac.pairedMacs) }
            else { "None yet" }
        return Place(kind: .travelMirror, title: "Travel mirror", subtitle: subtitle, holds: VaultWhereWords.mirrorHolds, drives: drives,
                     isThisMac: mac.role.isTravelMac || (!mac.role.isHomeBase && drives.contains { $0.state == .here }),
                     isSetUp: !drives.isEmpty, notes: notes)
    }

    private static func backup(_ mac: VaultThisMac, _ libraries: [VaultLibrarySummary]) -> Place {
        var drives: [Drive] = []
        for group in grouped(libraries, where: { $0.location.kind == .googleDrive }) {
            let summary = group.summary, names = group.libraries
            let holds: String = switch summary.holds {
            case .notSetUp: "Asked for by " + Self.names(names) + ", not set up yet"
            case .backup(let done, let total) where total > 0: "\(LibraryWords.size(done)) of \(LibraryWords.size(total)) of " + Self.names(names)
            default: "Footage of " + Self.names(names)
            }
            drives.append(Drive(id: "drive-" + summary.location.name, name: summary.location.name, path: group.path, holds: holds,
                                state: summary.holds == .notSetUp ? .notSetUp : .away("in the cloud")))
        }
        var subtitle = "Not set up"
        var notes: [Note] = []
        if case .ready(let done, let total, let remote) = mac.backup {
            subtitle = total > 0 ? "\(LibraryWords.percent(Double(done) / Double(total))) of \(LibraryWords.size(total)) copied" : "Set up · first run to come"
            if drives.isEmpty, let remote {
                drives.append(Drive(id: "drive-remote", name: "Google Drive", path: remote, holds: "Footage of the master archive", state: .away("in the cloud")))
            }
        } else if !mac.role.isHomeBase {
            notes.append(Note(text: "The backup runs on the home base" + (mac.role.isTravelMac ? ", not on this Mac." : ", once there is one."), caution: false))
        }
        let missing = libraries.filter { $0.kind == .ownFootage && !$0.locations.contains { $0.location.kind == .googleDrive } }.map(\.name)
        if case .ready = mac.backup, !missing.isEmpty {
            notes.append(Note(text: Self.names(missing) + (missing.count == 1 ? " isn't" : " aren't") + " in the backup.", caution: true))
        }
        let ready = if case .ready = mac.backup { true } else { false }
        return Place(kind: .driveBackup, title: "Drive backup", subtitle: subtitle, holds: VaultWhereWords.driveHolds, drives: drives,
                     isThisMac: false, isSetUp: ready || drives.contains { $0.state != .notSetUp }, notes: notes)
    }

    private static func steps(_ mac: VaultThisMac, _ libraries: [VaultLibrarySummary]) -> [Step] {
        var steps: [Step] = []
        let base = VaultSettingsTab.base, backupTab = VaultSettingsTab.backup
        switch mac.role {
        case .homeBase:
            steps.append(Step(id: "role", title: "This Mac is the home base", detail: "It keeps the RAID and every catalogue, and stays on.", state: .done))
            steps.append(mac.tripsGoTo.map {
                Step(id: "trips", title: "Trips are filed into the master archive", detail: $0, state: .done)
            } ?? Step(id: "trips", title: "Choose where trips are filed", detail: "The RAID's RawFootage folder. Nothing in it is ever moved or deleted.",
                      state: .next, action: .settings(base), actionTitle: "Settings › Home base…"))
        case .travelMac(let name, _):
            steps.append(Step(id: "role", title: "Paired with \(LibraryWords.spoken(name, kind: .base))",
                              detail: "Trips you drop on Ingest go there; your changes sync there.", state: .done))
        case .standalone:
            steps.append(Step(id: "role", title: "Choose this Mac's part",
                              detail: "Keeps the RAID and stays on: make it the home base. Travels: pair it with the home base, over Tailscale.",
                              state: .next, action: .settings(base), actionTitle: "Settings › Home base…"))
        }

        let waiting = libraries.filter(\.needsSetUp)
        if let first = waiting.first {
            steps.append(Step(id: "libraries", title: waiting.count == 1 ? "Set up “\(first.name)” for the vault" : "Set up \(waiting.count) libraries for the vault",
                              detail: "Gives each a permanent ID and a list of its drives (vault-init). No footage is touched.",
                              state: .next, action: .setUp(first.id), actionTitle: "Set Up “\(first.name)”…"))
        } else if !libraries.isEmpty {
            steps.append(Step(id: "libraries", title: "Every library is set up for the vault",
                              detail: "Each has a permanent ID and knows its drives.", state: .done))
        }

        let mirrors = libraries.flatMap(\.locations).filter { $0.location.role == .mirror }
        switch mac.role {
        case .homeBase:
            steps.append(mac.pairedMacs.isEmpty
                ? Step(id: "pair", title: "Pair your travel Mac", detail: "Settings › Home base › Add a device, with Tailscale on both Macs. Optional.",
                       state: .optional, action: .settings(base), actionTitle: "Add a Device…")
                : Step(id: "pair", title: "Travel Mac paired", detail: Self.names(mac.pairedMacs), state: .done))
        case .travelMac:
            if let here = mirrors.first(where: \.online) {
                steps.append(Step(id: "mirror", title: "\(here.location.name) is plugged in",
                                  detail: "Your travel mirror: the catalogue and the clips you carry.", state: .done))
            } else if let away = mirrors.first {
                steps.append(Step(id: "mirror", title: "Plug in \(away.location.name)",
                                  detail: "Your travel mirror. Search works without it; clips you carry open from it.", state: .next))
            } else {
                steps.append(Step(id: "mirror", title: "No travel mirror yet",
                                  detail: "A travel drive holds a copy of the catalogue and the clips you choose to carry. Optional.", state: .optional))
            }
            let pending = libraries.reduce(0) { $0 + $1.pendingSync }
            steps.append(pending == 0
                ? Step(id: "sync", title: "Changes synced", detail: "Ratings, tags and reviews made here are on \(mac.role.baseWords).", state: .done)
                : Step(id: "sync", title: "\(LibraryWords.count(pending)) \(pending == 1 ? "change" : "changes") waiting to sync",
                       detail: "They go to \(mac.role.baseWords) the next time it can be reached. Nothing is lost meanwhile.", state: .next))
        case .standalone:
            break
        }

        switch (mac.role, mac.backup) {
        case (_, .ready(_, _, let remote)):
            steps.append(Step(id: "backup", title: "Backing up to Google Drive", detail: remote ?? "Footage only, upload only.", state: .done,
                              action: .settings(backupTab), actionTitle: "Backup…"))
        case (.homeBase, .notSetUp):
            steps.append(Step(id: "backup", title: "Back up to Google Drive", detail: "A plain copy of RawFootage, a little each night. Optional.",
                              state: .optional, action: .settings(backupTab), actionTitle: "Settings › Backup…"))
        case (_, .notSetUp):
            steps.append(Step(id: "backup", title: "Google Drive backup", detail: "Set up on the home base. Optional.", state: .later))
        }
        return steps
    }

    /// The volume a path is on, by its /Volumes/ name.
    static func volume(of path: String) -> String? {
        let parts = URL(fileURLWithPath: path).pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return nil }
        return parts[2]
    }
}

/// A library's four parts, as its row shows them when opened: the footage, the catalogue, the travel mirror and the Drive backup.
struct VaultLibraryPart: Identifiable, Equatable {
    enum Kind: String { case footage, catalogue, mirror, backup }
    enum Health: Equatable {
        /// There and fine.
        case good
        /// Somewhere else, as it should be.
        case away
        /// Needs a look: switched off, an only copy, not backed up.
        case caution
        /// Nothing there (no mirror, no backup).
        case none
    }
    struct Badge: Equatable, Hashable {
        var text: String
        var caution: Bool
    }

    var kind: Kind
    /// "Footage", "Catalogue", "Travel mirror", "Drive backup".
    var title: String
    /// "master · add-only", ".findgood", "cached subset", "footage only".
    var role: String
    /// The drive's name, or what's there instead ("None").
    var place: String
    var status: String
    var path: String?
    var health: Health
    /// How far a backup has got.
    var share: Double? = nil
    var badges: [Badge] = []
    var id: String { kind.rawValue }

    var symbol: String {
        switch kind {
        case .footage: "film.stack"
        case .catalogue: "books.vertical"
        case .mirror: "externaldrive"
        case .backup: "icloud"
        }
    }

    /// The row read aloud.
    var spoken: String {
        ([title + ", " + role, place, status] + badges.map(\.text)).joined(separator: ". ")
    }

    /// A library's state in a few words, for its row: the first thing that needs a look, else changes waiting, else fine.
    static func status(of library: VaultLibrarySummary, role: VaultMacRole) -> (text: String, health: Health) {
        if library.kind == .publicDomain {
            return library.master?.online == false ? ("Can't be reached", .caution) : ("On " + (library.master?.location.name ?? "the warehouse"), .away)
        }
        if library.needsSetUp { return ("Not set up for the vault", .caution) }
        let parts = parts(of: library, role: role)
        if let part = parts.first(where: { $0.health == .caution }) {
            switch part.kind {
            case .footage:
                guard let master = library.master else { return ("No master yet", .caution) }
                switch master.location.kind {
                case .base: return ("Home base out of reach", .caution)
                case .remote: return ("Can't be reached", .caution)
                default: return ("\(master.location.name) is off", .caution)
                }
            case .catalogue: return ("Catalogue is off", .caution)
            case .mirror: return ("\(LibraryWords.count(library.onlyOnMirror)) only on \(part.place)", .caution)
            case .backup: return (part.place == "None" ? "Not backed up" : "Backup not set up", .caution)
            }
        }
        if library.pendingSync > 0 { return ("\(LibraryWords.count(library.pendingSync)) to sync", .away) }
        return ("All good", .good)
    }

    static func parts(of library: VaultLibrarySummary, role: VaultMacRole) -> [VaultLibraryPart] {
        if library.kind == .publicDomain {
            let warehouse = library.master
            return [VaultLibraryPart(kind: .footage, title: "Footage", role: "read only", place: warehouse?.location.name ?? "Warehouse",
                                     status: warehouse?.online == false ? "Can't be reached right now" : "Searched where it is, by the shot. Nothing is kept here.",
                                     path: warehouse?.location.addresses?.first, health: warehouse?.online == false ? .caution : .away)]
        }
        var parts = [footage(library, role)]
        if let catalogue = catalogue(library, role) { parts.append(catalogue) }
        parts.append(mirror(library, role))
        parts.append(backup(library))
        return parts
    }

    private static func footage(_ library: VaultLibrarySummary, _ role: VaultMacRole) -> VaultLibraryPart {
        let addOnly = library.master?.location.addOnly == true
        let roleWords = addOnly ? "master · add-only" : "master"
        guard let master = library.master else {
            return VaultLibraryPart(kind: .footage, title: "Footage", role: roleWords, place: "No master yet",
                                    status: "Set it up for the vault to say where the originals are.", health: .caution)
        }
        let size = library.total?.bytes.map { LibraryWords.size($0) + " · " } ?? ""
        let words = addOnly ? "every original, only ever added to" : "every original"
        if library.needsSetUp {
            return VaultLibraryPart(kind: .footage, title: "Footage", role: "not set up", place: master.location.name,
                                    status: "Not set up for the vault yet: no permanent ID or list of drives.",
                                    path: library.setUpMasterPath ?? master.location.root, health: .caution)
        }
        switch master.location.kind {
        case .base:
            return VaultLibraryPart(kind: .footage, title: "Footage", role: roleWords, place: master.location.name,
                                    status: master.online ? "On the home base · \(words)" : "On the home base, out of reach right now",
                                    path: master.location.addresses?.first, health: master.online ? .away : .caution)
        case .remote:
            return VaultLibraryPart(kind: .footage, title: "Footage", role: "read only", place: master.location.name,
                                    status: master.online ? "Searched where it is" : "Can't be reached right now",
                                    path: master.location.addresses?.first, health: master.online ? .away : .caution)
        default:
            if master.online {
                return VaultLibraryPart(kind: .footage, title: "Footage", role: roleWords, place: master.location.name,
                                        status: "Connected · \(size)\(words)", path: master.location.root, health: .good)
            }
            if role.isTravelMac {
                return VaultLibraryPart(kind: .footage, title: "Footage", role: roleWords, place: master.location.name,
                                        status: "At \(role.baseWords), not on this Mac · \(size)\(words)", path: master.location.root, health: .away)
            }
            return VaultLibraryPart(kind: .footage, title: "Footage", role: roleWords, place: master.location.name,
                                    status: "Switched off · search still works; originals open when it's back", path: master.location.root, health: .caution)
        }
    }

    private static func catalogue(_ library: VaultLibrarySummary, _ role: VaultMacRole) -> VaultLibraryPart? {
        guard let catalogue = library.catalogue else { return nil }
        let place = catalogue.drive ?? "This Mac"
        let onMirror = library.locations.contains { $0.location.role == .mirror && $0.location.root.map { catalogue.path.hasPrefix($0) } == true }
        let what = library.kind == .music ? "moods, tempo, where each track was used" : "ratings, tags, sheets, what to look for"
        let status: String
        if !catalogue.online, role.isTravelMac {
            return VaultLibraryPart(kind: .catalogue, title: "Catalogue", role: ".findgood", place: place,
                                    status: "At \(role.baseWords), not on this Mac · \(what)", path: catalogue.path, health: .away)
        }
        if !catalogue.online { status = "Switched off · \(what)" }
        else if role.isTravelMac || onMirror { status = "A copy · \(what) · changes sync to \(role.baseWords)" }
        else if role.isHomeBase { status = "The master catalogue · \(what)" }
        else { status = what.prefix(1).uppercased() + what.dropFirst() }
        return VaultLibraryPart(kind: .catalogue, title: "Catalogue", role: ".findgood", place: place, status: status,
                                path: catalogue.path, health: catalogue.online ? .good : .caution)
    }

    private static func mirror(_ library: VaultLibrarySummary, _ role: VaultMacRole) -> VaultLibraryPart {
        let mirrors = library.locations.filter { $0.location.role == .mirror }
        var badges: [Badge] = []
        if library.pendingSync > 0 {
            badges.append(Badge(text: "\(LibraryWords.count(library.pendingSync)) to sync", caution: false))
        }
        if library.onlyOnMirror > 0 {
            badges.append(Badge(text: "\(LibraryWords.count(library.onlyOnMirror)) only here", caution: true))
        }
        guard let mirror = mirrors.first(where: \.online) ?? mirrors.first else {
            return VaultLibraryPart(kind: .mirror, title: "Travel mirror", role: "cached subset", place: "None",
                                    status: library.kind == .ownFootage ? "No travel drive carries it. Search and clips come from \(role.baseWords)."
                                                                         : "No travel drive carries it.",
                                    health: .none, badges: badges)
        }
        let size: String = if case .bytes(let bytes) = mirror.holds, bytes > 0 { LibraryWords.size(bytes) + " of kept clips" } else { "No clips yet" }
        let more = mirrors.count > 1 ? " · and \(mirrors.count - 1) more" : ""
        let status: String
        let health: Health
        if mirror.online { status = "Plugged in · \(size) + the catalogue\(more)"; health = .good }
        else if role.isHomeBase { status = "With your travel Mac · \(size)\(more)"; health = .away }
        else { status = "Not plugged in · \(size)\(more)"; health = .away }
        return VaultLibraryPart(kind: .mirror, title: "Travel mirror", role: "cached subset", place: mirror.location.name, status: status,
                                path: mirror.location.root, health: library.onlyOnMirror > 0 ? .caution : health, badges: badges)
    }

    private static func backup(_ library: VaultLibrarySummary) -> VaultLibraryPart {
        guard let drive = library.locations.first(where: { $0.location.kind == .googleDrive }) else {
            return VaultLibraryPart(kind: .backup, title: "Drive backup", role: "footage only", place: "None",
                                    status: library.kind == .ownFootage ? "Not backed up off-site." : "Not in the Drive backup.",
                                    health: library.kind == .ownFootage ? .caution : .none)
        }
        switch drive.holds {
        case .notSetUp:
            return VaultLibraryPart(kind: .backup, title: "Drive backup", role: "footage only", place: drive.location.name,
                                    status: "Asked for, not set up yet (Settings › Backup, on the home base)", path: drive.location.root, health: .caution)
        case .backup(let done, let total) where total > 0:
            let share = min(1, Double(done) / Double(total))
            return VaultLibraryPart(kind: .backup, title: "Drive backup", role: "footage only", place: drive.location.name,
                                    status: share >= 1 ? "All \(LibraryWords.size(total)) copied" : "\(LibraryWords.percent(share)) · \(LibraryWords.size(done)) of \(LibraryWords.size(total)) copied",
                                    path: drive.location.root, health: share >= 1 ? .good : .away, share: share)
        default:
            return VaultLibraryPart(kind: .backup, title: "Drive backup", role: "footage only", place: drive.location.name,
                                    status: "Set up · copies start on the next run", path: drive.location.root, health: .away)
        }
    }
}
