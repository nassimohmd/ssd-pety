// SSD Pety phone page. Read-only: search, drives, folders, and where each
// drive is. Pages: #/ (home and search), #/drives, #/d/<drive id>/<path>.
'use strict';

const app = document.getElementById('app');
const state = { drives: [], byId: {}, serverTime: 0, clockSkew: 0, loadedAt: 0, error: '' };
const RECENT = 86400;          // unplugged in the last day: amber dot
const SPACE = 150e9;           // "Need space?" threshold

// ---------- small helpers ----------

function h(tag, attrs, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const kid of kids.flat()) {
    if (kid == null || kid === false) continue;
    el.append(kid instanceof Node ? kid : document.createTextNode(String(kid)));
  }
  return el;
}

const PATHS = {
  search: ['M11 4.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13z', 'M16 16l4 4'],
  chev: ['M9 6l6 6-6 6'],
  back: ['M15 5l-7 7 7 7'],
  x: ['M7 7l10 10M17 7L7 17'],
  folder: ['M3 7.5A1.5 1.5 0 0 1 4.5 6H9l2 2h8.5A1.5 1.5 0 0 1 21 9.5v8a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 17.5z'],
};
function icon(name, size = 16, width = 2) {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  for (const [k, v] of Object.entries({ width: size, height: size, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor',
    'stroke-width': width, 'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true' })) svg.setAttribute(k, v);
  for (const d of PATHS[name]) {
    const p = document.createElementNS(ns, 'path');
    p.setAttribute('d', d);
    svg.append(p);
  }
  return svg;
}

// replaceChildren that skips empty parts (null would show as text).
function fill(el, ...kids) {
  el.replaceChildren(...kids.flat().filter((k) => k != null && k !== false));
}

const nowTs = () => Math.floor(Date.now() / 1000) + state.clockSkew;

function ago(t) {
  if (!t) return 'never';
  const s = Math.max(0, nowTs() - t);
  if (s < 60) return 'just now';
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) { const n = Math.floor(s / 3600); return n === 1 ? '1 hour ago' : `${n} hours ago`; }
  if (s < 2 * 86400) return 'yesterday';
  if (s < 14 * 86400) return `${Math.floor(s / 86400)} days ago`;
  if (s < 60 * 86400) return `${Math.floor(s / (7 * 86400))} weeks ago`;
  if (s < 365 * 86400) { const n = Math.floor(s / (30 * 86400)); return n === 1 ? '1 month ago' : `${n} months ago`; }
  return 'over a year ago';
}

function bytes(n) {
  if (!n || n < 0) return '0 KB';
  const units = [['TB', 1e12], ['GB', 1e9], ['MB', 1e6], ['KB', 1e3]];
  for (const [u, v] of units) {
    if (n >= v) { const x = n / v; return `${x < 10 ? x.toFixed(1).replace(/\.0$/, '') : Math.round(x)} ${u}`; }
  }
  return '1 KB';
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
function day(t) {
  if (!t) return '';
  const d = new Date(t * 1000), n = new Date(nowTs() * 1000);
  if (d.toDateString() === n.toDateString()) return 'today';
  const s = `${d.getDate()} ${MONTHS[d.getMonth()]}`;
  return d.getFullYear() === n.getFullYear() ? s : `${s} ${d.getFullYear()}`;
}
function clock(t) {
  const d = new Date(t * 1000);
  return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
}
const plural = (n, one, many) => `${n.toLocaleString()} ${n === 1 ? one : (many || one + 's')}`;

function fsName(t) {
  return ({ exfat: 'exFAT', apfs: 'APFS', hfs: 'Mac OS Ext.', msdos: 'FAT32', ntfs: 'NTFS' })[(t || '').toLowerCase()] || (t || '—').toUpperCase();
}

const free = (d) => Math.max(0, d.capacity - d.used);
const usedPct = (d) => d.capacity > 0 ? Math.min(100, Math.round((d.used / d.capacity) * 100)) : 0;
const plugged = (d) => d.state === 'plugged';
const macName = (d) => d.mac || 'another Mac';

function dotClass(d) {
  if (plugged(d)) return 'dot green';
  return nowTs() - d.lastSeenAt < RECENT ? 'dot amber' : 'dot';
}

// "In Shahin’s MacBook Pro" or "Last seen 2 hours ago on Nassim’s MacBook Pro"
function whereText(d, short) {
  if (plugged(d)) return `In ${macName(d)}${d.asleep ? ' (asleep)' : ''}`;
  return short ? `${cap(ago(d.lastSeenAt))} · ${macName(d)}` : `Last seen ${ago(d.lastSeenAt)} on ${macName(d)}`;
}
const cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);

function bar(pct) {
  const fill = h('span');
  fill.style.width = `${pct}%`;
  return h('div', { class: 'bar', 'aria-hidden': 'true' }, fill);
}

// ---------- data ----------

class Locked extends Error {}

async function get(url) {
  const r = await fetch(url, { credentials: 'same-origin', cache: 'no-store' });
  if (r.status === 401) throw new Locked();
  if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || 'The server didn’t answer.');
  const data = await r.json();
  if (data.serverTime) state.clockSkew = data.serverTime - Math.floor(Date.now() / 1000);
  return data;
}

async function loadDrives() {
  const data = await get('api/drives');
  state.drives = data.drives;
  state.byId = Object.fromEntries(data.drives.map((d) => [d.id, d]));
  state.loadedAt = nowTs();
  state.error = '';
}

// ---------- shared pieces ----------

function header(title, sub, back) {
  return h('header', { class: back ? 'head with-back' : 'head' },
    back && h('a', { class: 'back', href: back.href }, icon('back', 20), back.label),
    h('h1', {}, title),
    sub && h('div', { class: 'sub' }, sub));
}

function driveRow(d, short) {
  return h('a', { class: 'row', href: `#/d/${encodeURIComponent(d.id)}/` },
    h('span', { class: dotClass(d) }),
    h('div', { class: 'main' },
      h('div', { class: 'title' }, d.name),
      h('div', { class: 'line' }, plugged(d) && !short ? `${whereText(d)} · up to date` : whereText(d, short))),
    h('div', { class: 'right' }, `${bytes(free(d))} free`, bar(usedPct(d))),
    h('span', { class: 'chev' }, icon('chev', 14)));
}

function section(title, link) {
  return h('div', { class: 'section' }, h('h2', {}, title), link && h('a', { href: link.href }, link.label));
}

function banner() {
  return state.error ? h('div', { class: 'banner', role: 'status' }, state.error) : null;
}

// ---------- home and search ----------

let searchBox = null;       // kept between renders so typing isn't interrupted
let searchTimer = 0;
let searchSeq = 0;

function homeShell() {
  const input = h('input', {
    type: 'search', placeholder: 'Search every folder on every drive', 'aria-label': 'Search folders',
    autocomplete: 'off', autocorrect: 'off', autocapitalize: 'off', spellcheck: 'false', enterkeyhint: 'search',
  });
  const clear = h('button', { class: 'icon-btn', type: 'button', 'aria-label': 'Clear search', hidden: true },
    icon('x', 16));
  const body = h('div');
  input.addEventListener('input', () => {
    clear.hidden = !input.value;
    const q = input.value.trim();
    history.replaceState(null, '', q ? `#/s/${encodeURIComponent(q)}` : '#/');
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => renderHomeBody(body, q), q ? 180 : 0);
  });
  clear.addEventListener('click', () => { input.value = ''; input.dispatchEvent(new Event('input')); input.focus(); });
  const sub = h('span');
  const el = h('div', {},
    header('SSD Pety', sub),
    h('label', { class: 'search' }, icon('search', 18), input, clear),
    body);
  return { el, input, clear, body, sub };
}

function renderHome(q) {
  if (!searchBox || !app.contains(searchBox.el)) {
    searchBox = homeShell();
    fill(app, searchBox.el);
  }
  if (searchBox.input.value.trim() !== q) {
    searchBox.input.value = q;
    searchBox.clear.hidden = !q;
  }
  renderHomeBody(searchBox.body, q);
}

function updateSub() {
  if (!searchBox) return;
  fill(searchBox.sub, h('span', { class: 'dot small green' }),
    `Updated ${ago(state.loadedAt)} · ${plural(state.drives.length, 'drive')}`);
}

async function renderHomeBody(body, q) {
  updateSub();
  if (q) return renderResults(body, q);
  const drives = state.drives;
  const now = drives.filter(plugged);
  const recent = drives.filter((d) => !plugged(d)).sort((a, b) => b.lastSeenAt - a.lastSeenAt).slice(0, 3);
  const roomy = drives.filter((d) => free(d) >= SPACE).length;
  fill(body, 
    banner(),
    section('Plugged in now'),
    h('div', { class: 'card' }, now.length ? now.map((d) => driveRow(d)) : h('div', { class: 'empty' }, 'No drive is plugged in right now.')),
    section('Recently unplugged', { href: '#/drives', label: 'All drives' }),
    h('div', { class: 'card' }, recent.length ? recent.map((d) => driveRow(d)) : h('div', { class: 'empty' }, 'Nothing yet.')),
    section('Need space?'),
    h('div', { class: 'card' },
      h('a', { class: 'row', href: '#/drives/space' },
        h('div', { class: 'main plain' }, 'Drives with 150 GB or more free'),
        h('div', { class: 'right' }, String(roomy)),
        h('span', { class: 'chev' }, icon('chev', 14)))));
}

async function renderResults(body, q) {
  const seq = ++searchSeq;
  let data;
  try {
    data = await get(`api/search?q=${encodeURIComponent(q)}`);
  } catch (e) {
    if (e instanceof Locked) return showPin();
    if (seq === searchSeq) fill(body, h('div', { class: 'banner', role: 'status' }, e.message));
    return;
  }
  if (seq !== searchSeq) return;   // a newer search is on its way
  if (!data.hits.length) {
    fill(body, h('p', { class: 'count' }, `No folders match “${q}”.`));
    return;
  }
  const groups = new Map();
  for (const hit of data.hits) {
    if (!groups.has(hit.drive)) groups.set(hit.drive, []);
    groups.get(hit.drive).push(hit);
  }
  const shown = data.hits.length;
  const head = data.total > shown
    ? `Best ${shown} of ${plural(data.total, 'folder')}`
    : `${plural(data.total, 'folder')} on ${plural(groups.size, 'drive')}`;
  const out = [h('p', { class: 'count' }, head)];
  for (const [id, hits] of groups) {
    const d = state.byId[id];
    if (!d) continue;
    const where = plugged(d) ? `· in ${macName(d)} now` : `· last seen ${ago(d.lastSeenAt)} on ${macName(d)}`;
    out.push(h('div', { class: 'group' }, h('span', { class: dotClass(d) }), h('strong', {}, d.name), h('span', {}, where)));
    const card = h('div', { class: 'card' });
    const first = hits.slice(0, 5), rest = hits.slice(5);
    card.append(...first.map((x) => hitRow(d, x)));
    if (rest.length) {
      const more = h('button', { class: 'more', type: 'button' }, `Show ${rest.length} more`);
      more.addEventListener('click', () => more.replaceWith(...rest.map((x) => hitRow(d, x))));
      card.append(more);
    }
    out.push(card);
  }
  fill(body, ...out);
}

function hitRow(d, hit) {
  const parts = hit.path.split('/');
  const name = parts.pop();
  const parent = parts.length ? `${d.name} › ${parts.join(' › ')}` : d.name;
  return h('a', { class: 'row hit', href: `#/d/${encodeURIComponent(d.id)}/${encodePath(hit.path)}` },
    h('span', { class: 'folder-icon' }, icon('folder', 18, 1.8)),
    h('div', { class: 'main' }, h('div', { class: 'title' }, name), h('div', { class: 'line' }, parent)),
    h('div', { class: 'right' }, bytes(hit.size), h('span', {}, day(hit.changed))));
}

const encodePath = (p) => p.split('/').map(encodeURIComponent).join('/');

// ---------- all drives ----------

function renderDrives(filter) {
  const all = [...state.drives].sort((a, b) => (plugged(b) - plugged(a)) || (b.lastSeenAt - a.lastSeenAt));
  const lists = {
    '': all,
    plugged: all.filter(plugged),
    space: all.filter((d) => free(d) >= SPACE).sort((a, b) => free(b) - free(a)),
  };
  const chip = (key, label) => h('button', {
    class: 'chip', type: 'button', 'aria-pressed': String(filter === key),
    onclick: () => location.replace(`#/drives${key ? '/' + key : ''}`),
  }, `${label} ${lists[key].length}`);
  const list = lists[filter] || all;
  searchBox = null;
  fill(app, 
    header('Drives', null, { href: '#/', label: 'Home' }),
    h('div', { class: 'chips', role: 'group', 'aria-label': 'Show' },
      chip('', 'All'), chip('plugged', 'Plugged in'), chip('space', '150 GB free')),
    banner(),
    h('div', { class: 'card' }, list.length ? list.map((d) => driveRow(d, true)) : h('div', { class: 'empty' }, 'No drives here.')));
}

// ---------- one drive ----------

async function renderDrive(id, path) {
  searchBox = null;
  let data;
  try {
    data = await get(`api/folders?drive=${encodeURIComponent(id)}&path=${encodeURIComponent(path)}`);
  } catch (e) {
    if (e instanceof Locked) return showPin();
    fill(app, header('Drive', null, { href: '#/', label: 'Home' }), h('div', { class: 'banner', role: 'status' }, e.message));
    return;
  }
  const d = data.drive;
  state.byId[d.id] = d;
  const status = plugged(d)
    ? [whereText(d), `Plugged in ${day(d.pluggedAt) === 'today' ? 'at ' + clock(d.pluggedAt) : 'on ' + day(d.pluggedAt)} · up to date`]
    : [`Last seen ${ago(d.lastSeenAt)}`, `on ${macName(d)}`];
  const parts = path ? path.split('/') : [];
  const crumbs = [h(parts.length ? 'a' : 'span', parts.length ? { href: `#/d/${encodeURIComponent(d.id)}/` } : { class: 'here' }, d.name)];
  parts.forEach((p, i) => {
    crumbs.push(h('span', { 'aria-hidden': 'true' }, '›'));
    const last = i === parts.length - 1;
    crumbs.push(last ? h('span', { class: 'here' }, p)
      : h('a', { href: `#/d/${encodeURIComponent(d.id)}/${encodePath(parts.slice(0, i + 1).join('/'))}` }, p));
  });
  const backHref = parts.length ? `#/d/${encodeURIComponent(d.id)}/${encodePath(parts.slice(0, -1).join('/'))}` : '#/';
  const backLabel = parts.length > 1 ? parts[parts.length - 2] : (parts.length ? d.name : 'Home');
  const folders = data.folders.sort((a, b) => a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' }));
  fill(app, 
    header(parts.length ? parts[parts.length - 1] : d.name, null, { href: backHref, label: backLabel }),
    h('div', { class: 'card' },
      h('div', { class: 'status' }, h('span', { class: dotClass(d) }),
        h('div', {}, h('div', { class: 'title' }, status[0]), h('div', { class: 'line' }, status[1]))),
      !parts.length && h('div', { class: 'stats' },
        h('div', {}, h('b', {}, bytes(free(d))), h('span', {}, `free of ${bytes(d.capacity)}`)),
        h('div', {}, h('b', {}, d.folderCount.toLocaleString()), h('span', {}, 'folders')),
        h('div', {}, h('b', {}, fsName(d.fsType)), h('span', {}, 'format')))),
    h('nav', { class: 'crumbs', 'aria-label': 'Folder path' }, crumbs),
    h('div', { class: 'card' }, folders.length ? folders.map((f) =>
      h('a', { class: 'row folder', href: `#/d/${encodeURIComponent(d.id)}/${encodePath(f.path)}` },
        h('span', { class: 'folder-icon' }, icon('folder', 20, 1.8)),
        h('div', { class: 'main' }, h('div', { class: 'title' }, f.name),
          h('div', { class: 'line' }, `${f.inside ? plural(f.inside, 'folder') : 'No folders'} · ${day(f.changed)}`)),
        h('div', { class: 'right' }, bytes(f.size)),
        h('span', { class: 'chev' }, icon('chev', 14))))
      : h('div', { class: 'empty' }, 'No folders inside.')),
    h('p', { class: 'note' }, 'Folders only: file names aren’t listed.'));
  window.scrollTo(0, 0);
}

// ---------- PIN ----------

function showPin() {
  searchBox = null;
  const input = h('input', { id: 'pin', type: 'password', inputmode: 'numeric', pattern: '[0-9]*', autocomplete: 'current-password', maxlength: '12', required: true });
  const error = h('p', { class: 'error', role: 'alert' });
  const button = h('button', { type: 'submit' }, 'Open');
  const form = h('form', {}, h('label', { for: 'pin' }, 'Team PIN'), input, error, button);
  form.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    button.disabled = true;
    error.textContent = '';
    try {
      const r = await fetch('api/unlock', { method: 'POST', credentials: 'same-origin', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ pin: input.value }) });
      if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || 'Try again.');
      await start();
    } catch (e) {
      error.textContent = e.message;
      input.select();
    } finally {
      button.disabled = false;
    }
  });
  fill(app, h('section', { class: 'pin' },
    h('img', { src: 'icon-180.png', alt: '' }),
    h('h1', {}, 'SSD Pety'),
    h('p', {}, 'Enter the team PIN to see the drives.'),
    form,
    h('p', { class: 'small' }, 'This phone remembers it for 6 months.', h('br'), 'Ask whoever runs the server if you don’t have it.')));
  input.focus();
}

// ---------- routing ----------

function route() {
  const hash = location.hash.replace(/^#/, '') || '/';
  if (hash.startsWith('/d/')) {
    const rest = hash.slice(3);
    const slash = rest.indexOf('/');
    const id = decodeURIComponent(slash < 0 ? rest : rest.slice(0, slash));
    const path = slash < 0 ? '' : rest.slice(slash + 1).split('/').filter(Boolean).map(decodeURIComponent).join('/');
    return renderDrive(id, path);
  }
  if (hash.startsWith('/drives')) return renderDrives(hash.split('/')[2] || '');
  const q = hash.startsWith('/s/') ? decodeURIComponent(hash.slice(3)) : '';
  return renderHome(q);
}

async function refresh() {
  try {
    await loadDrives();
  } catch (e) {
    if (e instanceof Locked) return showPin();
    state.error = 'Can’t reach the server right now. Showing what was loaded before.';
  }
  // Re-draw lists, but never under someone's fingers while they type a search.
  const hash = location.hash || '#/';
  if (hash === '#/' || hash === '#' || hash.startsWith('#/drives')) route();
  else updateSub();
}

async function start() {
  try {
    await loadDrives();
  } catch (e) {
    if (e instanceof Locked) return showPin();
    fill(app, header('SSD Pety'), h('div', { class: 'banner', role: 'status' }, e.message));
    return;
  }
  route();
}

window.addEventListener('hashchange', route);
document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
setInterval(() => { if (!document.hidden) refresh(); }, 30000);
start();
