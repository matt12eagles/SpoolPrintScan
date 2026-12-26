import Foundation

/// A home network this device is on, with IPv4 addresses as numbers.
struct HomeNetwork: Equatable {
    var own: UInt32
    var mask: UInt32

    /// Private addresses only, so the app never knocks on machines outside the home.
    var isPrivate: Bool { own >> 24 == 10 || own >> 20 == 0xAC1 || own >> 16 == 0xC0A8 }

    /// Every other address, nearest block of 256 first. Of a very large network, only the 1,024 addresses around this device.
    var others: [UInt32] {
        let mask = self.mask | 0xFFFF_FC00, first = own & mask, last = first | ~mask
        guard isPrivate, last - first >= 3 else { return [] }
        let all = (first + 1..<last).filter { $0 != own }
        return all.filter { $0 >> 8 == own >> 8 } + all.filter { $0 >> 8 != own >> 8 }
    }

    static func text(_ address: UInt32) -> String { [24, 16, 8, 0].map { String(address >> $0 & 255) }.joined(separator: ".") }

    /// Wi-Fi and wired networks. Cellular and VPN don't broadcast, so they are left out.
    static func current() -> [HomeNetwork] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var networks: [HomeNetwork] = []
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0 }) {
            let flags = Int32(truncatingIfNeeded: entry.pointee.ifa_flags), needed = Int32(IFF_UP) | Int32(IFF_BROADCAST)
            guard flags & needed == needed, flags & Int32(IFF_LOOPBACK) == 0, let own = number(entry.pointee.ifa_addr), let mask = number(entry.pointee.ifa_netmask) else { continue }
            let network = HomeNetwork(own: own, mask: mask)
            if network.isPrivate, !networks.contains(network) { networks.append(network) }
        }
        return networks
    }

    private static func number(_ address: UnsafeMutablePointer<sockaddr>?) -> UInt32? {
        guard let address, address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
    }
}
