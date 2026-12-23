// The scripts injected into every page.
// From CLEANROOM_II.md, section 4.9.
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.
/// Scripts injected into every page the guest browses.
enum WebPageScripts {
    /// A drag of the Mac's would take the mouse away from the guest with its button still down.
    static let noDrags = "addEventListener('dragstart', event => event.preventDefault(), true)"

    /// The Mac's scroll bar is hidden where the guest has its own scroller: on the page, and on a box
    /// that scrolls in its place, which `macxtScrolls` is told of. A constructed sheet, so that no
    /// page's security policy stops it. For the main frame alone: the guest's scroller works no other.
    static let noScrollBar = """
        (() => {
          const mark = 'data-macxt-scrolls', places = [':root', ':root > body', `[${mark}]`];
          const sheet = new CSSStyleSheet();
          sheet.replaceSync(`${places.join()} { scrollbar-width: none !important; }
            ${places.map(p => p + '::-webkit-scrollbar').join()} { display: none !important; }`);
          let marked = null;
          globalThis.macxtScrolls = element => {
            if (!document.adoptedStyleSheets.includes(sheet)) document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
            if (element === marked) return;
            marked?.removeAttribute(mark);
            marked = element;
            marked?.setAttribute(mark, '');
          };
          macxtScrolls(null);
        })();
        """

    /// Pop-up menus (`<select>`) drawn inside the page. WebKit would show a native Mac menu
    /// beside a window that is on no screen, where the guest can neither see nor click it.
    ///
    /// For an ordinary single-choice `select`: pressing it opens a list below (or above,
    /// if there is more room there) and pressing it again closes it; letting go over a
    /// usable row chooses that row. Up and down arrows step through usable options, space
    /// opens and closes, Return and Escape close. Losing focus, scrolling elsewhere or
    /// resizing closes the list. The open list is a `macxt-select-list` element (how the
    /// page scroller finds it) and each row, choice or group label, is a `macxt-option` element.
    static let selectMenus = """
        (() => {
          if (globalThis.__macxtMenus) return;
          globalThis.__macxtMenus = true;

          const menuable = el => el instanceof HTMLSelectElement && !el.multiple && !el.disabled && el.size <= 1;
          const usable = o => o && !o.disabled && !(o.parentElement instanceof HTMLOptGroupElement && o.parentElement.disabled);

          const state = { select: null, list: null, swallowClick: false };

          function close() {
            if (state.list) state.list.remove();
            state.list = null;
            state.select = null;
          }

          function choose(select, index) {
            if (index < 0 || index === select.selectedIndex) return;
            select.selectedIndex = index;
            select.dispatchEvent(new Event('input', { bubbles: true }));
            select.dispatchEvent(new Event('change', { bubbles: true }));
          }

          function row(tag, text, styles) {
            const r = document.createElement(tag);
            r.textContent = text;
            Object.assign(r.style, { display: 'block', padding: '2px 8px', whiteSpace: 'pre', cursor: 'default' }, styles);
            return r;
          }

          function open(select) {
            close();
            const list = document.createElement('macxt-select-list');
            const box = select.getBoundingClientRect();
            Object.assign(list.style, {
              position: 'fixed', zIndex: '2147483647', display: 'block', boxSizing: 'border-box',
              background: 'white', color: 'black', border: '1px solid black', overflowY: 'auto',
              font: getComputedStyle(select).font, minWidth: box.width + 'px', textAlign: 'left'
            });
            let current = null;
            for (const child of select.children) {
              const options = child instanceof HTMLOptGroupElement ? [child, ...child.children] : [child];
              for (const item of options) {
                if (item instanceof HTMLOptGroupElement) {
                  list.appendChild(row('macxt-option', item.label, { fontWeight: 'bold', color: '#444' }));
                } else if (item instanceof HTMLOptionElement) {
                  const chosen = item.index === select.selectedIndex;
                  const r = row('macxt-option', item.label || item.text, !usable(item) ? { color: '#888' } : chosen ? { background: 'black', color: 'white' } : {});
                  r.macxtIndex = item.index;
                  if (usable(item)) {
                    r.addEventListener('mouseenter', () => { r.style.background = 'black'; r.style.color = 'white'; });
                    r.addEventListener('mouseleave', () => { r.style.background = chosen ? 'black' : ''; r.style.color = chosen ? 'white' : ''; });
                  }
                  if (chosen) current = r;
                  list.appendChild(r);
                }
              }
            }
            document.documentElement.appendChild(list);

            const below = innerHeight - box.bottom, above = box.top;
            const room = Math.max(40, below >= above ? below : above);
            const height = Math.min(list.scrollHeight, room);
            list.style.maxHeight = room + 'px';
            list.style.top = (below >= above ? box.bottom : box.top - height) + 'px';
            const width = Math.max(box.width, list.offsetWidth);
            list.style.left = Math.max(0, Math.min(box.left, innerWidth - width)) + 'px';
            if (current) list.scrollTop = current.offsetTop - (list.clientHeight - current.offsetHeight) / 2;

            list.addEventListener('mousedown', e => { e.preventDefault(); e.stopPropagation(); }, true);
            list.addEventListener('mouseup', e => {
              const r = e.target.closest?.('macxt-option');
              if (r && r.macxtIndex !== undefined && usable(select.options[r.macxtIndex])) {
                choose(select, r.macxtIndex);
                state.swallowClick = true;
                close();
              }
            });
            state.select = select;
            state.list = list;
          }

          function step(select, direction) {
            let i = select.selectedIndex;
            do { i += direction; } while (i >= 0 && i < select.options.length && !usable(select.options[i]));
            if (i >= 0 && i < select.options.length) choose(select, i);
            if (state.select === select) open(select);
          }

          addEventListener('mousedown', e => {
            if (state.list && state.list.contains(e.target)) return;
            const select = e.target.closest?.('select');
            if (e.button !== 0 || !menuable(select)) { close(); return; }
            e.preventDefault();
            select.focus({ preventScroll: true });
            if (state.select === select) close(); else open(select);
          }, true);

          addEventListener('click', e => {
            if (!state.swallowClick && !(state.list && state.list.contains(e.target))) return;
            state.swallowClick = false;
            e.preventDefault();
            e.stopPropagation();
          }, true);

          const handled = { ArrowUp: -1, ArrowDown: 1, ' ': 0, Enter: 0, Escape: 0 };
          addEventListener('keydown', e => {
            const select = e.target;
            if (!menuable(select) || !(e.key in handled)) return;
            e.preventDefault();
            e.stopPropagation();
            if (e.key === 'ArrowUp' || e.key === 'ArrowDown') step(select, handled[e.key]);
            else if (e.key === ' ') { if (state.select === select) close(); else open(select); }
            else close();
          }, true);

          addEventListener('keypress', e => {
            if (menuable(e.target) && (e.key === ' ' || e.key === 'Enter')) { e.preventDefault(); e.stopPropagation(); }
          }, true);

          // Only real focus changes, deferred so a press on the list is not lost to the blur.
          addEventListener('focusout', e => {
            const select = e.target;
            if (e.isTrusted && select === state.select) setTimeout(() => { if (state.select === select && document.activeElement !== select) close(); });
          }, true);
          addEventListener('scroll', e => { if (state.list && !(e.target instanceof Node && state.list.contains(e.target))) close(); }, true);
          addEventListener('resize', close);
        })();
        """
}
