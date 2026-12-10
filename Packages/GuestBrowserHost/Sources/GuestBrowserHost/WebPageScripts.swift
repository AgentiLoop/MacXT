// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
enum WebPageScripts {
    /// The pop-up menus of a page (`select`) as a list in the page itself. WebKit's own is
    /// a menu of the Mac, shown where the window is, which is on no screen: the machine
    /// neither sees it nor can click in it. A press on a `select` opens the list under it
    /// (over it when there is more room); a click on a row, or letting go over one after
    /// a press on the `select`, chooses it; a press elsewhere closes it. The up and down
    /// arrows choose the row before and after, the space bar opens and closes the list,
    /// Return and Escape close it. A list longer than its room scrolls, with the machine's
    /// scroller too (`scroller`).
    static let selectMenus = """
        (() => {
            let open = null, swallowClick = false, swallowKey = null;
            const isMenu = select => select && select.tagName === 'SELECT' && !select.multiple && select.size <= 1 && !select.disabled;
            const usable = option => !option.disabled && !(option.parentElement.tagName === 'OPTGROUP' && option.parentElement.disabled);
            const close = () => { if (open) { open.list.remove(); open = null; } };
            const mark = row => {
                for (const each of open.list.children) {
                    if (!each.option) continue;
                    each.style.background = each === row ? '#1c4fb8' : 'white';
                    each.style.color = each === row ? 'white' : usable(each.option) ? 'black' : '#888';
                }
            };
            const choose = (select, index) => {
                if (select.selectedIndex === index) return;
                select.selectedIndex = index;
                select.dispatchEvent(new Event('input', {bubbles: true}));
                select.dispatchEvent(new Event('change', {bubbles: true}));
            };
            const show = select => {
                close();
                const style = getComputedStyle(select), box = select.getBoundingClientRect();
                const list = document.createElement('macxt-select-list');
                list.style.cssText = 'all:initial;position:fixed;z-index:2147483647;box-sizing:border-box;display:block;overflow-y:auto;'
                    + 'background:white;border:1px solid #555;box-shadow:2px 2px 0 rgba(0,0,0,.35);cursor:default;-webkit-user-select:none;line-height:1.3';
                list.style.fontFamily = style.fontFamily;
                list.style.fontSize = Math.max(12, Math.min(16, parseFloat(style.fontSize) || 13)) + 'px';
                let current = null;
                const add = (text, option, inGroup) => {
                    const row = document.createElement('macxt-option');
                    row.style.cssText = 'all:initial;display:block;box-sizing:border-box;white-space:nowrap;cursor:default;font:inherit;'
                        + 'padding:3px 12px 3px ' + (inGroup ? 22 : 10) + 'px;' + (option ? '' : 'font-weight:bold;color:#444');
                    row.textContent = text || '\\u00a0';
                    row.option = option;
                    list.appendChild(row);
                    if (option && option.selected) current = row;
                };
                for (const child of select.children) {
                    if (child.tagName === 'OPTGROUP') {
                        add(child.label, null, false);
                        for (const option of child.children) if (option.tagName === 'OPTION' && !option.hidden) add(option.label, option, true);
                    } else if (child.tagName === 'OPTION' && !child.hidden) {
                        add(child.label, child, false);
                    }
                }
                document.documentElement.appendChild(list);
                open = {select, list};
                mark(current);
                const wide = document.documentElement.clientWidth || innerWidth, below = innerHeight - box.bottom, above = box.top;
                list.style.minWidth = Math.min(box.width, wide) + 'px';
                const wanted = list.scrollHeight + 2, down = wanted <= below || below >= above;
                const height = Math.min(wanted, Math.max(40, (down ? below : above) - 2));
                list.style.maxHeight = height + 'px';
                list.style.top = (down ? box.bottom : Math.max(0, box.top - height)) + 'px';
                list.style.left = Math.max(0, Math.min(box.left, wide - list.offsetWidth)) + 'px';
                if (current) list.scrollTop = Math.max(0, current.offsetTop - height / 2);
            };
            const inside = event => open && open.list.contains(event.target);
            const row = event => event.target.closest('macxt-option');
            addEventListener('mousedown', event => {
                swallowClick = false;
                if (inside(event)) { event.preventDefault(); event.stopImmediatePropagation(); return; }
                const select = event.button === 0 && event.target.closest ? event.target.closest('select') : null;
                const was = open && open.select;
                close();
                if (!isMenu(select)) return;
                // Without its default, WebKit does not show its own menu.
                event.preventDefault();
                select.focus({preventScroll: true});
                if (was !== select) show(select);
            }, true);
            addEventListener('mouseup', event => {
                if (!inside(event)) return;
                event.preventDefault();
                event.stopImmediatePropagation();
                // The page is told of no click for it: there is none in a menu of WebKit's own.
                swallowClick = true;
                setTimeout(() => { swallowClick = false; }, 0);
                const chosen = row(event), select = open.select;
                if (chosen && chosen.option && usable(chosen.option)) { close(); choose(select, chosen.option.index); }
            }, true);
            addEventListener('click', event => {
                if (swallowClick || inside(event)) { swallowClick = false; event.preventDefault(); event.stopImmediatePropagation(); }
            }, true);
            addEventListener('mouseover', event => {
                if (!inside(event)) return;
                const over = row(event);
                if (over && over.option && usable(over.option)) mark(over);
            }, true);
            addEventListener('keydown', event => {
                const select = event.target;
                swallowKey = null;
                if (!isMenu(select)) return;
                if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
                    const step = event.key === 'ArrowDown' ? 1 : -1, options = select.options;
                    let index = select.selectedIndex + step;
                    while (index >= 0 && index < options.length && !usable(options[index])) index += step;
                    if (index >= 0 && index < options.length) choose(select, index);
                    if (open) show(select);
                } else if (event.key === ' ') {
                    if (open) close(); else show(select);
                } else if ((event.key === 'Enter' || event.key === 'Escape') && open) {
                    close();
                } else {
                    return;
                }
                swallowKey = event.key;
                event.preventDefault();
            }, true);
            addEventListener('keypress', event => { if (swallowKey === event.key) event.preventDefault(); }, true);
            addEventListener('blur', event => { if (open && event.target === open.select) close(); }, true);
            addEventListener('scroll', event => { if (open && event.target !== open.list) close(); }, true);
            addEventListener('resize', close);
        })();
        """
}
