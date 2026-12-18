// The boot command, MacXT's answer to boot-args: what the NeXT ROM runs at power-on, kept in
// NVRAM bytes 18-29 (11 characters and a NUL; the ROM's `p` command refuses longer ones).
// A device, then optionally a file and kernel arguments: "sd -s" boots NeXTSTEP single-user
// (checked with NeXTSTEP 3.3 and the Rev 2.5 v66 ROM), "fd" the floppy disk.
// From this module's CLEANROOM_SPEC.md, 2.2 and 3.2.
// Manual: none held for NeXT's ROM; the length of the field is as measured ([compat]).

public enum BootCommand {
    public static let longest = 11

    /// Why `text` cannot be a boot command, or nil when it can. Empty means "not set".
    public static func problem(_ text: String) -> String? {
        if text.utf8.count > longest {
            return "A boot command has at most \(longest) characters; the ROM keeps no more."
        }
        if !text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            return "A boot command is plain ASCII text."
        }
        return nil
    }
}
