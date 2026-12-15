import Darwin
import DiskArbitration
import Foundation
import IOKit

enum DriveScanner {
    private struct DiskList: Decodable {
        let disks: [Disk]

        enum CodingKeys: String, CodingKey { case disks = "AllDisksAndPartitions" }
    }

    private struct Disk: Decodable {
        let id: String
        let name: String?
        let partitions: [Disk]?
        let diskUUID: String?
        let volumeUUID: String?

        enum CodingKeys: String, CodingKey {
            case id = "DeviceIdentifier"
            case name = "VolumeName"
            case partitions = "Partitions"
            case diskUUID = "DiskUUID"
            case volumeUUID = "VolumeUUID"
        }

        var devices: [Disk] { [self] + (partitions ?? []).flatMap(\.devices) }

        var preferenceUUID: UUID? {
            let devices = devices
            // Partition identifiers are available even when the filesystem is unmounted.
            return devices.lazy.compactMap { $0.diskUUID.flatMap(UUID.init(uuidString:)) }.first
                ?? devices.lazy.compactMap { $0.volumeUUID.flatMap(UUID.init(uuidString:)) }.first
        }
    }

    private struct APFSList: Decodable {
        let containers: [Container]

        enum CodingKeys: String, CodingKey { case containers = "Containers" }
    }

    private struct Container: Decodable {
        let id: String
        let total: UInt64
        let free: UInt64
        let stores: [Disk]
        let volumes: [Volume]

        enum CodingKeys: String, CodingKey {
            case id = "ContainerReference"
            case total = "CapacityCeiling"
            case free = "CapacityFree"
            case stores = "PhysicalStores"
            case volumes = "Volumes"
        }
    }

    private struct Volume: Decodable {
        let id: String
        let name: String?
        let roles: [String]

        enum CodingKeys: String, CodingKey {
            case id = "DeviceIdentifier"
            case name = "Name"
            case roles = "Roles"
        }

        var isUserStorage: Bool {
            roles.isEmpty || roles.contains("System") || roles.contains("Data") || roles.contains("Backup")
        }
    }

    private struct Mount {
        let device: String
        let path: String
        let space: DriveSpace

        func belongs(to id: String) -> Bool {
            // A sealed boot snapshot adds an extra slice to the volume's BSD identifier.
            device == id || device.hasPrefix(id + "s")
        }
    }

    private enum ScanError: Error {
        case diskUtilityFailed
        case mountTableUnavailable
    }

    static func scan() throws -> [Drive] {
        let physical = try readPlist(DiskList.self, arguments: ["list", "-plist", "physical"]).disks
        let containers = try readPlist(APFSList.self, arguments: ["apfs", "list", "-plist"]).containers
        let mounts = try mountedFilesystems()
        let session = DASessionCreate(kCFAllocatorDefault)
        let candidates = physical.map { (disk: $0, uuid: $0.preferenceUUID) }
        let uuidCounts = Dictionary(candidates.compactMap(\.uuid).map { ($0, 1) }, uniquingKeysWith: +)

        return candidates.map { disk, uuid in
            let devices = disk.devices
            let identifiers = Set(devices.map(\.id))
            let pools = containers.filter { pool in pool.stores.contains { identifiers.contains($0.id) } }
            let volumes = pools.flatMap(\.volumes)
            let bootVolume = volumes.first { volume in
                mounts.contains { $0.path == "/" && $0.belongs(to: volume.id) }
            }
            let mountedVolumes = volumes.filter { volume in
                volume.isUserStorage && mounts.contains { $0.belongs(to: volume.id) }
            }
            let directMounts = devices.compactMap { device in
                mounts.first { $0.device == device.id }.map { (device, $0) }
            }
            let relevantPools = pools.filter { pool in
                pool.volumes.contains { volume in mountedVolumes.contains { $0.id == volume.id } }
            }
            // Every mounted APFS container contributes its space once, regardless of volume count.
            let apfsStorage = relevantPools.map { pool in
                StoragePool(id: .apfs(pool.id), space: DriveSpace(total: pool.total, free: pool.free))
            }
            let directStorage = directMounts.map { _, mount in
                StoragePool(id: .filesystem(mount.device), space: mount.space)
            }
            let reference = session.flatMap { DADiskCreateFromBSDName(kCFAllocatorDefault, $0, "/dev/\(disk.id)") }
            let description = reference.flatMap { DADiskCopyDescription($0) } as? [String: Any] ?? [:]
            let preferenceID: Drive.PreferenceID?
            if let uuid, uuidCounts[uuid] == 1 {
                preferenceID = .uuid(uuid)
            } else {
                preferenceID = reference.flatMap(attachmentID).map(Drive.PreferenceID.attachment)
            }
            let isStartup = bootVolume != nil || directMounts.contains { $0.1.path == "/" }
            let mountedName = directMounts.first.flatMap { device, mount in
                device.name ?? URL(fileURLWithPath: mount.path).lastPathComponent
            }
            let mediaName = description[kDADiskDescriptionMediaNameKey as String] as? String
            let name = bootVolume?.name ?? mountedName ?? mountedVolumes.first?.name
                ?? devices.compactMap(\.name).first ?? mediaName ?? disk.id
            let isInternal = description[kDADiskDescriptionDeviceInternalKey as String] as? Bool
            let location: DriveLocation = switch isInternal {
            case true?: .internalDrive
            case false?: .externalDrive
            case nil: isStartup ? .internalDrive : .unknown
            }

            return Drive(
                id: disk.id,
                preferenceID: preferenceID,
                name: name,
                location: location,
                pools: apfsStorage + directStorage,
                isStartup: isStartup,
                sharesAPFSSpace: relevantPools.contains { $0.stores.count > 1 }
            )
        }.sorted { first, second in
            if first.isStartup != second.isStartup { return first.isStartup }
            if (first.location == .internalDrive) != (second.location == .internalDrive) {
                return first.location == .internalDrive
            }
            let order = first.name.localizedStandardCompare(second.name)
            return order == .orderedSame ? first.id < second.id : order == .orderedAscending
        }
    }

    private static func attachmentID(for disk: DADisk) -> UInt64? {
        let media = DADiskCopyIOMedia(disk)
        guard media != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(media) }

        // The registry entry identifies this attachment even if macOS reuses the disk number later.
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS else { return nil }
        return id
    }

    private static func readPlist<Output: Decodable>(_ type: Output.Type, arguments: [String]) throws -> Output {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()

        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: timeout)
        defer { timeout.cancel() }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ScanError.diskUtilityFailed }
        return try PropertyListDecoder().decode(type, from: data)
    }

    private static func mountedFilesystems() throws -> [Mount] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count >= 0 else { throw ScanError.mountTableUnavailable }
        var stats = Array(repeating: statfs(), count: Int(count) + 16)
        let received = stats.withUnsafeMutableBufferPointer { buffer in
            getfsstat(buffer.baseAddress, Int32(buffer.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        guard received >= 0 else { throw ScanError.mountTableUnavailable }

        return stats.prefix(Int(received)).compactMap { entry in
            let source = string(from: entry.f_mntfromname)
            guard source.hasPrefix("/dev/disk") else { return nil }
            let bytesPerBlock = UInt64(entry.f_bsize)
            return Mount(
                device: String(source.dropFirst("/dev/".count)),
                path: string(from: entry.f_mntonname),
                space: DriveSpace(total: entry.f_blocks * bytesPerBlock, free: entry.f_bavail * bytesPerBlock)
            )
        }
    }

    private static func string<T>(from value: T) -> String {
        withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
