// Panels (item 191, stand-in until the shared panels.js / panels.css of the Delivery Board exists; same idea, swap it in then).
// <section class="pn" data-panel="id"><header class="pn-hd"><span class="pn-t">Title</span><button class="pn-fold"></button></header>
// <div class="pn-bd">...</div></section> inside columns <div class="pn-col" data-col="side|main">.
// Drag a panel by its header onto another panel (it goes before it) or onto an empty part of a column (it goes last).
// The chevron folds it. Order and folds are remembered in localStorage under the key given to Panels.init(key).
window.Panels = (function () {
  function init(key) {
    const cols = [...document.querySelectorAll('.pn-col')];
    const all = () => [...document.querySelectorAll('.pn')];
    const save = () => {
      const s = { cols: {}, folded: all().filter(p => p.classList.contains('folded')).map(p => p.dataset.panel) };
      for (const c of cols) s.cols[c.dataset.col] = [...c.querySelectorAll(':scope > .pn')].map(p => p.dataset.panel);
      localStorage.setItem(key, JSON.stringify(s));
    };
    try {
      const s = JSON.parse(localStorage.getItem(key) || 'null');
      if (s) {
        for (const c of cols) for (const id of (s.cols[c.dataset.col] || [])) { const p = document.querySelector(`.pn[data-panel="${id}"]`); if (p) c.appendChild(p); }
        for (const id of s.folded || []) { const p = document.querySelector(`.pn[data-panel="${id}"]`); if (p) p.classList.add('folded'); }
      }
    } catch (e) {}
    let drag = null;
    for (const p of all()) {
      const hd = p.querySelector('.pn-hd');
      hd.draggable = true;
      hd.addEventListener('dragstart', e => { drag = p; p.classList.add('dragging'); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', p.dataset.panel); });
      hd.addEventListener('dragend', () => { if (drag) drag.classList.remove('dragging'); drag = null; document.querySelectorAll('.pn-over').forEach(x => x.classList.remove('pn-over')); save(); });
      p.querySelector('.pn-fold').addEventListener('click', e => { e.stopPropagation(); p.classList.toggle('folded'); save(); });
      p.addEventListener('dragover', e => { if (!drag || drag === p) return; e.preventDefault(); e.stopPropagation(); p.classList.add('pn-over'); });
      p.addEventListener('dragleave', () => p.classList.remove('pn-over'));
      p.addEventListener('drop', e => { if (!drag || drag === p) return; e.preventDefault(); e.stopPropagation(); p.classList.remove('pn-over'); p.parentNode.insertBefore(drag, p); save(); });
    }
    for (const c of cols) {
      c.addEventListener('dragover', e => { if (drag) e.preventDefault(); });
      c.addEventListener('drop', e => { if (!drag) return; e.preventDefault(); c.appendChild(drag); save(); });
    }
    return { reset() { localStorage.removeItem(key); location.reload(); } };
  }
  return { init };
})();
