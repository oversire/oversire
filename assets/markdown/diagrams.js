// Mermaid diagrams and the folded Technical plan of the OverSire Markdown view.
// The view loads mermaid.min.js only when a page has a mermaid block (message "mermaid").
(function () {
  const post = (name, body) => { try { window.webkit.messageHandlers[name].postMessage(body); } catch (e) {} };
  const dark = window.matchMedia('(prefers-color-scheme: dark)');
  let asked = false, seq = 0, gen = 0;

  const vars = () => dark.matches ? {
    darkMode: true, background: '#15161A', primaryColor: '#23252B', primaryBorderColor: '#4A4D57', primaryTextColor: '#E9EAEE',
    secondaryColor: '#1B1C21', tertiaryColor: '#1B1C21', lineColor: '#8D929C', textColor: '#E9EAEE',
    edgeLabelBackground: '#15161A', clusterBkg: '#1B1C21', clusterBorder: '#2E3037', noteBkgColor: '#2A2D36', noteTextColor: '#E9EAEE',
  } : {
    darkMode: false, background: '#FFFFFF', primaryColor: '#FFFFFF', primaryBorderColor: '#C9CDD4', primaryTextColor: '#16171A',
    secondaryColor: '#F3F4F6', tertiaryColor: '#F8F9FA', lineColor: '#5E636C', textColor: '#16171A',
    edgeLabelBackground: '#FFFFFF', clusterBkg: '#F8F9FA', clusterBorder: '#E2E4E8', noteBkgColor: '#FDF3DC', noteTextColor: '#16171A',
  };
  const font = '-apple-system, system-ui, sans-serif';
  function setup() {
    window.mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: 'base', fontFamily: font,
      themeVariables: Object.assign({ fontFamily: font, fontSize: '12.5px' }, vars()) });
  }

  const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  const expandIcon = '<svg width="12" height="12" viewBox="0 0 12 12" aria-hidden="true"><path d="M7 1.5H10.5V5M5 10.5H1.5V7M10.5 1.5L7 5M1.5 10.5L5 7" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg>';
  const warnIcon = '<svg width="14" height="14" viewBox="0 0 16 16" role="img" aria-label="Warning"><path d="M8 1.5 15 14H1z" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/><path d="M8 6v4M8 11.8v.4" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>';

  // A mermaid fence becomes a box with a toolbar. The diagram replaces the wait row when it is drawn.
  window.mermaidFence = function (md) {
    const fence = md.renderer.rules.fence;
    md.renderer.rules.fence = function (tokens, i, opts, env, self) {
      const t = tokens[i];
      if (t.info.trim().split(/\s+/)[0] !== 'mermaid') return fence(tokens, i, opts, env, self);
      return '<div class="mm" data-view="diagram" data-src="' + esc(t.content) + '">' +
        '<div class="mm-bar"><span class="mm-seg" role="group" aria-label="View of the diagram">' +
        '<button type="button" class="mm-d" aria-pressed="true">Diagram</button>' +
        '<button type="button" class="mm-s" aria-pressed="false">Source</button></span>' +
        '<button type="button" class="mm-x" aria-label="Open the diagram large" title="Open large">' + expandIcon + '</button></div>' +
        '<div class="mm-body"><div class="mm-wait" role="status"><span class="mm-spin"></span>Drawing the diagram…</div></div>' +
        '<pre class="mm-src" hidden><code>' + esc(t.content) + '</code></pre></div>\n';
    };
  };

  function showError(box, src, err) {
    const m = /line (\d+)/i.exec(String(err && err.message || err));
    const bad = m ? Number(m[1]) : 0;
    const lines = src.replace(/\n$/, '').split('\n').map((l, i) =>
      '<span class="mm-ln' + (i + 1 === bad ? ' mm-bad' : '') + '"><span class="mm-no">' + (i + 1) + '</span>' + esc(l) + '</span>').join('');
    const where = bad ? ' on line ' + bad : '';
    box.querySelector('.mm-body').innerHTML = '<div class="mm-err">' + warnIcon + '<span>The diagram has an error' + where +
      '. The source shows instead.</span></div><pre class="mm-lines"><code>' + lines + '</code></pre>';
    box.classList.add('mm-failed');
  }

  async function drawAll() {
    const mine = ++gen;
    for (const box of document.querySelectorAll('.mm')) {
      if (mine !== gen) return;
      const src = box.getAttribute('data-src') || '', id = 'mmd' + (++seq);
      box.classList.remove('mm-failed');
      try {
        const out = await window.mermaid.render(id, src);
        if (mine !== gen) return;
        box.querySelector('.mm-body').innerHTML = out.svg;
      } catch (e) {
        const left = document.getElementById('d' + id);
        if (left) left.remove();
        if (mine !== gen) return;
        showError(box, src, e);
      }
    }
    post('height', document.getElementById('root').getBoundingClientRect().height);
  }

  // Called by the view after the script loads.
  window.mermaidReady = function () { setup(); drawAll(); };

  dark.addEventListener('change', () => { if (window.mermaid) { setup(); drawAll(); } });

  document.addEventListener('click', e => {
    const box = e.target.closest('.mm');
    if (!box) return;
    if (e.target.closest('.mm-d, .mm-s')) {
      const src = !!e.target.closest('.mm-s');
      box.dataset.view = src ? 'source' : 'diagram';
      box.querySelector('.mm-d').setAttribute('aria-pressed', String(!src));
      box.querySelector('.mm-s').setAttribute('aria-pressed', String(src));
      box.querySelector('.mm-body').hidden = src;
      box.querySelector('.mm-src').hidden = !src;
    } else if (e.target.closest('.mm-x')) {
      const svg = box.querySelector('.mm-body svg');
      post('diagram', { svg: svg ? svg.outerHTML : '', source: box.getAttribute('data-src') || '' });
    }
  });

  // An h2 "Technical plan" and its section, up to the next h2, fold into a closed <details>.
  function foldPlan(root) {
    const h = Array.from(root.children).find(n => n.tagName === 'H2' && n.textContent.trim().toLowerCase() === 'technical plan');
    if (!h) return;
    const d = document.createElement('details'), s = document.createElement('summary');
    d.className = 'plan';
    h.replaceWith(d);
    s.appendChild(h);
    d.appendChild(s);
    const body = document.createElement('div');
    d.appendChild(body);
    while (d.nextSibling && d.nextSibling.tagName !== 'H2') body.appendChild(d.nextSibling);
    const count = name => {
      let n = 0, on = false;
      for (const c of body.children) {
        if (c.tagName === 'H3') on = c.textContent.trim().toLowerCase() === name;
        else if (on) n += c.querySelectorAll(':scope > li, :scope > ul > li, :scope > ol > li').length;
      }
      return n;
    };
    const c = count('changes'), t = count('tests'), parts = [];
    if (c) parts.push(c + (c === 1 ? ' change' : ' changes'));
    if (t) parts.push(t + (t === 1 ? ' test' : ' tests'));
    if (parts.length) {
      const span = document.createElement('span');
      span.className = 'plan-count';
      span.textContent = parts.join(' · ');
      s.appendChild(span);
    }
  }

  // Called by the view after each render of the Markdown.
  window.afterRender = function (root) {
    gen++;
    foldPlan(root);
    if (!root.querySelector('.mm')) return;
    if (window.mermaid) { drawAll(); return; }
    if (!asked) { asked = true; post('mermaid', 1); }
  };
})();
