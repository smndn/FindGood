import Foundation
import Darwin

// Pairing goes only over Tailscale or on the base itself (docs/API.md, "Pairing"). The 6-digit code is short: whoever
// sees a pairing's proof can try every code offline in about two seconds (review round 4, C1). Tailscale's WireGuard
// link is encrypted and authenticated, so nothing in the path sees the proof; loopback never leaves the Mac. Both ends
// check: the base by the addresses the connection came from and arrived on (`VaultPairingChannel`), never a header; the
// Mac before it sends anything (`VaultPairingRoute`).

/// An IP address by its bytes (4 for IPv4, 16 for IPv6), never its text: `::ffff:a.b.c.d` (IPv4 carried in IPv6) is the
/// IPv4 address itself, a zone (`%utun4`) and brackets are dropped. Anything else (a name, junk) isn't one.
public struct VaultIPAddress: Hashable, Sendable, CustomStringConvertible {
    public let bytes: [UInt8]

    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        text = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            bytes = withUnsafeBytes(of: v4.s_addr) { Array($0) }
        } else if inet_pton(AF_INET6, text, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            guard b.count == 16 else { return nil }
            bytes = b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff ? Array(b[12..<16]) : b
        } else {
            return nil
        }
    }

    public var isIPv4: Bool { bytes.count == 4 }

    /// 127.0.0.0/8 or ::1.
    public var isLoopback: Bool {
        isIPv4 ? bytes[0] == 127 : bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1
    }

    /// Tailscale's ranges: 100.64.0.0/10 and fd7a:115c:a1e0::/48.
    public var isTailscale: Bool {
        isIPv4 ? bytes[0] == 100 && bytes[1] & 0xc0 == 0x40 : bytes.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
    }

    /// As text: dotted for IPv4, compressed for IPv6.
    public var description: String {
        var out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if isIPv4 {
            var v4 = in_addr()
            withUnsafeMutableBytes(of: &v4.s_addr) { $0.copyBytes(from: bytes) }
            inet_ntop(AF_INET, &v4, &out, socklen_t(out.count))
        } else {
            var v6 = in6_addr()
            withUnsafeMutableBytes(of: &v6) { $0.copyBytes(from: bytes) }
            inet_ntop(AF_INET6, &v6, &out, socklen_t(out.count))
        }
        return String(cString: out)
    }
}

/// The base's half: which way a connection came, from the address it came from and the one it arrived on, as the
/// listener saw them (`HTTPRequest.remote`, `.local`). A pairing, and anything else that hands out or changes a pass, is
/// taken only over `loopback` or `tailscale`; everything else is refused with `refusal`.
///
/// - `loopback`: from 127.0.0.0/8 or ::1, arriving on a loopback address.
/// - `tailscale`: from Tailscale's ranges (100.64.0.0/10, fd7a:115c:a1e0::/48), arriving on one of this Mac's own
///   Tailscale addresses (read from its interfaces, `ownTailscaleAddresses`). A 100.x peer arriving on the LAN
///   interface isn't one; nor is a LAN peer whose header says 100.x (headers are never read).
///
/// Why the pair of addresses is enough: a TCP connection only opens when this Mac's answer reaches the peer, and the
/// answer to a Tailscale address goes into Tailscale's tunnel (its route for 100.64/10 and fd7a:115c:a1e0::/48), which a
/// stranger on the LAN posing as 100.x never sees.
public struct VaultPairingChannel: Sendable {
    public enum Kind: String, Sendable, Equatable { case loopback, tailscale, other }

    /// This Mac's own Tailscale addresses, read when a pairing arrives.
    public var ownTailscale: @Sendable () -> [String]
    /// The addresses a connection came from and arrived on. The base takes the listener's as they are; tests stand a
    /// LAN or Tailscale peer in here (they all run on 127.0.0.1).
    public var seen: @Sendable (_ remote: String?, _ local: String?) -> (remote: String?, local: String?)

    public init(ownTailscale: @escaping @Sendable () -> [String] = { VaultPairingChannel.ownTailscaleAddresses() },
                seen: @escaping @Sendable (_ remote: String?, _ local: String?) -> (remote: String?, local: String?) = { ($0, $1) }) {
        self.ownTailscale = ownTailscale; self.seen = seen
    }

    /// The real one: this Mac's interfaces, the listener's addresses.
    public static let system = VaultPairingChannel()

    /// Which way the connection came (`seen` first).
    public func kind(remote: String?, local: String?) -> Kind {
        let (remote, local) = seen(remote, local)
        return Self.kind(remote: remote, local: local, ownTailscale: ownTailscale())
    }

    /// Nil when a pairing may go ahead on this connection; the refusal otherwise.
    public func refusal(remote: String?, local: String?) -> VaultError? {
        kind(remote: remote, local: local) == .other ? Self.refusal : nil
    }

    /// The rule above, on addresses alone.
    public static func kind(remote: String?, local: String?, ownTailscale: [String]) -> Kind {
        guard let peer = remote.flatMap(VaultIPAddress.init), let arrived = local.flatMap(VaultIPAddress.init) else { return .other }
        if peer.isLoopback, arrived.isLoopback { return .loopback }
        if peer.isTailscale, arrived.isTailscale, ownTailscale.compactMap(VaultIPAddress.init).contains(arrived) { return .tailscale }
        return .other
    }

    /// What a pairing from anywhere else is told (FindGood's own words; the Mac shows its own, chosen by the code).
    public static let words = "Pair over Tailscale: open FindGood on this Mac with Tailscale on and use the Studio's Tailscale address."
    public static let refusal = VaultError(status: 403, code: "pair_over_tailscale", message: words)

    /// This Mac's addresses in Tailscale's ranges on a tunnel interface (`utun…`) that is up: where Tailscale puts them.
    /// Empty when Tailscale isn't running. (Another interface with a 100.64/10 address, a carrier's shared address
    /// space, doesn't count.)
    public static func ownTailscaleAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, entry.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: entry.ifa_name).hasPrefix("utun"),
                  [UInt8(AF_INET), UInt8(AF_INET6)].contains(address.pointee.sa_family) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0,
                  let ip = VaultIPAddress(String(cString: host)), ip.isTailscale, !out.contains(ip.description) else { continue }
            out.append(ip.description)
        }
        return out
    }
}

/// The Mac's half: where a pairing may be sent. Only to a Tailscale address (a `*.ts.net` name, or a 100.64.0.0/10 or
/// fd7a:115c:a1e0::/48 literal) that this Mac would reach through Tailscale, or to this Mac itself (`localhost`,
/// 127.0.0.0/8, ::1). Anything else is refused before a byte is sent (`target`).
///
/// A `*.ts.net` name is looked up first and the pairing goes to the Tailscale address it gives, so a DNS answer pointing
/// it somewhere else (hotel Wi-Fi with Tailscale off) is refused rather than followed. The route is checked the way the
/// kernel would send: a UDP socket connected toward the address (nothing is sent) must pick one of this Mac's own
/// Tailscale addresses as its source.
public struct VaultPairingRoute: Sendable {
    /// A name's addresses, numeric.
    public var resolve: @Sendable (String) -> [String]
    /// The address this Mac would send from toward `address`, or nil.
    public var source: @Sendable (_ address: String) -> String?
    /// This Mac's own Tailscale addresses.
    public var ownTailscale: @Sendable () -> [String]

    public init(resolve: @escaping @Sendable (String) -> [String] = { VaultPairingRoute.lookUp($0) },
                source: @escaping @Sendable (String) -> String? = { VaultPairingRoute.sourceAddress(toward: $0) },
                ownTailscale: @escaping @Sendable () -> [String] = { VaultPairingChannel.ownTailscaleAddresses() }) {
        self.resolve = resolve; self.source = source; self.ownTailscale = ownTailscale
    }

    public static let system = VaultPairingRoute()

    /// An example of the address to type, for placeholders and the words below.
    public static let exampleAddress = "simons-mac-studio.tail2b4c.ts.net"

    /// Whether `host` (a name or a literal) is the kind of address a pairing may go to, by its text alone: `*.ts.net`,
    /// a Tailscale literal, or this Mac. (`target` checks where it leads too.)
    public static func isPairable(host: String) -> Bool {
        let host = normalized(host)
        if host == "localhost" || host.hasSuffix(".ts.net") { return true }
        guard let ip = VaultIPAddress(host) else { return false }
        return ip.isLoopback || ip.isTailscale
    }

    /// The address to send the pairing to: `base` as it is for this Mac, or with its host set to the Tailscale address
    /// it leads to. Throws `pair_over_tailscale` in plain words otherwise; nothing has been sent.
    public func target(_ base: URL) throws -> URL {
        let host = Self.normalized(base.host ?? "")
        guard !host.isEmpty else { throw Self.refused("That address has no host name. Type the home base's Tailscale address, like \(Self.exampleAddress).") }
        if host == "localhost" || VaultIPAddress(host)?.isLoopback == true { return base }
        let address: VaultIPAddress
        if let literal = VaultIPAddress(host) {
            guard literal.isTailscale else { throw Self.notTailscale(host) }
            address = literal
        } else if host.hasSuffix(".ts.net") {
            guard let found = resolve(host).lazy.compactMap(VaultIPAddress.init).first(where: \.isTailscale) else {
                throw Self.refused("\(host) didn't lead to a Tailscale address, so FindGood sent it nothing. Turn on Tailscale on this Mac, then try again.")
            }
            address = found
        } else {
            throw Self.notTailscale(host)
        }
        let own = Set(ownTailscale().compactMap(VaultIPAddress.init))
        guard !own.isEmpty else {
            throw Self.refused("Turn on Tailscale on this Mac, then pair using the home base's Tailscale address. FindGood sent nothing.")
        }
        guard let from = source(address.description).flatMap(VaultIPAddress.init), own.contains(from) else {
            throw Self.refused("This Mac wouldn't reach \(host) through Tailscale, so FindGood sent it nothing. Check Tailscale is on and connected, then try again.")
        }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw Self.notTailscale(host) }
        components.percentEncodedHost = address.isIPv4 ? address.description : "[\(address.description)]"
        guard let url = components.url else { throw Self.notTailscale(host) }
        return url
    }

    static func notTailscale(_ host: String) -> VaultError {
        refused("Pair over Tailscale: with Tailscale on on both Macs, type the home base's Tailscale address (like \(exampleAddress)). "
            + "\(host) isn't one, so FindGood sent it nothing.")
    }

    static func refused(_ words: String) -> VaultError { VaultError(status: 400, code: "pair_over_tailscale", message: words) }

    /// Lowercased, without brackets or a trailing dot.
    static func normalized(_ host: String) -> String {
        var host = host.lowercased().trimmingCharacters(in: .whitespaces)
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// `getaddrinfo`, numeric answers only.
    public static func lookUp(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(list) }
        var out: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let address = pointer.pointee.ai_addr else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, pointer.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let found = String(cString: text)
            if !out.contains(found) { out.append(found) }
        }
        return out
    }

    /// The source address the kernel picks toward `address`: a UDP socket connected to it (no packet goes out), then
    /// `getsockname`.
    public static func sourceAddress(toward address: String) -> String? {
        guard let ip = VaultIPAddress(address) else { return nil }
        let family = ip.isIPv4 ? AF_INET : AF_INET6
        let fd = socket(family, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var storage = sockaddr_storage()
        let length: socklen_t
        if ip.isIPv4 {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = UInt16(9).bigEndian
            withUnsafeMutableBytes(of: &a.sin_addr.s_addr) { $0.copyBytes(from: ip.bytes) }
            withUnsafeMutableBytes(of: &storage) { $0.copyBytes(from: withUnsafeBytes(of: a) { Array($0) }) }
            length = socklen_t(MemoryLayout<sockaddr_in>.size)
        } else {
            var a = sockaddr_in6()
            a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            a.sin6_family = sa_family_t(AF_INET6)
            a.sin6_port = UInt16(9).bigEndian
            withUnsafeMutableBytes(of: &a.sin6_addr) { $0.copyBytes(from: ip.bytes) }
            withUnsafeMutableBytes(of: &storage) { $0.copyBytes(from: withUnsafeBytes(of: a) { Array($0) }) }
            length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        }
        let connected = withUnsafePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) } }
        guard connected == 0 else { return nil }
        var local = sockaddr_storage()
        var localLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
        guard withUnsafeMutablePointer(to: &local, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &localLength) } }) == 0 else {
            return nil
        }
        var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let named = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, localLength, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) }
        }
        return named == 0 ? VaultIPAddress(String(cString: text))?.description : nil
    }
}
