// Whole host-disc enumeration from CLEANROOM_II.md, section 4.11.
// Manual: none; Mac-side code over IOKit, no hardware modelled.
import Foundation
import IOKit

public struct HostDisc: Identifiable, Hashable {
    public let bsdName: String
    public let name: String
    public let byteCount: Int
    public var id: String { bsdName }
    public var url: URL { URL(fileURLWithPath: "/dev/r" + bsdName) }

    public static func inserted(mediaClasses: [String] = ["IOCDMedia", "IODVDMedia", "IOBDMedia"]) -> [HostDisc] {
        var found: [String: HostDisc] = [:]
        for mediaClass in mediaClasses {
            var iterator: io_iterator_t = 0
            guard let matching = IOServiceMatching(mediaClass),
                  IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                guard let whole = property("Whole"), CFGetTypeID(whole as CFTypeRef) == CFBooleanGetTypeID(),
                      (whole as? Bool) == true, let bsd = property("BSD Name") as? String, found[bsd] == nil else { continue }
                let characteristics = IORegistryEntrySearchCFProperty(service, kIOServicePlane,
                    "Device Characteristics" as CFString, kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)) as? [String: Any]
                let description = ["Vendor Name", "Product Name"].compactMap { characteristics?[$0] as? String }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
                found[bsd] = HostDisc(bsdName: bsd, name: description.isEmpty ? bsd : "\(description) (\(bsd))",
                                      byteCount: (property("Size") as? NSNumber)?.intValue ?? 0)
            }
        }
        return found.values.sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }
    }
}
