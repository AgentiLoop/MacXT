// The PV SSD and its patched bootstrap, made together by the SSD converter as ssd.img and
// bootstrap.img in one folder. SSD startup needs both; this says what is wrong with a pair.
// From this module's CLEANROOM_SPEC.md, 2.3 and 3.3.
// Manual: none; the SSD and its bootstrap are MacXT's own.

import Foundation

public enum SSDPair {
    public static func problem(ssd ssdURL: URL?, bootstrap bootstrapURL: URL?, readOnly: Bool) -> String? {
        guard let ssdURL, let bootstrapURL else {
            return "SSD startup needs ssd.img and bootstrap.img together in the same folder. Choose either file in the SSD menu."
        }
        let ssd = ssdURL.resolvingSymlinksInPath().standardizedFileURL
        let boot = bootstrapURL.resolvingSymlinksInPath().standardizedFileURL
        guard ssd != boot else { return "SSD and bootstrap must be separate files, not the same image." }
        guard ssd.lastPathComponent != "bootstrap.img", boot.lastPathComponent != "ssd.img" else {
            return "SSD and bootstrap are reversed. Select ssd.img as SSD and bootstrap.img as Bootstrap."
        }
        guard ssd.deletingLastPathComponent() == boot.deletingLastPathComponent() else {
            return "SSD and bootstrap are from different folders. Choose a matching pair from one conversion folder."
        }
        do {
            let files = try [ssd, boot].map { try FileManager.default.attributesOfItem(atPath: $0.path) }
            guard files.allSatisfy({ $0[.type] as? FileAttributeType == .typeRegular && ($0[.size] as? NSNumber)?.int64Value ?? 0 > 0 }) else {
                return "SSD and bootstrap must be nonempty regular image files."
            }
            if let first = files[0][.systemFileNumber] as? NSNumber,
               let second = files[1][.systemFileNumber] as? NSNumber,
               first == second, files[0][.systemNumber] as? NSNumber == files[1][.systemNumber] as? NSNumber {
                return "SSD and bootstrap must be separate files, not hard links to the same image."
            }
        } catch {
            return "Could not read the SSD pair: \(error.localizedDescription)"
        }
        if readOnly || !FileManager.default.isWritableFile(atPath: ssd.path) {
            return "SSD startup needs a writable SSD. Turn off Read Only and check file permissions."
        }
        return nil
    }
}
