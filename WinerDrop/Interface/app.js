'use strict';

const el = id => document.getElementById(id);
let savedAddress = '';
let connecting = false;
let online = false;
let busy = false;
let previousPhase = '';
let startedAt = 0;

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
    return;
  }
  bridge.postMessage({ action, value });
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

el('manual').addEventListener('submit', event => {
  event.preventDefault();
  if (!el('connect').disabled) command('connect', el('address').value.trim());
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
      showInbox([]);
      feedback();
      break;
    case 'address':
      savedAddress = '';
      el('address').value = data.address;
      el('entryLabel').textContent = '请核对扫码得到的电脑地址';
      feedback();
      el('manual').scrollIntoView({block: 'nearest'});
      break;
    case 'connecting':
      connecting = true;
      el('address').value = data.address;
      feedback('正在连接电脑…');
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
      if (online) showInbox(data.items);
      break;
    case 'start':
      busy = true;
      previousPhase = '';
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
      break;
  }
  controls();
};
