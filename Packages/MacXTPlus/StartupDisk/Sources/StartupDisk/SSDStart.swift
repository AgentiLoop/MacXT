// Starting from the PV SSD that the SSD converter makes; this says what stands in the way of it.
// From this module's CLEANROOM_SPEC.md, 2.3 and 3.3.
// Manual: none; the SSD is MacXT's own.

import Foundation

public enum SSDStart {
    public static func problem(ssd url: URL?, readOnly: Bool) -> String? {
        guard let url else { return "SSD startup needs an SSD. Choose its ssd.img in the SSD menu, or make one with Disk > Convert HD to SSD." }
        do {
            let file = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
            guard file[.type] as? FileAttributeType == .typeRegular, (file[.size] as? NSNumber)?.int64Value ?? 0 > 0 else {
                return "The SSD must be a nonempty regular image file."
            }
        } catch {
            return "Could not read the SSD: \(error.localizedDescription)"
        }
        if readOnly || !FileManager.default.isWritableFile(atPath: url.path) {
            return "SSD startup needs a writable SSD. Turn off Read Only and check file permissions."
        }
        return nil
    }

    /// Earlier versions made a second file, bootstrap.img, and either could be chosen. The SSD itself
    /// is what counts now.
    public static func image(for chosen: URL) -> URL {
        guard chosen.lastPathComponent == "bootstrap.img" else { return chosen }
        let ssd = chosen.deletingLastPathComponent().appending(path: "ssd.img")
        return FileManager.default.fileExists(atPath: ssd.path) ? ssd : chosen
    }
}
