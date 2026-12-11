/*
 * Mail Insight - interatividade do painel (WHM e cPanel)
 *
 *  - desenha os gráficos a partir dos dados JSON embutidos na página:
 *      div.mi-chart[data-kind=bars|hbars] com um bloco script type=application/json dentro
 *  - tooltip nas colunas do gráfico
 *  - ordenação das tabelas ao clicar no cabeçalho (th[data-sort])
 *  - confirmação de ações (form[data-confirm]) e "marcar todos" (input[data-checkall])
 *
 * Sem bibliotecas externas.
 */
(function () {
  'use strict';

  var SVGNS = 'http://www.w3.org/2000/svg';
  var root = document.querySelector('.mi');
  var locale = (root && root.getAttribute('data-locale')) || 'pt-BR';
  var nf = new Intl.NumberFormat(locale);
  var pf = new Intl.NumberFormat(locale, { minimumFractionDigits: 1, maximumFractionDigits: 1 });

  function num(n) { return nf.format(n || 0); }
  function pct(part, total) { return total > 0 ? pf.format(part * 100 / total) + '%' : '0%'; }
  function short(n) {
    if (n >= 1e6) { return nf.format(Math.round(n / 1e5) / 10) + 'M'; }
    if (n >= 1e4) { return nf.format(Math.round(n / 100) / 10) + 'k'; }
    return nf.format(n);
  }
  function el(tag, attrs, parent) {
    var e = document.createElementNS(SVGNS, tag);
    for (var k in attrs) { if (attrs.hasOwnProperty(k)) { e.setAttribute(k, attrs[k]); } }
    if (parent) { parent.appendChild(e); }
    return e;
  }
  function html(tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) { e.className = cls; }
    if (text !== undefined) { e.textContent = text; }
    return e;
  }
  function niceMax(max) {
    var exp = Math.pow(10, Math.floor(Math.log10(Math.max(1, max))));
    var steps = [1, 2, 2.5, 5, 10];
    for (var i = 0; i < steps.length; i++) { if (steps[i] * exp >= max) { return Math.max(4, steps[i] * exp); } }
    return max;
  }

  // Coluna com topo arredondado (4px) e base reta, ancorada na linha de base
  function barPath(x, y, w, h, roundTop) {
    var r = roundTop ? Math.min(4, w / 2, h) : 0;
    if (r <= 0) { return 'M' + x + ',' + (y + h) + 'V' + y + 'H' + (x + w) + 'V' + (y + h) + 'Z'; }
    return 'M' + x + ',' + (y + h) + 'V' + (y + r) + 'Q' + x + ',' + y + ' ' + (x + r) + ',' + y +
      'H' + (x + w - r) + 'Q' + (x + w) + ',' + y + ' ' + (x + w) + ',' + (y + r) + 'V' + (y + h) + 'Z';
  }

  // ------------------------------------------------------------ colunas empilhadas por status
  function renderBars(box, d) {
    var series = d.series || [];
    var L = d.labels || {};
    var max = 0;
    series.forEach(function (p) { max = Math.max(max, p.delivered + p.failed + p.deferred); });
    if (!series.length || max === 0) { box.appendChild(html('div', 'chart-empty', L.empty || '')); return; }

    var legend = html('div', 'legend');
    [['ok', '✓ ' + L.delivered], ['bad', '✕ ' + L.failed], ['warn', '⏱ ' + L.deferred]].forEach(function (it) {
      var s = html('span'); var sw = html('i', 'sw sw-' + it[0]); s.appendChild(sw); s.appendChild(document.createTextNode(it[1])); legend.appendChild(s);
    });
    box.appendChild(legend);

    var W = 900, H = 240, padL = 48, padR = 8, padT = 10, padB = 26;
    var plotW = W - padL - padR, plotH = H - padT - padB;
    var n = series.length, slot = plotW / n;
    var barW = Math.max(2, Math.min(28, slot * 0.62));
    var top = niceMax(max);
    var svg = el('svg', { viewBox: '0 0 ' + W + ' ' + H, class: 'chart-bars', role: 'img', 'aria-label': L.aria || '' });

    for (var i = 0; i <= 4; i++) {
      var y = padT + plotH - plotH * i / 4;
      el('line', { class: 'grid', x1: padL, x2: W - padR, y1: y, y2: y }, svg);
      var t = el('text', { class: 'axis', x: padL - 6, y: y + 4, 'text-anchor': 'end' }, svg);
      t.textContent = short(top * i / 4);
    }

    var tip = html('div', 'chart-tip');
    tip.hidden = true;
    var every = Math.ceil(n / 12);
    series.forEach(function (p, idx) {
      var cx = padL + slot * idx + slot / 2, x = cx - barW / 2, yb = padT + plotH;
      var segs = [['seg-ok', p.delivered], ['seg-bad', p.failed], ['seg-warn', p.deferred]].filter(function (s) { return s[1] > 0; });
      segs.forEach(function (s, k) {
        var h = plotH * s[1] / top;
        var gap = k > 0 ? 2 : 0; // espaço de 2px entre segmentos
        yb -= h;
        el('path', { class: s[0], d: barPath(x, yb, barW, Math.max(1, h - gap), k === segs.length - 1) }, svg);
      });
      var text = p.label + ' — ' + L.delivered + ': ' + num(p.delivered) + ' · ' + L.failed + ': ' + num(p.failed) + ' · ' + L.deferred + ': ' + num(p.deferred);
      var hit = el('rect', { class: 'hit', x: padL + slot * idx, y: padT, width: slot, height: plotH }, svg);
      hit.addEventListener('mousemove', function (ev) {
        var r = box.getBoundingClientRect();
        tip.textContent = text; tip.hidden = false;
        var tx = ev.clientX - r.left + 12, ty = ev.clientY - r.top - 34;
        if (tx + tip.offsetWidth > r.width) { tx = ev.clientX - r.left - tip.offsetWidth - 12; }
        tip.style.left = tx + 'px'; tip.style.top = Math.max(0, ty) + 'px';
      });
      hit.addEventListener('mouseleave', function () { tip.hidden = true; });
      if (idx % every === 0 || idx === n - 1) {
        var lb = el('text', { class: 'axis', x: cx, y: H - 8, 'text-anchor': 'middle' }, svg);
        lb.textContent = p.label;
      }
    });
    el('line', { class: 'baseline', x1: padL, x2: W - padR, y1: padT + plotH, y2: padT + plotH }, svg);
    box.appendChild(svg);
    box.appendChild(tip);
  }

  // ------------------------------------------------------------ barras horizontais (uma cor)
  function renderHbars(box, d) {
    var rows = (d.rows || []).slice(0, d.limit || 10);
    if (!rows.length) { box.appendChild(html('div', 'chart-empty', d.empty || '')); return; }
    var total = 0, max = 1;
    rows.forEach(function (r) { total += r.value; max = Math.max(max, r.value); });
    var wrap = html('div', 'hbars');
    rows.forEach(function (r) {
      var row = html('div', 'hbar');
      row.title = r.label + ': ' + num(r.value);
      var lab = html('div', 'hbar-label');
      if (r.href) { var a = html('a', '', r.label); a.href = r.href; lab.appendChild(a); }
      else { lab.appendChild(document.createTextNode(r.label)); }
      if (r.sub) { lab.appendChild(document.createTextNode(' ')); lab.appendChild(html('small', '', r.sub)); }
      var track = html('div', 'hbar-track'), fill = html('div', 'hbar-fill');
      fill.style.width = (r.value > 0 ? Math.max(1.5, r.value * 100 / max) : 0) + '%';
      track.appendChild(fill);
      var val = html('div', 'hbar-val', num(r.value) + ' ');
      val.appendChild(html('small', '', pct(r.value, total)));
      row.appendChild(lab); row.appendChild(track); row.appendChild(val);
      wrap.appendChild(row);
    });
    box.appendChild(wrap);
  }

  document.querySelectorAll('.mi .mi-chart').forEach(function (box) {
    var src = box.querySelector('script[type="application/json"]');
    var data = {};
    try { data = JSON.parse(src ? src.textContent : '{}'); } catch (e) { return; }
    box.classList.add('chart');
    if (box.getAttribute('data-kind') === 'hbars') { renderHbars(box, data); } else { renderBars(box, data); }
  });

  // ------------------------------------------------------------ ordenação de tabelas
  function cellValue(td) {
    var v = td.getAttribute('data-v');
    if (v === null) { v = td.textContent.trim(); }
    var n = parseFloat(v);
    return (v !== '' && !isNaN(n) && /^-?[\d.]+$/.test(v)) ? n : v.toLowerCase();
  }
  document.querySelectorAll('.mi table.t th[data-sort]').forEach(function (th) {
    th.addEventListener('click', function () {
      var table = th.closest('table'), tbody = table.tBodies[0];
      var idx = Array.prototype.indexOf.call(th.parentNode.children, th);
      var dir = th.getAttribute('data-dir') === 'desc' ? 'asc' : 'desc';
      table.querySelectorAll('th[data-sort]').forEach(function (o) { o.removeAttribute('data-dir'); });
      th.setAttribute('data-dir', dir);
      var rows = Array.prototype.slice.call(tbody.rows);
      rows.sort(function (a, b) {
        var x = cellValue(a.cells[idx]), y = cellValue(b.cells[idx]);
        var c = (typeof x === 'number' && typeof y === 'number') ? x - y : String(x).localeCompare(String(y), locale);
        return dir === 'asc' ? c : -c;
      });
      rows.forEach(function (r) { tbody.appendChild(r); });
    });
  });

  // ------------------------------------------------------------ confirmações e "marcar todos"
  document.querySelectorAll('.mi form[data-confirm]').forEach(function (f) {
    f.addEventListener('submit', function (ev) { if (!window.confirm(f.getAttribute('data-confirm'))) { ev.preventDefault(); } });
  });
  document.querySelectorAll('.mi [data-checkall]').forEach(function (c) {
    c.addEventListener('change', function () {
      document.querySelectorAll('.mi input[name="' + c.getAttribute('data-checkall') + '"]').forEach(function (x) { x.checked = c.checked; });
    });
  });
})();
