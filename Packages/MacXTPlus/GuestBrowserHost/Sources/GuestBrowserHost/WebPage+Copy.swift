// What a page copies, for the guest's pasteboard: its own Copy buttons, and the guest's Copy command.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import WebKit

extension WebPage {
    static let copyMessage = "macxtCopied"

    /// Tells of every text a page copies: by the Clipboard API, and by the older copy command, whose
    /// event a page may answer with a text of its own, or keep from going any further.
    static let copyWatch = """
        (() => {
          const tell = text => { if (typeof text === 'string' && text) webkit.messageHandlers.\(copyMessage).postMessage(text); };
          const kinds = globalThis.Clipboard?.prototype;
          // The Mac may refuse its own clipboard; the guest's is as good after a click.
          const wrap = (name, textOf) => {
            const original = kinds?.[name];
            if (!original) return;
            kinds[name] = async function (what) {
              const clicked = navigator.userActivation?.isActive ?? true;
              const text = textOf(what);
              try { await original.call(this, what); } catch (error) { if (!clicked) throw error; }
              tell(await text);
            };
          };
          wrap('writeText', text => String(text));
          wrap('write', async items => {
            try {
              for (const item of items) if (item.types.includes('text/plain')) return await (await item.getType('text/plain')).text();
            } catch {}
          });
          const selected = () => {
            const field = document.activeElement;
            if (/^(INPUT|TEXTAREA)$/.test(field?.tagName) && field.type !== 'password' && field.selectionStart !== null)
              return field.value.substring(field.selectionStart, field.selectionEnd);
            return String(getSelection());
          };
          for (const kind of ['copy', 'cut']) addEventListener(kind, event => {
            if (!event.isTrusted) return;
            const text = selected(), data = event.clipboardData;
            let given;
            if (data) {
              const set = data.setData;
              data.setData = function (type, value) {
                if (/^text(\\/plain)?$/i.test(type)) given = String(value);
                return set.call(data, type, value);
              };
            }
            setTimeout(() => tell(event.defaultPrevented ? given : text), 0);
          }, true);
        })();
        """

    /// WebKit keeps whoever takes its messages; the page is not to be kept by that.
    final class CopyEar: NSObject, WKScriptMessageHandler {
        weak var page: WebPage?
        init(_ page: WebPage) { self.page = page }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let text = message.body as? String { page?.onCopy?(text) }
        }
    }

    /// The guest's Copy command: what is selected in the page.
    func copySelection() { view.tryToPerform(#selector(NSText.copy(_:)), with: nil) }

    /// A text as the guest's pasteboard has it: in NeXTSTEP's encoding, lines ended by a line feed.
    nonisolated static func pasteboardBytes(_ text: String) -> [UInt8] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\0", with: "").precomposedStringWithCanonicalMapping
        return Array(lines.data(using: .nextstep, allowLossyConversion: true) ?? Data())
    }
}
