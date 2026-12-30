import AppKit
import WebKit

/// An easel: a board to draw, write and place pictures on. It is a note with a different page.
enum Board {
    static func page(_ body: String) -> String {
        """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>:root { color-scheme: light dark; user-select: none; -webkit-user-select: none } body { margin: 0; overflow: hidden; font: 18px/1.4 -apple-system }
        svg { position: fixed; inset: 0; width: 100vw; height: 100vh; touch-action: none; background: radial-gradient(color-mix(in srgb, currentColor 16%, transparent) 1px, transparent 1px) 0 0 / 24px 24px }
        path, rect, ellipse { fill: none; stroke: currentColor; stroke-width: 3; stroke-linecap: round; stroke-linejoin: round } #all > * { cursor: grab } #all > .on { outline: 2px solid #0a84ff; outline-offset: 5px }
        foreignObject { overflow: visible } foreignObject div { width: max-content; max-width: 420px; min-width: 12px; outline: none; -webkit-user-select: text; white-space: pre-wrap }
        nav { position: fixed; bottom: 18px; left: 50%; transform: translateX(-50%); display: flex; gap: 2px; padding: 5px; border-radius: 13px; background: color-mix(in srgb, Canvas 88%, transparent); backdrop-filter: blur(20px); box-shadow: 0 4px 20px #0003, 0 0 0 .5px #0003 }
        nav button { all: unset; min-width: 32px; height: 32px; text-align: center; font-size: 15px; border-radius: 9px } nav button.on { background: color-mix(in srgb, currentColor 14%, transparent) }
        nav i { display: inline-block; width: 14px; height: 14px; border-radius: 9px; background: currentColor; vertical-align: -2px }</style>
        <svg><g id="all">\(body)</g></svg><nav></nav>
        """
    }

    static let script = #"""
        (() => {
          const NS = 'http://www.w3.org/2000/svg', svg = document.querySelector('svg'), all = document.getElementById('all'), nav = document.querySelector('nav');
          const make = (n, a, inside) => { const e = document.createElementNS(NS, n); set(e, a); inside?.append(e); return e; };
          const set = (e, a) => { for (const k in a) e.setAttribute(k, a[k]); };
          let tool = 'move', ink = 'currentColor', x = 0, y = 0, zoom = 1, held, picked, past = [], wait;

          const show = () => svg.setAttribute('viewBox', `${x} ${y} ${innerWidth / zoom} ${innerHeight / zoom}`);
          const at = e => [x + e.clientX / zoom, y + e.clientY / zoom];
          const send = () => { clearTimeout(wait); const c = all.cloneNode(true); c.querySelectorAll('.on').forEach(e => e.removeAttribute('class'));
            webkit.messageHandlers.note.postMessage({ text: c.innerHTML, title: (all.querySelector('div')?.innerText || '').trim().split('\n')[0] }); };
          const changed = () => { clearTimeout(wait); wait = setTimeout(send, 300); };
          const keep = () => { past.push(all.innerHTML); if (past.length > 40) past.shift(); };
          const pick = e => { picked?.classList.remove('on'); picked = e; e?.classList.add('on'); };
          const undo = () => { if (past.length) { pick(null); all.innerHTML = past.pop(); changed(); } };
          const place = e => (e.getAttribute('transform') || '').match(/-?[\d.]+/g)?.map(Number) || [0, 0];
          const drop = e => { if (e) { keep(); pick(null); e.remove(); changed(); } };

          const tools = { move: ['↖', 'Select (V)', 'v'], pen: ['✎', 'Pen (P)', 'p'], box: ['▢', 'Box (R)', 'r'], oval: ['◯', 'Oval (O)', 'o'], arrow: ['↗', 'Arrow (A)', 'a'], text: ['T', 'Text (T)', 't'] };
          const inks = ['currentColor', '#e5484d', '#f5a524', '#30a46c', '#0091ff', '#8e4ec6'];
          const draw = () => { nav.replaceChildren(
            ...Object.entries(tools).map(([k, [face, name]]) => button(face, name, tool === k, () => use(k))),
            ...inks.map(c => { const b = button('', c === 'currentColor' ? 'Ink' : 'Colour', ink === c, () => { ink = c; if (picked) { keep(); picked.style.color = c; changed(); } draw(); });
              b.append(document.createElement('i')); b.firstChild.style.background = c; return b; }),
            button('↶', 'Undo (⌘Z)', false, undo)); };
          const button = (face, name, on, act) => { const b = document.createElement('button'); b.textContent = face; b.title = name; b.ariaLabel = name; b.className = on ? 'on' : ''; b.onclick = act; return b; };
          const use = k => { tool = k; if (k !== 'move') pick(null); svg.style.cursor = k === 'move' ? 'default' : k === 'text' ? 'text' : 'crosshair'; draw(); };

          const write = (g, first) => { const d = g.querySelector('div'); d.contentEditable = 'plaintext-only'; d.focus();
            d.onblur = () => { d.removeAttribute('contenteditable'); d.onblur = null; if (!d.innerText.trim()) g.remove(); changed(); };
            if (!first) getSelection().selectAllChildren(d); };
          const text = (px, py) => { keep(); const g = make('g', { transform: `translate(${px} ${py})`, style: `color:${ink}` }, all), f = make('foreignObject', { width: 1, height: 1 }, g);
            f.append(document.createElement('div')); use('move'); write(g, true); };
          const picture = (file, px, py) => { const r = new FileReader(); r.onload = () => { const i = new Image(); i.onload = () => {
              // Large pictures are stored smaller, to keep the board quick.
              const s = Math.min(1, 1600 / Math.max(i.width, i.height)), c = document.createElement('canvas'); c.width = i.width * s; c.height = i.height * s; c.getContext('2d').drawImage(i, 0, 0, c.width, c.height);
              const href = s < 1 || r.result.length > 4e5 ? c.toDataURL('image/jpeg', .85) : r.result, w = Math.min(480, c.width);
              keep(); const g = make('g', { transform: `translate(${px} ${py})` }, all); make('image', { href, width: w, height: w * c.height / c.width }, g); pick(g); changed(); }; i.src = r.result; }; r.readAsDataURL(file); };

          svg.addEventListener('pointerdown', e => {
            if (e.button) return; const [px, py] = at(e), over = e.target.closest('#all > *');
            if (document.activeElement?.isContentEditable) { if (e.target === document.activeElement) return; document.activeElement.blur(); }
            if (tool === 'text') { e.preventDefault(); return text(px, py - 12); }
            svg.setPointerCapture(e.pointerId);
            const last = [e.clientX, e.clientY];
            if (tool === 'move') { pick(over); held = over ? { over, px, py, last, from: place(over), was: all.innerHTML } : { cx: last[0], cy: last[1], last, x, y }; return; }
            keep(); const g = make('g', { style: `color:${ink}` }, all), shape = make(tool === 'box' ? 'rect' : tool === 'oval' ? 'ellipse' : 'path', tool === 'box' ? { rx: 8 } : {}, g);
            held = { g, shape, px, py, last, dots: [[px, py]] };
          });
          const follow = e => {
            if (!held) return; const [qx, qy] = at(e), { px, py } = held; held.last = [e.clientX, e.clientY];
            if (held.over) { set(held.over, { transform: `translate(${held.from[0] + qx - px} ${held.from[1] + qy - py})` }); held.moved = true; }
            else if (!held.shape) { x = held.x - (e.clientX - held.cx) / zoom; y = held.y - (e.clientY - held.cy) / zoom; show(); }
            else { held.moved = true;
              if (tool === 'box') set(held.shape, { x: Math.min(px, qx), y: Math.min(py, qy), width: Math.abs(qx - px), height: Math.abs(qy - py) });
              else if (tool === 'oval') set(held.shape, { cx: (px + qx) / 2, cy: (py + qy) / 2, rx: Math.abs(qx - px) / 2, ry: Math.abs(qy - py) / 2 });
              else if (tool === 'arrow') { const a = Math.atan2(qy - py, qx - px), h = t => `${qx - 14 * Math.cos(a + t)} ${qy - 14 * Math.sin(a + t)}`; set(held.shape, { d: `M${px} ${py}L${qx} ${qy}M${h(.5)}L${qx} ${qy}L${h(-.5)}` }); }
              else { const d = held.dots; d.push([qx, qy]); const n = v => v.toFixed(1);
                // Curves through the middle of each step, so a line looks drawn and not jagged.
                set(held.shape, { d: `M${n(d[0][0])} ${n(d[0][1])}` + d.slice(1).map((p, i) => `Q${n(d[i][0])} ${n(d[i][1])} ${n((d[i][0] + p[0]) / 2)} ${n((d[i][1] + p[1]) / 2)}`).join('') }); } }
          };
          svg.addEventListener('pointermove', follow);
          svg.addEventListener('pointerup', e => {
            // On a busy Mac the last movements may never arrive, so where the pointer was let go counts as well.
            if (held && (e.clientX !== held.last[0] || e.clientY !== held.last[1])) follow(e);
            const h = held; held = null; if (!h) return;
            if (h.shape && !h.moved) { h.g.remove(); past.pop(); return; }
            if (h.over && h.moved) past.push(h.was);
            if (h.moved) changed();
            if (h.shape && tool !== 'pen') { use('move'); pick(h.g); }
          });
          svg.addEventListener('dblclick', e => { const g = e.target.closest('#all > *'); if (g?.querySelector('div')) { keep(); write(g); } else if (!g && tool === 'move') { const [px, py] = at(e); text(px, py - 12); } });
          svg.addEventListener('wheel', e => { e.preventDefault();
            if (e.ctrlKey || e.metaKey) { const [px, py] = at(e); zoom = Math.min(4, Math.max(.2, zoom * Math.exp(-e.deltaY / 120))); x = px - e.clientX / zoom; y = py - e.clientY / zoom; }
            else { x += e.deltaX / zoom; y += e.deltaY / zoom; } show(); }, { passive: false });
          addEventListener('keydown', e => {
            if (document.activeElement?.isContentEditable) { if (e.key === 'Escape') document.activeElement.blur(); return; }
            if (e.metaKey) { if (e.key === 'z' && !e.shiftKey) { e.preventDefault(); undo(); } return; }
            if (e.key === 'Backspace' || e.key === 'Delete') return drop(picked);
            if (e.key === 'Escape') return use('move');
            for (const k in tools) if (tools[k][2] === e.key) { e.preventDefault(); use(k); }
          });
          addEventListener('paste', e => { if (document.activeElement?.isContentEditable) return; e.preventDefault();
            const file = [...e.clipboardData.files].find(f => f.type.startsWith('image/')), words = e.clipboardData.getData('text/plain');
            const px = x + innerWidth / zoom / 3, py = y + innerHeight / zoom / 3;
            if (file) picture(file, px, py); else if (words) { text(px, py); document.activeElement.innerText = words; document.activeElement.blur(); } });
          addEventListener('dragover', e => e.preventDefault());
          addEventListener('drop', e => { e.preventDefault(); const f = [...e.dataTransfer.files].find(f => f.type.startsWith('image/')); if (f) picture(f, ...at(e)); });
          addEventListener('resize', show); addEventListener('pagehide', send); show(); draw();
        })()
        """#
}
