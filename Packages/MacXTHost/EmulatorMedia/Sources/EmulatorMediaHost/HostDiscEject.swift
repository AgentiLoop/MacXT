// Asynchronous optical-disc ejection from CLEANROOM_II.md, section 4.12.
// Manual: none; Mac-side code over DiskArbitration, no hardware modelled.
import Foundation
import DiskArbitration

@MainActor
public final class HostDiscEject {
    private let session: DASession
    private let disk: DADisk

    public init?(url: URL) throws {
        guard url.path.hasPrefix("/dev/") else { return nil }
        guard let disc = HostDisc.inserted().first(where: { $0.url == url }),
              let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, disc.bsdName) else {
            throw NSError(domain: "EmulatorMediaHost.CDEject", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The selected optical disc is no longer available."])
        }
        self.session = session
        self.disk = disk
    }

    public func eject() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let request = Ejection(session: session, disk: disk, continuation: continuation)
            let context = Unmanaged.passRetained(request).toOpaque()
            DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole), { _, dissenter, context in
                let request = Unmanaged<Ejection>.fromOpaque(context!).takeUnretainedValue()
                if let dissenter { request.finish(dissenter, context: context!) }
                else {
                    DADiskEject(request.disk, DADiskEjectOptions(kDADiskEjectOptionDefault), { _, dissenter, context in
                        Unmanaged<Ejection>.fromOpaque(context!).takeUnretainedValue().finish(dissenter, context: context!)
                    }, context)
                }
            }, context)
        }
    }
}

private final class Ejection {
    let session: DASession
    let disk: DADisk
    let continuation: CheckedContinuation<Void, Error>
    init(session: DASession, disk: DADisk, continuation: CheckedContinuation<Void, Error>) {
        self.session = session
        self.disk = disk
        self.continuation = continuation
    }
    func finish(_ dissenter: DADissenter?, context: UnsafeMutableRawPointer) {
        DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        defer { Unmanaged<Ejection>.fromOpaque(context).release() }
        if let dissenter {
            let message = DADissenterGetStatusString(dissenter) as String? ?? "The drive refused to eject (it may be in use)."
            continuation.resume(throwing: NSError(domain: "EmulatorMediaHost.CDEject", code: Int(DADissenterGetStatus(dissenter)),
                                                  userInfo: [NSLocalizedDescriptionKey: message]))
        } else { continuation.resume() }
    }
}
