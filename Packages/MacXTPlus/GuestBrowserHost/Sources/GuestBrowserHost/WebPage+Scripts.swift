// The off-screen page: running the injected scripts and NeXT's fonts.
// From CLEANROOM_II.md, section 4.9.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
import AppKit
import WebKit

extension WebPage {
    // MARK: Page scripts and NeXT fonts

    /// Defines `macxtSetFonts(enabled)`: with it on, every element is marked sans, serif or
    /// mono after the font it asked for (icon fonts and private-use glyphs left alone) and a
    /// style sheet puts Helvetica, Times and Courier there, unsmoothed, as on a NeXT. Child
    /// frames follow their parent.
    static let fontMode = """
        (() => {
          if (typeof globalThis.macxtSetFonts === 'function') return;
          const mark = 'data-macxt-font';
          const sheet = document.createElement('style');
          sheet.textContent = [['sans', 'Helvetica, sans-serif'], ['serif', 'Times, serif'], ['mono', 'Courier, monospace']]
            .map(([kind, family]) => `[${mark}="${kind}"] { font-family: ${family} !important; -webkit-font-smoothing: none !important; }`)
            .join('\\n');
          const kinds = [[/icon|awesome|symbol|dingbat|material/, null], [/mono|courier|menlo|monaco|consolas|ohlfs/, 'mono'],
                         [/sans|arial|helvetica|system|roboto|inter/, 'sans'], [/serif|times|georgia|palatino|baskerville/, 'serif']];
          const privateUse = /[\\uE000-\\uF8FF]/;
          const kindOf = element => {
            const own = Array.from(element.childNodes).filter(n => n.nodeType === Node.TEXT_NODE).map(n => n.data).join('');
            if (privateUse.test(own)) return null;
            const family = getComputedStyle(element).fontFamily.toLowerCase();
            const found = kinds.find(([pattern]) => pattern.test(family));
            return found ? found[1] : 'sans';
          };
          let on = false, pending = 0;
          const tag = () => {
            const fresh = Array.from(document.querySelectorAll('*')).filter(e => e !== sheet && !e.hasAttribute(mark));
            const decided = fresh.map(e => [e, kindOf(e)]);
            for (const [element, kind] of decided) if (kind) element.setAttribute(mark, kind);
            if (!sheet.isConnected) (document.head || document.documentElement).appendChild(sheet);
          };
          const watcher = new MutationObserver(() => {
            clearTimeout(pending);
            pending = setTimeout(() => { if (on) tag(); }, 50);
          });
          const tellFrames = () => {
            for (const frame of document.querySelectorAll('iframe, frame')) frame.contentWindow?.postMessage({ macxtFonts: on }, '*');
          };
          globalThis.macxtSetFonts = enabled => {
            on = !!enabled;
            clearTimeout(pending);
            if (on) {
              tag();
              watcher.observe(document, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['class', 'style'] });
            } else {
              watcher.disconnect();
              sheet.remove();
              for (const element of document.querySelectorAll(`[${mark}]`)) element.removeAttribute(mark);
            }
            tellFrames();
          };
          addEventListener('message', event => {
            if (event.source === parent && window !== parent && typeof event.data?.macxtFonts === 'boolean') macxtSetFonts(event.data.macxtFonts);
            if (event.data?.macxtFontQuery === true)
              for (const frame of document.querySelectorAll('iframe, frame'))
                if (frame.contentWindow === event.source) event.source.postMessage({ macxtFonts: on }, '*');
          });
          if (window !== parent) parent.postMessage({ macxtFontQuery: true }, '*');
        })();
        """

    func installScripts() {
        let scripts = view.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: WebPageScripts.selectMenus, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        scripts.addUserScript(WKUserScript(source: WebPageScripts.noScrollBar, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        scripts.addUserScript(WKUserScript(source: Self.copyWatch, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        scripts.addUserScript(WKUserScript(source: WebPageScripts.noDrags, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        scripts.addUserScript(WKUserScript(source: Self.fontMode + "\nmacxtSetFonts(\(nextFonts));",
                                           injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    }

    func setNextFonts(_ enabled: Bool) {
        nextFonts = enabled
        installScripts()
        view.evaluateJavaScript(Self.fontMode + "\nmacxtSetFonts(\(enabled)); true") { [weak self] _, error in
            guard let self else { return }
            if error == nil {
                self.onStatus?(enabled ? "NeXT fonts applied." : "Mac fonts restored.")
            } else if self.nextFonts == enabled {
                self.onStatus?("Could not change fonts. Reload the page and try again.")
            }
        }
    }
}
