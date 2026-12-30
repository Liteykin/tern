/// What the assistants' functions need inside a page. It runs in a world of its own, which the page cannot see.
enum PageTools {
    static let script = #"""
            const T = window.__tern ??= { n: 0, refs: new Map(), known: new WeakMap() };
            const refOf = e => { let r = T.known.get(e); if (!r) { r = 'e' + ++T.n; T.known.set(e, r); T.refs.set(r, new WeakRef(e)); } return r; };
            const byRef = r => { const e = T.refs.get(r)?.deref(); if (!e?.isConnected) throw new Error('That ref is gone, because the page changed. Use findElements again.'); return e; };
            const doc = e => { try { return e.contentDocument; } catch { return null; } };
            const every = function* (root) { for (const e of root.querySelectorAll('*')) { yield e; if (e.shadowRoot) yield* every(e.shadowRoot); if (e.tagName === 'IFRAME' && doc(e)) yield* every(doc(e)); } };
            const style = e => (e.ownerDocument.defaultView || window).getComputedStyle(e);
            const seen = e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && style(e).visibility !== 'hidden'; };
            const squash = (t, n = 120) => (t || '').replace(/\s+/g, ' ').trim().slice(0, n);
            const USE = 'a[href], button, input:not([type=hidden]), select, textarea, summary, [role=button], [role=link], [role=checkbox], [role=radio], [role=switch], [role=tab], [role=menuitem], [role=option], [role=combobox], [role=textbox], [contenteditable=""], [contenteditable=true], [onclick]';
            const kind = e => e.getAttribute('role') || { A: 'link', BUTTON: 'button', SELECT: 'list', TEXTAREA: 'field', SUMMARY: 'button' }[e.tagName]
              || (e.tagName === 'INPUT' ? { checkbox: 'checkbox', radio: 'radio', submit: 'button', button: 'button', reset: 'button', image: 'button', file: 'file chooser', range: 'slider', password: 'password field' }[e.type] || 'field' : e.isContentEditable ? 'field' : 'item');
            // A label's own words, without those of the field inside it.
            const named = l => { if (!l) return ''; const c = l.cloneNode(true); c.querySelectorAll('select, textarea, button').forEach(x => x.remove()); return c.textContent; };
            const label = e => squash(e.getAttribute('aria-label') || (e.getAttribute('aria-labelledby') || '').split(' ').map(i => i && e.getRootNode().getElementById?.(i)?.innerText).filter(Boolean).join(' ')
              || named(e.labels?.[0]) || e.placeholder || (e.tagName === 'SELECT' || e.isContentEditable ? '' : e.innerText) || (['submit', 'button', 'reset'].includes(e.type) ? e.value : '') || e.title || e.querySelector?.('img[alt]')?.alt || e.name);
            const list = (query, limit, hide) => {
              const q = query.toLowerCase(), out = [];
              for (const e of every(document)) {
                if (out.length >= limit) break;
                if (!e.matches(USE) || !seen(e)) continue;
                const k = kind(e), name = label(e), fills = /field|list|slider/.test(k), secret = e.type === 'password';
                const r = { ref: '', kind: k, name }, value = !fills || secret || hide ? '' : squash(e.tagName === 'SELECT' ? e.selectedOptions[0]?.text : e.value ?? e.innerText);
                if (value) r.value = value;
                if (e.tagName === 'A' && e.href) r.url = e.href;
                if (q && ![name, value, r.url].some(t => t?.toLowerCase().includes(q))) continue;
                if (e.tagName === 'SELECT') r.options = [...e.options].slice(0, 100).map(o => squash(o.text));
                if (e.checked || e.getAttribute('aria-checked') === 'true') r.checked = true;
                if (e.disabled || e.getAttribute('aria-disabled') === 'true') r.disabled = true;
                if (e.getAttribute('aria-expanded') === 'true') r.open = true;
                if (e.getAttribute('aria-selected') === 'true') r.selected = true;
                r.ref = refOf(e); out.push(r);
              }
              return out;
            };
            const aim = e => {
              e.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
              let r = e.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
              const top = e.getRootNode().elementFromPoint?.(x, y);
              const own = !top || e.contains(top) || top.contains(e) || [...(e.labels || [])].some(l => l.contains(top));
              for (let w = e.ownerDocument.defaultView; w?.frameElement; w = w.parent) { const f = w.frameElement.getBoundingClientRect(); x += f.left; y += f.top; }
              return own ? { x, y } : { covered: `${top.tagName.toLowerCase()} "${squash(top.innerText, 60)}"` };
            };
            const write = (e, text, add) => {
              if (e.type === 'password') throw new Error('Tern fills passwords itself. Ask the user to click this field and use Touch ID.');
              if (e.tagName === 'SELECT') {
                const o = [...e.options].find(o => o.value === text || squash(o.text) === squash(text)) || [...e.options].find(o => o.text.toLowerCase().includes(text.toLowerCase()));
                if (!o) throw new Error('The list has no such option.');
                e.value = o.value; for (const t of ['input', 'change']) e.dispatchEvent(new Event(t, { bubbles: true })); return squash(o.text);
              }
              e.focus();
              const d = e.ownerDocument, plain = 'value' in e;
              if (!plain && !e.isContentEditable) throw new Error('That is not something to type in.');
              if (plain) { const n = e.value.length; try { e.setSelectionRange(add ? n : 0, n); } catch { if (!add) e.select?.(); } }
              else { const s = d.getSelection(); s.selectAllChildren(e); if (add) s.collapseToEnd(); }
              const want = (add && plain ? e.value : '') + text;
              if (!d.execCommand(text ? 'insertText' : 'delete', false, text) || (plain && e.value !== want)) {
                if (plain) { Object.getOwnPropertyDescriptor(Object.getPrototypeOf(e), 'value').set.call(e, want); for (const t of ['input', 'change']) e.dispatchEvent(new Event(t, { bubbles: true })); }
              }
              return squash(plain ? e.value : e.innerText);
            };
            const scrollIt = (to, ref) => {
              const mid = document.elementFromPoint(innerWidth / 2, innerHeight / 2); let s = document.scrollingElement;
              if (s.scrollHeight <= innerHeight + 2) for (let e = mid; e; e = e.parentElement) if (e.scrollHeight > e.clientHeight + 2 && /auto|scroll/.test(style(e).overflowY)) { s = e; break; }
              const step = s.clientHeight * .85; if (ref) byRef(ref).scrollIntoView({ block: 'center', behavior: 'instant' }); else s.scrollTo({ top: { up: s.scrollTop - step, down: s.scrollTop + step, top: 0, bottom: s.scrollHeight }[to], behavior: 'instant' });
              return Math.round(100 * s.scrollTop / Math.max(1, s.scrollHeight - s.clientHeight));
            };
            const main = () => { const m = document.querySelector('main, [role=main]'); return m && m.innerText.trim().length > 200 ? m : document.body; };
            const md = n => {
              if (n.nodeType === 3) return n.data.replace(/\s+/g, ' ');
              if (n.nodeType !== 1 || /^(script|style|noscript|template|svg|head|input|select|textarea)$/i.test(n.tagName)) return '';
              const s = style(n); if (s.display === 'none' || s.visibility === 'hidden') return '';
              const t = n.tagName, kids = () => [...(n.shadowRoot?.childNodes || []), ...n.childNodes].map(md).join('');
              if (/^H[1-6]$/.test(t)) return `\n\n${'#'.repeat(+t[1])} ${squash(kids(), 300)}\n\n`;
              if (t === 'A') { const k = squash(kids(), 300); return k && /^https?:/.test(n.href) ? `[${k}](${n.href})` : k; }
              if (t === 'IMG') return n.alt ? `[image: ${squash(n.alt)}]` : '';
              if (t === 'BR') return '\n'; if (t === 'PRE') return '\n\n```\n' + n.innerText + '\n```\n\n'; if (t === 'CODE') return '`' + n.innerText + '`';
              if (t === 'LI') return '\n- ' + kids().trim(); if (t === 'TR') return '\n| ' + [...n.cells].map(c => squash(md(c), 300)).join(' | ') + ' |';
              if (t === 'IFRAME') return doc(n)?.body ? md(doc(n).body) : '';
              return /^(block|flex|grid|list-item|table|flow-root)/.test(s.display) ? `\n${kids()}\n` : kids();
            };
            const tidy = t => t.replace(/[ \t]+\n/g, '\n').replace(/\n[ \t]+(?![-|])/g, '\n').replace(/\n{3,}/g, '\n\n').trim();

        """#
}
