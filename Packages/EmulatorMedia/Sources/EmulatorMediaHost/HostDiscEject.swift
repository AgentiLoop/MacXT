// Legacy extraction from MacXT; see EXTRACTION.json.
import DiskArbitration
import Foundation

/// Ejects only an optical medium selected from this Mac's drives, never an image file.
@MainActor
public final class HostDiscEject {
    private let session: DASession
    private let disk: DADisk
    private var continuation: CheckedContinuation<Void, any Error>?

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
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            let context = Unmanaged.passRetained(self).toOpaque()
            // Do not force a host volume that another application is using to unmount.
            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole), { disk, dissenter, context in
                MainActor.assumeIsolated {
                    guard let context else { return }
                    let operation = Unmanaged<HostDiscEject>.fromOpaque(context).takeUnretainedValue()
                    if let dissenter {
                        operation.finish(dissenter, context: context)
                    } else {
                        DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), { _, dissenter, context in
                            MainActor.assumeIsolated {
                                guard let context else { return }
                                Unmanaged<HostDiscEject>.fromOpaque(context).takeUnretainedValue()
                                    .finish(dissenter, context: context)
                            }
                        }, context)
                    }
                }
            }, context)
        }
    }

    private func finish(_ dissenter: DADissenter?, context: UnsafeMutableRawPointer) {
        DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let continuation = continuation
        self.continuation = nil
        if let dissenter {
            let reason = DADissenterGetStatusString(dissenter) as String? ?? "The drive refused to eject (it may be in use)."
            continuation?.resume(throwing: NSError(domain: "EmulatorMediaHost.CDEject", code: Int(DADissenterGetStatus(dissenter)),
                                                   userInfo: [NSLocalizedDescriptionKey: reason]))
        } else {
            continuation?.resume()
        }
        Unmanaged<HostDiscEject>.fromOpaque(context).release()
    }
}
