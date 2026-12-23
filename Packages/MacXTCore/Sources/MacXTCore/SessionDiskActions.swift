// Disk dialogs: new hard disk, bootable OPENSTEP CD copy, blank floppy, media
// validation and Tools disk lookup, written from CLEANROOM_SPEC.md (6.8) only.

import AppKit
import EmulatorMedia
import Intel82077
import MacXTMachine
import NeXTOpticalController
import SCSITargetKit

/// Small AppKit helpers for alerts and panels.
@MainActor
private enum Dialog {
    /// Runs a two-button alert; true when the first button was chosen.
    static func ask(_ heading: String, _ detail: String, yes: String, no: String, accessory: NSView? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = heading
        alert.informativeText = detail
        [yes, no].forEach { alert.addButton(withTitle: $0) }
        if let accessory {
            alert.accessoryView = accessory
            alert.window.initialFirstResponder = accessory
        }
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func fail(_ error: Error) { NSAlert(error: error).runModal() }

    static func saveLocation(_ title: String, suggesting name: String, in folder: URL? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = name
        if let folder { panel.directoryURL = folder }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func home(_ folder: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder)
    }
}

@MainActor
enum SessionDiskActions {
    static func name(of url: URL?) -> String? {
        guard let url else { return nil }
        let present = FileManager.default.fileExists(atPath: url.path)
        return url.lastPathComponent + (present ? "" : " (missing)")
    }

    static func choose(_ title: String, in folder: String) -> URL? {
        let panel = NSOpenPanel()
        (panel.title, panel.message) = (title, title)
        panel.directoryURL = Dialog.home(folder)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func newBlankHardDisk(session: EmulatorSession) {
        let sizeField = NSTextField(string: "1024")
        sizeField.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        let proceed = Dialog.ask("New Blank Hard Disk Image",
                                 "Size in MiB (16–2048). 1024 MiB is 1 GiB. The OPENSTEP installer must initialize the new disk.",
                                 yes: "Continue", no: "Cancel", accessory: sizeField)
        guard proceed else { return }
        guard let size = Int(sizeField.stringValue), 16...2048 ~= size else {
            return Dialog.fail(DiskImageTools.ImageError.invalidSize)
        }
        guard let target = Dialog.saveLocation("Save a new hard disk image (existing files will not be replaced)",
                                               suggesting: "openstep-hd.img") else { return }
        do {
            try DiskImageTools.createBlankHardDisk(at: target, mebibytes: size)
        } catch {
            return Dialog.fail(error)
        }
        if Dialog.ask("Hard disk image created",
                      target.path + "\n\nUse this disk for the next Start? The current machine and its disk will not be changed.",
                      yes: "Use for Next Start", no: "Not Now") {
            session.hardDiskURL = target
        }
    }

    static func createBootableOpenStepCD(session: EmulatorSession, setCreating: @escaping (Bool) -> Void) {
        guard let original = choose("Choose the OPENSTEP 4.2 User CD image (original stays unchanged)", in: "Downloads") else { return }
        do { try DiskImageTools.validateOpenStepCD(at: original) } catch { return Dialog.fail(error) }
        let suggested = original.deletingPathExtension().lastPathComponent + "-m68k-boot.iso"
        guard let copy = Dialog.saveLocation("Save a bootable CD copy (existing files will not be replaced)",
                                             suggesting: suggested) else { return }
        setCreating(true)
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try DiskImageTools.createBootableOpenStepCopy(from: original, to: copy)
                }.value
                let note = [copy.path,
                            "The original is unchanged. Insert this copy? This replaces the CD in the current machine, if it has a CD-ROM drive.",
                            "With a hard disk at SCSI ID 0 and a Turbo ROM, boot at NeXT> using:\nbsd(1,0,0)sdmach rootdev=sd1"]
                    .joined(separator: "\n\n")
                if Dialog.ask("Bootable OPENSTEP CD copy created", note, yes: "Insert Copy", no: "Not Now") {
                    session.insert(copy, in: .cdROM)
                }
            } catch {
                Dialog.fail(error)
            }
            setCreating(false)
        }
    }

    struct NotAnOpticalDisk: Error, CustomStringConvertible {
        let description = "the image of an optical disk has \(OpticalDrive.imageBytes) bytes. New Blank Optical Disk makes one."
    }

    static func media(at url: URL, for drive: NeXTMachine.Drive, locked: Bool = false) throws -> Media {
        let opened = try Media(url: url, writable: !locked && drive != .cdROM)
        switch drive {
        case .cdROM:
            _ = try SCSITarget(cdROMDrive: opened)
        case .floppy:
            var scratch = Floppy()
            try scratch.insert(opened)
        case .optical:
            guard opened.byteCount == OpticalDrive.imageBytes else { throw NotAnOpticalDisk() }
        }
        return opened
    }

    static let toolsDisk: URL? = Bundle.main.url(forResource: "MacXTTools", withExtension: "img") ?? {
        guard let start = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let candidates = sequence(first: start) { $0.deletingLastPathComponent() }
            .prefix(5)
            .map { $0.appendingPathComponent("Guest/MacXTTools.img") }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }()

    /// A blank disk takes up room on the Mac only as it fills.
    static func createBlankOptical(at url: URL) throws {
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(OpticalDrive.imageBytes))
    }

    static func insertBlankOptical(session: EmulatorSession, failed: (String) -> Void) {
        guard let target = Dialog.saveLocation("Save the new optical disk image (256 MB)", suggesting: "Optical.img", in: Dialog.home("Documents")) else { return }
        do {
            try createBlankOptical(at: target)
        } catch {
            return failed("Could not create \(target.lastPathComponent): \(error.localizedDescription)")
        }
        session.insert(target, in: .optical)
    }

    /// `hfs` formats it as an empty Macintosh (HFS) volume; otherwise it is all zeros.
    static func insertBlankFloppy(bytes: Int, hfs: Bool = false, session: EmulatorSession, failed: (String) -> Void) {
        guard let target = Dialog.saveLocation("Save the new floppy disk image", suggesting: hfs ? "Mac Floppy.img" : "Floppy.img",
                                               in: Dialog.home("Documents")) else { return }
        do {
            try (hfs ? HFSVolume.image(bytes: bytes) : Data(count: bytes)).write(to: target)
        } catch {
            return failed("Could not create \(target.lastPathComponent): \(error.localizedDescription)")
        }
        session.insert(target, in: .floppy)
    }
}
