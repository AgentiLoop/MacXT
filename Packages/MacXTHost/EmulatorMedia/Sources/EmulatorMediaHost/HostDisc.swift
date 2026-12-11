import Foundation
import IOKit

/// A whole optical disc sitting in one of the host Mac's drives.
public struct HostDisc: Identifiable, Hashable {
    public let bsdName: String
    public let name: String
    public let byteCount: Int

    public var id: String { bsdName }
    public var url: URL { URL(fileURLWithPath: "/dev/r" + bsdName) }

    public static func inserted(mediaClasses: [String] = ["IOCDMedia", "IODVDMedia", "IOBDMedia"]) -> [HostDisc] {
        var found: [String: HostDisc] = [:]
        for mediaClass in mediaClasses {
            RegistryEntry.each(matching: mediaClass) { entry in
                guard entry.value("Whole") as? Bool == true,
                      let bsd = entry.value("BSD Name") as? String,
                      found[bsd] == nil else { return }
                let drive = entry.driveDescription
                found[bsd] = HostDisc(
                    bsdName: bsd,
                    name: drive.isEmpty ? bsd : "\(drive) (\(bsd))",
                    byteCount: (entry.value("Size") as? NSNumber)?.intValue ?? 0
                )
            }
        }
        return found.values.sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }
    }
}

/// Borrowed view of an I/O Kit registry object.
private struct RegistryEntry {
    let object: io_object_t

    static func each(matching className: String, _ body: (RegistryEntry) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iterator) }
        while case let object = IOIteratorNext(iterator), object != 0 {
            body(RegistryEntry(object: object))
            IOObjectRelease(object)
        }
    }

    func value(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(object, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// "Vendor Product" from the nearest ancestor that advertises device characteristics.
    var driveDescription: String {
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        let traits = IORegistryEntrySearchCFProperty(object, kIOServicePlane, "Device Characteristics" as CFString,
                                                     kCFAllocatorDefault, options) as? [String: Any]
        return ["Vendor Name", "Product Name"]
            .compactMap { (traits?[$0] as? String)?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
