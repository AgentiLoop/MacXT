import Foundation
import IOKit

/// A disc in one of the host's CD, DVD or Blu-ray drives.
public struct HostDisc: Identifiable, Hashable {
    /// The device's BSD name, such as "disk7".
    public let bsdName: String
    /// What to call it: the volume's or the drive's name.
    public let name: String
    public let byteCount: Int
    public var id: String { bsdName }
    /// The raw device, which reads the disc without the host's file system.
    public var url: URL { URL(fileURLWithPath: "/dev/r" + bsdName) }

    /// The discs now in the host's optical drives. `mediaClasses` are the I/O Kit media
    /// classes to look for.
    public static func inserted(mediaClasses: [String] = ["IOCDMedia", "IODVDMedia", "IOBDMedia"]) -> [HostDisc] {
        var discs: [HostDisc] = []
        for mediaClass in mediaClasses {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(mediaClass), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                guard property("Whole") as? Bool == true, let bsdName = property("BSD Name") as? String,
                      !discs.contains(where: { $0.bsdName == bsdName }) else { continue }
                // The drive's own name is with one of the media object's parents.
                let characteristics = IORegistryEntrySearchCFProperty(
                    service, kIOServicePlane, "Device Characteristics" as CFString, kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? [String: Any]
                let drive = [characteristics?["Vendor Name"], characteristics?["Product Name"]]
                    .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    .joined(separator: " ")
                discs.append(HostDisc(bsdName: bsdName, name: drive.isEmpty ? bsdName : "\(drive) (\(bsdName))",
                                      byteCount: (property("Size") as? NSNumber)?.intValue ?? 0))
            }
        }
        return discs.sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }
    }
}
