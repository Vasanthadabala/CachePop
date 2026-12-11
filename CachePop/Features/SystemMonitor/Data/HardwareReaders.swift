import Darwin
import Foundation
import IOKit
import DiskArbitration

nonisolated enum GPUReader {
    /// Driver statistics are optional and vary by GPU and macOS version.
    static func read() -> [GPUSample] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [GPUSample] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { continue }
            var identifier: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &identifier)
            let rawName = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            let name = rawName as? String ?? (rawName as? Data).flatMap { String(data: $0, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) } ?? "Graphics processor"
            result.append(GPUSample(id: String(identifier), name: name,
                                    utilization: GPUSample.percentage(statistics["Device Utilization %"] as? NSNumber ?? statistics["GPU Activity(%)"] as? NSNumber),
                                    renderer: GPUSample.percentage(statistics["Renderer Utilization %"] as? NSNumber),
                                    tiler: GPUSample.percentage(statistics["Tiler Utilization %"] as? NSNumber),
                                    memoryBytes: (statistics["In use system memory"] as? NSNumber).flatMap { $0.int64Value >= 0 ? $0.int64Value : nil }))
        }
        return result.sorted { $0.id < $1.id }
    }
}


extension CPUCoreTopology {
    static func read() -> [Int: CPUCoreKind] {
        let parent = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard parent != 0 else { return [:] }
        defer { IOObjectRelease(parent) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(parent, "IODeviceTree", &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var kinds: [Int: CPUCoreKind] = [:]
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard let index = IORegistryEntryCreateCFProperty(child, "logical-cpu-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber,
                  let data = IORegistryEntryCreateCFProperty(child, "cluster-type" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data,
                  let letter = data.first else { continue }
            if letter == 69 { kinds[index.intValue] = .efficiency }
            if letter == 80 { kinds[index.intValue] = .performance }
        }
        return kinds
    }

}

nonisolated enum MonitorEnvironmentReader {
    /// Without volumes, `hasLoaded` stays false: they haven't been read.
    static func read(includesVolumes: Bool = true) -> MonitorEnvironment {
        MonitorEnvironment(volumes: includesVolumes ? volumes() : [], hasLoaded: includesVolumes,
                           hardware: DriveHardwareReader.read())
    }

    /// MNT_NOWAIT uses cached mount information: external drives never block live sampling.
    static func volumes() -> [MountedVolume] {
        let session = DASessionCreate(kCFAllocatorDefault)
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var entries = Array<Darwin.statfs>(repeating: Darwin.statfs(), count: min(Int(count) + 8, 512))
        let bytes = Int32(entries.count * MemoryLayout<statfs>.stride)
        let actual = entries.withUnsafeMutableBufferPointer { getfsstat($0.baseAddress, bytes, MNT_NOWAIT) }
        guard actual > 0 else { return [] }
        let mounted = entries.prefix(min(Int(actual), entries.count))
        let byMountPoint: [String: Darwin.statfs] = Dictionary(mounted.map { (mountPoint($0), $0) }, uniquingKeysWith: { first, _ in first })
        let mountPoints = Set(byMountPoint.keys)
        return mounted.compactMap { entry in
            var entry = entry
            let path = mountPoint(entry)
            guard entry.f_flags & UInt32(MNT_LOCAL) != 0, path == "/" || path.hasPrefix("/Volumes/"),
                  entry.f_flags & UInt32(MNT_DONTBROWSE) == 0 || path == "/" else { return nil }
            let format = withUnsafePointer(to: &entry.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSNAMELEN)) { String(cString: $0) } }
            let block = UInt64(entry.f_bsize)
            func capacity(_ blocks: UInt64) -> Int64 {
                let value = blocks.multipliedReportingOverflow(by: block)
                return value.overflow || value.partialValue > UInt64(Int64.max) ? Int64.max : Int64(value.partialValue)
            }
            // The startup disk keeps "/" as its id and for its capacity; whether it is writable,
            // its BSD name and its encryption are the data volume's (see `detailsMountPoint`).
            let detailsPath = detailsMountPoint(for: path, mounted: mountPoints)
            var details = byMountPoint[detailsPath] ?? entry
            var driverID: String?
            var encrypted: Bool?
            if let session, let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, URL(fileURLWithPath: detailsPath) as CFURL) {
                let description = DADiskCopyDescription(disk) as? [String: Any]
                encrypted = description?[kDADiskDescriptionMediaEncryptedKey as String] as? Bool
                var service = DADiskCopyIOMedia(disk)
                var visited = 0
                while service != 0, visited < 32 {
                    if IOObjectConformsTo(service, "IOBlockStorageDriver") != 0 {
                        var identifier: UInt64 = 0
                        IORegistryEntryGetRegistryEntryID(service, &identifier)
                        driverID = String(identifier)
                        IOObjectRelease(service)
                        break
                    }
                    var parent: io_registry_entry_t = 0
                    let status = IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent)
                    IOObjectRelease(service)
                    guard status == KERN_SUCCESS else { break }
                    service = parent
                    visited += 1
                    if visited == 32 { IOObjectRelease(service) }
                }
            }
            let device = withUnsafePointer(to: &details.f_mntfromname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
            let importantUsage = (try? URL(fileURLWithPath: path, isDirectory: true)
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            return MountedVolume(id: path, name: path == "/" ? "Startup disk" : URL(fileURLWithPath: path).lastPathComponent,
                                 format: format.uppercased(), total: capacity(entry.f_blocks),
                                 available: freeSpace(importantUsage: importantUsage, fileSystem: capacity(entry.f_bavail)),
                                 isReadOnly: details.f_flags & UInt32(MNT_RDONLY) != 0, bsdName: device.hasPrefix("/dev/") ? String(device.dropFirst(5)) : nil,
                                 driverID: driverID, isEncrypted: encrypted)
        }.sorted { $0.id < $1.id }
    }

    /// Since macOS 11 "/" is a sealed, read-only snapshot of the system. What the user reads and
    /// writes is the data volume mounted beside it.
    static let dataVolumePath = "/System/Volumes/Data"

    /// The mount whose flags, device and disk description describe the volume at `path`: the
    /// data volume for the startup disk when it is mounted, otherwise the volume itself.
    static func detailsMountPoint(for path: String, mounted: Set<String>) -> String {
        path == "/" && mounted.contains(dataVolumePath) ? dataVolumePath : path
    }

    /// Free space as Finder and the rest of CachePop show it: the important-usage figure, which
    /// counts purgeable space as free. Volumes that don't report one (nil or zero, as on
    /// non-APFS and read-only volumes) use the file system's own count.
    static func freeSpace(importantUsage: Int64?, fileSystem: Int64) -> Int64 {
        guard let importantUsage, importantUsage > 0 else { return fileSystem }
        return importantUsage
    }

    private static func mountPoint(_ entry: Darwin.statfs) -> String {
        var entry = entry
        return withUnsafePointer(to: &entry.f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
    }
}
