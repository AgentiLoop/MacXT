import DiskArbitration
import Foundation

/// Unmounts and ejects one host optical disc through Disk Arbitration.
@MainActor
public final class HostDiscEject {
    private static let domain = "EmulatorMediaHost.CDEject"

    private let session: DASession
    private let disk: DADisk
    private var waiter: CheckedContinuation<Void, Error>?

    /// Returns nil for anything that is not a `/dev/` path (image files are never ejected).
    public init?(url: URL) throws {
        guard url.path.hasPrefix("/dev/") else { return nil }
        guard let disc = HostDisc.inserted().first(where: { $0.url == url }),
              let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, disc.bsdName) else {
            throw Self.failure(code: 1, "The selected optical disc is no longer available.")
        }
        self.session = session
        self.disk = disk
    }

    public func eject() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            waiter = continuation
            DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            // The retained self travels through Disk Arbitration and is balanced in `settle`.
            let token = Unmanaged.passRetained(self).toOpaque()
            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole), { _, dissenter, token in
                guard let token else { return }
                let me = Unmanaged<HostDiscEject>.fromOpaque(token).takeUnretainedValue()
                MainActor.assumeIsolated { me.unmounted(refusal: dissenter, token: token) }
            }, token)
        }
    }

    private func unmounted(refusal: DADissenter?, token: UnsafeMutableRawPointer) {
        if let refusal { return settle(refusal) }
        DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), { _, dissenter, token in
            guard let token else { return }
            let me = Unmanaged<HostDiscEject>.fromOpaque(token).takeUnretainedValue()
            MainActor.assumeIsolated { me.settle(dissenter) }
        }, token)
    }

    private func settle(_ dissenter: DADissenter?) {
        DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let continuation = waiter
        waiter = nil
        if let dissenter {
            let reason = DADissenterGetStatusString(dissenter) as String?
                ?? "The drive refused to eject (it may be in use)."
            continuation?.resume(throwing: Self.failure(code: Int(DADissenterGetStatus(dissenter)), reason))
        } else {
            continuation?.resume()
        }
        Unmanaged.passUnretained(self).release()
    }

    private static func failure(code: Int, _ text: String) -> NSError {
        NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
