import Darwin
import Foundation
import os
import SystemConfiguration

nonisolated enum NetworkReader {
    static func reading() -> NetworkReading? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(addresses) }
        let primary = PrimaryInterface.current()
        var counters = ByteCounters()
        var interfaces: [String: ByteCounters] = [:]
        var found = false
        var local: String?
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let entry = current.pointee
            pointer = entry.ifa_next
            guard let address = entry.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            // Names are compared as C strings: most of the dozens of entries are other interfaces'
            // addresses, and making a Swift string of each took longer than the rest of the loop.
            if family == AF_LINK, strncmp(entry.ifa_name, "en", 2) == 0 {
                // The link address carries the interface's index. `if_nametoindex` opened a socket
                // to ask for it again, which took most of each reading's time.
                let index = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee.sdl_index }
                if let bytes = interfaceBytes(index: index) {
                    interfaces[String(cString: entry.ifa_name)] = bytes
                    counters.read = NetworkReading.add(counters.read, bytes.read)
                    counters.written = NetworkReading.add(counters.written, bytes.written)
                    found = true
                }
            } else if family == AF_INET || family == AF_INET6, entry.ifa_flags & UInt32(IFF_UP) != 0,
                      let primary, primary.withCString({ strcmp($0, entry.ifa_name) == 0 }) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    if local == nil || family == AF_INET { local = String(cString: host) }
                }
            }
        }
        guard found else { return nil }
        return NetworkReading(counters: counters, interface: primary, localAddress: local, interfaceCounters: interfaces)
    }

    private static func interfaceBytes(index: UInt16) -> ByteCounters? {
        guard index > 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
        var data = ifmibdata()
        var size = MemoryLayout<ifmibdata>.size
        // getifaddrs' if_data byte fields are 32-bit; use the SDK's 64-bit counters
        // so sustained transfers do not wrap every few gigabytes.
        guard sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0 else { return nil }
        return ByteCounters(read: data.ifmd_data.ifi_ibytes, written: data.ifmd_data.ifi_obytes)
    }
}

/// The interface macOS sends traffic through, as configd reports it. Network readings run each
/// second, all day, and asking configd on each one woke it every second for an answer that only
/// changes with the network. It's asked again when configd says the answer changed, and at least
/// every `maximumAge` in case a change notice is missed.
nonisolated enum PrimaryInterface {
    static let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
    static let maximumAge: Duration = .seconds(60)

    struct Cache: Equatable, Sendable {
        var value: String?
        var date: ContinuousClock.Instant?
        /// Counts change notices, so an answer read while one arrived is not kept.
        var changes = 0
    }

    private static let cache = OSAllocatedUnfairLock(initialState: Cache())

    /// Only receives configd's change notices; readings ask through the shared session, as before.
    /// nil where notices can't be had: then every reading asks.
    nonisolated(unsafe) private static let watch: SCDynamicStore? = {
        let store = SCDynamicStoreCreate(nil, "CachePop network readings" as CFString, { _, _, _ in
            PrimaryInterface.changed()
        }, nil)
        guard let store, SCDynamicStoreSetNotificationKeys(store, keys as CFArray, nil),
              SCDynamicStoreSetDispatchQueue(store, DispatchQueue(label: "com.piggylabs.CachePop.network-changes")) else {
            return nil
        }
        return store
    }()

    static func current(at now: ContinuousClock.Instant = .now) -> String? {
        guard watch != nil else { return read() }
        let cached = cache.withLock { $0 }
        if isFresh(cached, at: now) { return cached.value }
        let value = read()
        cache.withLock { cache in
            if cache.changes == cached.changes { cache = Cache(value: value, date: now, changes: cached.changes) }
        }
        return value
    }

    /// Whether `cache` can answer without asking configd.
    static func isFresh(_ cache: Cache, at now: ContinuousClock.Instant) -> Bool {
        guard let date = cache.date else { return false }
        let age = date.duration(to: now)
        return age >= .zero && age < maximumAge
    }

    static func changed() {
        cache.withLock { $0.date = nil; $0.changes &+= 1 }
    }

    private static func read() -> String? {
        for key in keys {
            if let state = SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any],
               let interface = state["PrimaryInterface"] as? String { return interface }
        }
        return nil
    }
}
