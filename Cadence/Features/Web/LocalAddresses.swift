import Foundation
#if canImport(SystemConfiguration)
import SystemConfiguration
#endif

/// What this machine can be called from somewhere else.
enum LocalAddresses {
    struct Address: Identifiable, Equatable {
        var host: String
        var label: String
        var id: String { host }
    }

    /// Best first.
    static func all() -> [Address] {
        var found: [Address] = []
        var seen = Set<String>()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }

        var local: [Address] = []
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & 0x1 != 0, flags & 0x8 == 0 /* up, and not loopback */,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &name, socklen_t(name.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: name)
            guard seen.insert(host).inserted, !host.hasPrefix("169.254.") else { continue }
            // What a container runtime gives itself. OrbStack takes the
            // network's own `.0`, which nothing else can reach it by.
            let interface = String(cString: entry.pointee.ifa_name)
            if host.hasSuffix(".0") || ["docker", "br-", "veth"].contains(where: interface.hasPrefix) { continue }

            // 100.64.0.0/10 is the range Tailscale hands out. It is the one
            // address that is the same at home and away, so it goes first.
            let parts = host.split(separator: ".").compactMap { Int($0) }
            if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) {
                found.append(Address(host: host, label: "Tailscale — works away from home"))
            } else {
                local.append(Address(host: host, label: "This network"))
            }
        }
        #if canImport(SystemConfiguration)
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !local.isEmpty {
            found.append(Address(host: "\(name).local", label: "This network, by name"))
        }
        #endif
        return found + local
    }
}
