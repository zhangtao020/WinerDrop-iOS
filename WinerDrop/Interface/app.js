'use strict';

const el = id => document.getElementById(id);
let savedAddress = '';
let connecting = false;
let online = false;
let busy = false;
let previousPhase = '';
let startedAt = 0;
let inbox = [];
// Share IDs already answered (接收/稍后) in this page session: never prompt for them twice.
const answered = new Set();
let arrival = '';        // Share ID currently shown in the arrival sheet, '' when closed
let arrivalTimer = 0;

function size(bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB'];
  let unit = 0;
  while (bytes >= 1024 && unit < units.length - 1) { bytes /= 1024; unit++; }
  return `${Number(bytes.toFixed(1))} ${units[unit]}`;
}

function feedback(message = '', error = false) {
  el('feedback').textContent = message;
  el('feedback').classList.toggle('error', error);
  el('feedback').hidden = !message;
}

function command(action, value = '') {
  const bridge = window.webkit?.messageHandlers?.drop;
  if (!bridge) {
    feedback('请在 WinerDrop App 内操作。', true);
    return false;
  }
  bridge.postMessage({ action, value });
  return true;
}

function controls() {
  el('scan').disabled = el('address').disabled = connecting;
  el('connect').disabled = connecting || !el('address').value.trim();
  const previous = savedAddress && el('address').value === savedAddress;
  el('connect').textContent = connecting ? '连接中…' : previous ? '重新连接' : '连接';
  el('disconnect').disabled = busy;
  el('pick').disabled = busy || !online;
  for (const button of el('files').querySelectorAll('button')) button.disabled = busy || !online;
}

function requestConnection(address) {
  if (!address || connecting || el('home').hidden) return;
  if (!command('connect', address)) return;
  // Block duplicate input until the native bridge reports the result.
  connecting = true;
  controls();
}

el('manual').addEventListener('submit', event => {
  event.preventDefault();
  requestConnection(el('address').value.trim());
});
el('address').addEventListener('input', () => {
  el('entryLabel').textContent = '电脑地址';
  savedAddress = '';
  feedback();
  controls();
});
for (const id of ['scan', 'disconnect', 'pick', 'cancel', 'save', 'discard']) {
  el(id).addEventListener('click', () => command(id));
}

function showInbox(items) {
  el('empty').hidden = items.length !== 0;
  const list = el('files');
  list.replaceChildren();
  for (const { id, name, size: bytes } of items) {
    const row = document.createElement('li');
    const details = document.createElement('div');
    details.dir = 'auto';
    details.textContent = name;
    const label = document.createElement('small');
    label.textContent = size(bytes);
    details.append(label);
    const accept = document.createElement('button');
    accept.type = 'button';
    accept.textContent = '接收';
    accept.setAttribute('aria-label', `接收 ${name}，${size(bytes)}`);
    accept.addEventListener('click', () => command('receive', id));
    row.append(details, accept);
    list.append(row);
  }
}

// AirDrop-style arrival sheet. Native keeps sending the whole inbox; only unseen share IDs prompt.
function refreshArrival() {
  const item = inbox.find(entry => entry.id === arrival);
  if (!item) return;
  const more = inbox.filter(entry => entry.id !== arrival && !answered.has(entry.id)).length;
  el('arrivalMeta').textContent = `${size(item.size)} · 来自电脑` + (more > 0 ? ` · 另有 ${more} 个文件待接收` : '');
}

function showArrival(item) {
  clearTimeout(arrivalTimer);
  arrival = item.id;
  el('arrivalFile').textContent = item.name;
  refreshArrival();
  const box = el('arrival');
  box.classList.remove('closing');
  // Toggle display so the CSS entrance animation restarts for every arrival.
  box.hidden = true;
  void box.offsetWidth;
  box.hidden = false;
  el('arrivalSheet').focus({preventScroll: true});
}

function closeArrival() {
  if (!arrival) return;
  arrival = '';
  const box = el('arrival');
  box.classList.add('closing');
  clearTimeout(arrivalTimer);
  arrivalTimer = setTimeout(() => {
    box.classList.remove('closing');
    box.hidden = true;
  }, 200);
}

function announceArrival() {
  // Only while connected, idle and on the workspace; one sheet per batch of new files.
  if (arrival || !online || busy || !el('home').hidden) return;
  const fresh = inbox.filter(item => !answered.has(item.id));
  if (!fresh.length) return;
  showArrival(fresh[0]);
}

function answerArrival(receive) {
  if (!arrival) return;
  const id = arrival;
  // 稍后 also settles the rest of the batch: they stay in the list, but do not pop again.
  for (const item of inbox) answered.add(item.id);
  closeArrival();
  if (receive) command('receive', id);
}

el('arrivalAccept').addEventListener('click', () => answerArrival(true));
el('arrivalLater').addEventListener('click', () => answerArrival(false));
el('arrivalScrim').addEventListener('click', () => answerArrival(false));
el('arrival').addEventListener('keydown', event => {
  if (event.key === 'Escape') {
    event.preventDefault();
    answerArrival(false);
  } else if (event.key === 'Tab') {
    const accept = el('arrivalAccept');
    const later = el('arrivalLater');
    const active = document.activeElement;
    // Keep keyboard focus inside the sheet while it is open.
    if (event.shiftKey && (active === accept || active === el('arrivalSheet'))) {
      event.preventDefault();
      later.focus();
    } else if (!event.shiftKey && active === later) {
      event.preventDefault();
      accept.focus();
    }
  }
});

function progress({ phase, bytes, total }) {
  if (!busy || !el('verified').hidden) return;
  if (previousPhase !== phase) {
    startedAt = performance.now();
    previousPhase = phase;
  }
  let text = `${phase} · ${size(bytes)} / ${size(total)}`;
  const seconds = (performance.now() - startedAt) / 1000;
  if (seconds > 0.5 && bytes > 0 && bytes < total && ['发送中', '接收中'].includes(phase)) {
    const rate = bytes / seconds;
    text += ` · ${size(rate)}/s · 约 ${Math.ceil((total - bytes) / rate)} 秒`;
  }
  el('phase').textContent = text;
  if (total && phase !== '电脑正在校验') el('bar').value = 100 * bytes / total;
  else el('bar').removeAttribute('value');
}

// The app supplies only metadata through callAsyncJavaScript; file bytes never enter the web view.
window.dropEvent = (event, data = {}) => {
  switch (event) {
    case 'home':
      connecting = busy = online = false;
      savedAddress = data.address;
      el('home').hidden = false;
      el('workspace').hidden = el('disconnect').hidden = true;
      el('address').value = data.address;
      el('entryLabel').textContent = data.address ? '上次连接的电脑' : '或手动输入电脑地址';
      inbox = [];
      closeArrival();
      showInbox([]);
      feedback();
      break;
    case 'address':
      // Only a validated scanner result comes here. 'home' may contain a saved address.
      if (connecting || el('home').hidden) return;
      savedAddress = '';
      el('address').value = data.address;
      el('entryLabel').textContent = '扫码得到的电脑地址';
      requestConnection(data.address);
      break;
    case 'connecting':
      connecting = true;
      el('address').value = data.address;
      feedback('正在连接电脑…');
      el('feedback').scrollIntoView({block: 'nearest'});
      break;
    case 'failed':
      connecting = false;
      feedback(data.message, true);
      el('feedback').scrollIntoView({block: 'nearest'});
      break;
    case 'connected':
      connecting = busy = false;
      el('home').hidden = el('result').hidden = el('transfer').hidden = true;
      el('disconnect').hidden = el('workspace').hidden = false;
      el('endpoint').textContent = data.address;
      window.scrollTo(0, 0);
      break;
    case 'inbox':
    case 'offline':
      online = event === 'inbox';
      el('offline').hidden = online;
      el('status').textContent = online ? '已连接' : '连接中断';
      el('status').classList.toggle('lost', !online);
      if (online) {
        inbox = Array.isArray(data.items) ? data.items : [];
        showInbox(inbox);
        // The computer withdrew the share or someone else downloaded it: drop its prompt.
        if (arrival && !inbox.some(item => item.id === arrival)) closeArrival();
        // A sheet that is still open picks up the count of files that arrived meanwhile.
        refreshArrival();
        announceArrival();
      } else {
        // Connection lost: hide without answering, so the same file is offered again on reconnect.
        closeArrival();
      }
      break;
    case 'start':
      busy = true;
      previousPhase = '';
      closeArrival();
      el('result').hidden = el('verified').hidden = true;
      el('transfer').hidden = el('running').hidden = false;
      el('filename').textContent = data.name;
      el('phase').textContent = '正在准备…';
      el('bar').removeAttribute('value');
      el('transfer').scrollIntoView({block: 'nearest'});
      break;
    case 'progress':
      progress(data);
      return;
    case 'verified':
      el('running').hidden = true;
      el('verified').hidden = false;
      el('verifiedInfo').textContent = `${size(data.size)} · SHA-256 校验一致，请选择保存位置。`;
      break;
    case 'done':
    case 'issue':
      busy = false;
      el('transfer').hidden = true;
      el('result').textContent = data.message;
      el('result').hidden = false;
      el('result').classList.toggle('error', event === 'issue');
      // Files that arrived during the transfer are offered now that the page is idle again.
      announceArrival();
      break;
  }
  controls();
};
