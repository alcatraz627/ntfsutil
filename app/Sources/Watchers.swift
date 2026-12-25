// Watchers.swift
// The app's two sources of outside events: macOS telling it that a disk came
// or went, and macOS telling it that the Mac is about to sleep or has woken.
//
// Neither decides anything. They turn system callbacks into plain calls on the
// Coordinator, so the same decisions run whether an event came from a real USB
// port or from a test script.

import AppKit
import DiskArbitration
import IOKit
import IOKit.pwr_mgt

/// Reports NTFS volumes appearing, disappearing and changing where they are mounted.
final class DiskWatcher {
    var onAppear: (VolumeFacts, _ atLaunch: Bool) -> Void = { _, _ in }
    var onDisappear: (String) -> Void = { _ in }
    /// A plugged-in volume has been announced and is settling. `onAppear` follows.
    var onSeen: (VolumeFacts) -> Void = { _ in }
    /// The announced volume was gone, or no longer NTFS, once it settled. Nothing else follows.
    var onSeenGone: (String) -> Void = { _ in }

    private let session: DASession
    private var startedAt = Date()
    /// Disks already attached are reported in the first moments after
    /// registering. Those are "found at launch", not "just plugged in".
    private let launchWindow: TimeInterval = 3
    private var pending: [String: DispatchWorkItem] = [:]

    init?() {
        guard let s = DASessionCreate(kCFAllocatorDefault) else { return nil }
        session = s
    }

    func start() {
        startedAt = Date()
        let me = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, { disk, ctx in
            Unmanaged<DiskWatcher>.fromOpaque(ctx!).takeUnretainedValue().appeared(disk)
        }, me)
        DARegisterDiskDisappearedCallback(session, nil, { disk, ctx in
            Unmanaged<DiskWatcher>.fromOpaque(ctx!).takeUnretainedValue().disappeared(disk)
        }, me)
        DASessionSetDispatchQueue(session, DispatchQueue.main)
    }

    /// The current facts for a disk identifier, or nil if it is gone or not NTFS.
    func facts(for diskID: String) -> VolumeFacts? {
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, diskID) else { return nil }
        return Self.facts(from: disk)
    }

    private func appeared(_ disk: DADisk) {
        guard let f = Self.facts(from: disk) else { return }
        let atLaunch = Date().timeIntervalSince(startedAt) < launchWindow
        // A plug-in settles over a second or so: macOS mounts the volume, and a
        // loose connector can drop and return. Acting on the first report would
        // act on a half-arrived drive, so wait and read the facts again.
        pending[f.diskID]?.cancel()
        if !atLaunch { onSeen(f) }
        settle(f.diskID, atLaunch, after: atLaunch ? 0.3 : 1.5, waited: 0)
    }

    private func settle(_ id: String, _ atLaunch: Bool, after: TimeInterval, waited: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending[id] = nil
            // Gone, or no longer NTFS, by the time it settled.
            guard let fresh = self.facts(for: id) else { self.onSeenGone(id); return }
            let total = waited + after
            guard Self.settled(fresh, waited: total) || waited == 0 && LocalProbe.driverRunning(node: "/dev/\(id)") else {
                return self.settle(id, atLaunch, after: 0.5, waited: total)
            }
            self.onAppear(fresh, atLaunch)
        }
        pending[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: work)
    }

    /// macOS holds a drive while it mounts it, and a large one takes seconds. Until that is over
    /// nobody else can read it. A drive macOS never mounts is looked at after 20 seconds all the same.
    static func settled(_ f: VolumeFacts, waited: TimeInterval) -> Bool { f.nativeMountPoint != nil || waited >= 20 }

    private func disappeared(_ disk: DADisk) {
        guard let name = DADiskGetBSDName(disk).map({ String(cString: $0) }) else { return }
        pending[name]?.cancel()
        pending[name] = nil
        onDisappear(name)
    }

    static func facts(from disk: DADisk) -> VolumeFacts? {
        guard let d = DADiskCopyDescription(disk) as? [String: Any],
              let bsd = d[kDADiskDescriptionMediaBSDNameKey as String] as? String else { return nil }
        let kind = (d[kDADiskDescriptionVolumeKindKey as String] as? String ?? "").lowercased()
        guard kind.contains("ntfs") else { return nil }
        let model = (d[kDADiskDescriptionDeviceModelKey as String] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let proto = d[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? ""
        let unit = d[kDADiskDescriptionMediaBSDUnitKey as String] as? Int
        return VolumeFacts(
            diskID: bsd,
            serial: nil,
            label: d[kDADiskDescriptionVolumeNameKey as String] as? String ?? "",
            sizeBytes: (d[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.int64Value ?? 0,
            bus: model == "Disk Image" ? "Disk Image" : proto,
            // macOS leaves this key out for a disk image. A missing answer for
            // anything else is read as "internal", the choice that leaves it alone.
            isInternal: d[kDADiskDescriptionDeviceInternalKey as String] as? Bool ?? (model != "Disk Image"),
            isWritableMedia: d[kDADiskDescriptionMediaWritableKey as String] as? Bool ?? true,
            nativeMountPoint: (d[kDADiskDescriptionVolumePathKey as String] as? URL)?.path,
            wholeDisk: unit.map { "disk\($0)" } ?? bsd)
    }
}

/// Reports the Mac going to sleep and waking, and holds sleep off while the
/// drives are unmounted.
final class PowerWatcher {
    /// Called when sleep is announced. Call the handed-in closure when ready;
    /// the Mac sleeps then, or after about 30 s whatever happens.
    var onWillSleep: (@escaping () -> Void) -> Void = { $0() }
    var onDidWake: () -> Void = {}

    private var rootPort: io_connect_t = 0
    private var notifier: io_object_t = 0
    private var port: IONotificationPortRef?

    func start() {
        let me = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(me, &port, { ctx, _, type, arg in
            Unmanaged<PowerWatcher>.fromOpaque(ctx!).takeUnretainedValue().handle(type, arg)
        }, &notifier)
        guard rootPort != 0, let port else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
    }

    private func handle(_ type: UInt32, _ arg: UnsafeMutableRawPointer?) {
        // The message constants are C macros Swift cannot import.
        let canSleep: UInt32 = 0xE000_0270, willSleep: UInt32 = 0xE000_0280, poweredOn: UInt32 = 0xE000_0300
        let token = Int(bitPattern: arg)
        switch type {
        case canSleep:
            IOAllowPowerChange(rootPort, token)
        case willSleep:
            let allowed = Flag()
            let allow = { [rootPort] in
                if !allowed.isSet { allowed.set(); IOAllowPowerChange(rootPort, token) }
            }
            // A backstop: whatever the unmounts do, sleep is acknowledged in time.
            DispatchQueue.main.asyncAfter(deadline: .now() + Coordinator.sleepBudget + 4, execute: allow)
            onWillSleep(allow)
        case poweredOn:
            onDidWake()
        default:
            break
        }
    }
}
