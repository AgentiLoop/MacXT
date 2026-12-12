import EmulatorMedia
import Intel82077
import SCSITargetKit
import AppKit

@MainActor
enum SessionDiskActions {
    static func name(of url: URL?) -> String? {
        url.map { $0.lastPathComponent + (FileManager.default.fileExists(atPath: $0.path) ? "" : " (missing)") }
    }

    static func choose(_ title: String, in folder: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        // The panel shows its message above the files; its title it does not show.
        panel.message = title
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func newBlankHardDisk(session: EmulatorSession) {
        let size = NSAlert()
        size.messageText = "New Blank Hard Disk Image"
        size.informativeText = "Size in MiB (16–2048). 1024 MiB is 1 GiB. The OPENSTEP installer must initialize the new disk."
        let field = NSTextField(string: "1024")
        field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        size.accessoryView = field
        size.addButton(withTitle: "Continue")
        size.addButton(withTitle: "Cancel")
        size.window.initialFirstResponder = field
        guard size.runModal() == .alertFirstButtonReturn else { return }
        guard let mebibytes = Int(field.stringValue), (16...2048).contains(mebibytes) else {
            NSAlert(error: DiskImageTools.ImageError.invalidSize).runModal()
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save a new hard disk image (existing files will not be replaced)"
        panel.nameFieldStringValue = "openstep-hd.img"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DiskImageTools.createBlankHardDisk(at: url, mebibytes: mebibytes)
            let offer = NSAlert()
            offer.messageText = "Hard disk image created"
            offer.informativeText = "\(url.path)\n\nUse this disk for the next Start? The current machine and its disk will not be changed."
            offer.addButton(withTitle: "Use for Next Start")
            offer.addButton(withTitle: "Not Now")
            if offer.runModal() == .alertFirstButtonReturn { session.hardDiskURL = url }
        } catch { NSAlert(error: error).runModal() }
    }

    static func createBootableOpenStepCD(session: EmulatorSession, setCreating: @escaping (Bool) -> Void) {
        guard let source = choose("Choose the OPENSTEP 4.2 User CD image (original stays unchanged)", in: "Downloads") else { return }
        do { try DiskImageTools.validateOpenStepCD(at: source) }
        catch { NSAlert(error: error).runModal(); return }
        let panel = NSSavePanel()
        panel.title = "Save a bootable CD copy (existing files will not be replaced)"
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-m68k-boot.iso"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        setCreating(true)
        Task {
            defer { setCreating(false) }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try DiskImageTools.createBootableOpenStepCopy(from: source, to: destination)
                }.value
                let offer = NSAlert()
                offer.messageText = "Bootable OPENSTEP CD copy created"
                offer.informativeText = "\(destination.path)\n\nThe original is unchanged. Insert this copy? This replaces the CD in the current machine, if it has a CD-ROM drive.\n\nWith a hard disk at SCSI ID 0 and a Turbo ROM, boot at NeXT> using:\nbsd(1,0,0)sdmach rootdev=sd1"
                offer.addButton(withTitle: "Insert Copy")
                offer.addButton(withTitle: "Not Now")
                if offer.runModal() == .alertFirstButtonReturn { session.insert(destination, in: .cdROM) }
            } catch { NSAlert(error: error).runModal() }
        }
    }



    /// Opens what `drive` is to hold and checks that the drive takes it.
    static func media(at url: URL, for drive: NeXTMachine.Drive, locked: Bool = false) throws -> Media {
        let media = try Media(url: url, writable: drive == .floppy && !locked)
        switch drive {
        case .cdROM: _ = try SCSITarget(cdROMDrive: media)
        case .floppy:
            var floppy = Floppy()
            try floppy.insert(media)
        }
        return media
    }

    /// The floppy disk image with MacXT's applications for the guest (the WebBrowser for
    /// NeXTSTEP): in the application's resources, or for a build run from the source
    /// folder, in its Guest folder.
    static let toolsDisk: URL? = {
        if let url = Bundle.main.url(forResource: "MacXTTools", withExtension: "img") { return url }
        var folder = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<5 {
            guard let current = folder else { break }
            let url = current.appendingPathComponent("Guest/MacXTTools.img")
            if FileManager.default.fileExists(atPath: url.path) { return url }
            folder = current.deletingLastPathComponent()
        }
        return nil
    }()

    static func insertBlankFloppy(bytes: Int, session: EmulatorSession, failed: (String) -> Void) {
        let panel = NSSavePanel()
        panel.title = "Save the new floppy disk image"
        panel.nameFieldStringValue = "Floppy.img"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(count: bytes).write(to: url)
            session.insert(url, in: .floppy)
        } catch {
            failed("Could not create \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

}
