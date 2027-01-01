'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// Exercise the bundled page's actual event handler, not the iOS camera or network stack.
const script = fs.readFileSync(path.resolve(__dirname, '../../WinerDrop/Interface/app.js'), 'utf8');
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

function fakeClassList() {
  const names = new Set();
  return {
    add: (...list) => list.forEach(name => names.add(name)),
    remove: (...list) => list.forEach(name => names.delete(name)),
    toggle: (name, force) => (force === undefined
      ? (names.has(name) ? names.delete(name) : names.add(name))
      : force ? names.add(name) : names.delete(name)),
    contains: name => names.has(name),
  };
}

function fakeElement(doc) {
  return {
    hidden: false, value: '', textContent: '', dir: '', type: '', disabled: false, offsetWidth: 0, children: [],
    classList: fakeClassList(), handlers: {},
    addEventListener(name, fn) { (this.handlers[name] ??= []).push(fn); },
    fire(name, event = {}) { for (const fn of this.handlers[name] ?? []) fn({ preventDefault() {}, ...event }); },
    click() { this.fire('click'); },
    append(...nodes) { this.children.push(...nodes); },
    replaceChildren(...nodes) { this.children = [...nodes]; },
    scrollIntoView() {}, focus() { doc.activeElement = this; }, setAttribute() {}, removeAttribute() {},
    querySelectorAll: () => [],
  };
}

function openPage(saved = '') {
  const commands = [];
  const elements = {};
  const document = { activeElement: null, getElementById: id => elements[id] ??= fakeElement(document), createElement: () => fakeElement(document) };
  const drop = { postMessage({ action, value }) { commands.push([action, value]); } };
  const window = { webkit: { messageHandlers: { drop } }, scrollTo() {} };
  vm.runInNewContext(script, { document, window, setTimeout, clearTimeout });
  // Initial hidden attributes as written in index.html.
  for (const id of ['workspace', 'disconnect', 'transfer', 'verified', 'result', 'offline', 'feedback', 'arrival']) el(id).hidden = true;
  window.dropEvent('home', { address: saved });
  return { ui: elements, commands, emit: window.dropEvent, document };
  function el(id) { return document.getElementById(id); }
}

function connected(saved = '') {
  const page = openPage(saved);
  page.emit('connected', { address: '192.168.1.8:8765' });
  return page;
}

const file = { id: 's1', name: '报告 #1 100%.pdf', size: 2048 };

test('iOS：扫码只连接一次，原生确认成功后自动进入收发页', () => {
  const { ui, commands, emit } = openPage('192.168.1.7:8765');
  assert.deepEqual(commands, []);
  const address = '192.168.1.9:8766';
  ui.scan.click();
  emit('address', { address });
  emit('address', { address });
  assert.deepEqual(commands, [['scan', ''], ['connect', address]]);
  assert.equal(ui.connect.disabled, true);
  emit('connecting', { address });
  assert.equal(ui.workspace.hidden, true);
  emit('connected', { address });
  emit('inbox', { items: [] });
  assert.equal(ui.home.hidden, true);
  assert.equal(ui.workspace.hidden, false);
  assert.equal(ui.endpoint.textContent, address);
  assert.equal(ui.pick.disabled, false);
  emit('address', { address });
  assert.equal(commands.length, 2);
});

test('iOS：无效码不连接，失败可手动重试，手输不自动联网', () => {
  const { ui, commands, emit } = openPage();
  emit('failed', { message: '无效二维码' });
  assert.deepEqual(commands, []);
  emit('address', { address: '10.0.0.8:8766' });
  emit('failed', { message: '连接失败' });
  assert.equal(ui.home.hidden, false);
  assert.equal(ui.scan.disabled, false);
  assert.equal(ui.connect.disabled, false);
  assert.equal(ui.address.value, '10.0.0.8:8766');
  ui.address.value = '10.0.0.9:8765';
  ui.address.fire('input');
  assert.equal(commands.length, 1);
  ui.manual.fire('submit');
  assert.deepEqual(commands[1], ['connect', '10.0.0.9:8765']);
});

test('iOS：新文件到达自动弹出提示，显示文件名、大小和来源，不自动接收', () => {
  const { ui, commands, emit } = connected();
  assert.equal(ui.arrival.hidden, true);
  emit('inbox', { items: [file] });
  assert.equal(ui.arrival.hidden, false);
  assert.equal(ui.arrivalFile.textContent, '报告 #1 100%.pdf');
  assert.equal(ui.arrivalMeta.textContent, '2 KiB · 来自电脑');
  assert.equal(ui.arrival.classList.contains('closing'), false);
  assert.deepEqual(commands, []);
});

test('iOS：点“接收”关闭提示并开始接收该文件，轮询不再重复弹出', async () => {
  const { ui, commands, emit } = connected();
  emit('inbox', { items: [file] });
  ui.arrivalAccept.click();
  assert.deepEqual(commands, [['receive', 's1']]);
  assert.equal(ui.arrival.classList.contains('closing'), true);
  await wait(230);
  assert.equal(ui.arrival.hidden, true);
  assert.equal(ui.arrival.classList.contains('closing'), false);
  emit('inbox', { items: [file] });
  assert.equal(ui.arrival.hidden, true);
  assert.equal(commands.length, 1);
});

test('iOS：点“稍后”或遮罩只关闭提示，文件留在列表，之后轮询不再打扰', async () => {
  const { ui, commands, emit } = connected();
  emit('inbox', { items: [file] });
  assert.equal(ui.files.children.length, 1);
  assert.equal(ui.files.children[0].children[0].textContent, '报告 #1 100%.pdf');
  ui.arrivalLater.click();
  assert.deepEqual(commands, []);
  await wait(230);
  assert.equal(ui.arrival.hidden, true);
  emit('inbox', { items: [file] });
  assert.equal(ui.arrival.hidden, true);
  assert.equal(ui.files.children.length, 1);

  const second = connected();
  second.emit('inbox', { items: [file] });
  assert.equal(second.ui.arrival.hidden, false);
  second.ui.arrivalScrim.click();
  await wait(230);
  assert.equal(second.ui.arrival.hidden, true);
  assert.deepEqual(second.commands, []);
});

test('iOS：多个新文件只弹一次并提示还有几个，稍后不逐个打扰', async () => {
  const { ui, emit } = connected();
  const items = [
    { id: 's3', name: '最新.pdf', size: 10 },
    { id: 's2', name: '较早.pdf', size: 20 },
    { id: 's1', name: '最早.pdf', size: 30 },
  ];
  emit('inbox', { items });
  assert.equal(ui.arrival.hidden, false);
  assert.equal(ui.arrivalFile.textContent, '最新.pdf');
  assert.equal(ui.arrivalMeta.textContent, '10 B · 来自电脑 · 另有 2 个文件待接收');
  ui.arrivalLater.click();
  await wait(230);
  emit('inbox', { items });
  assert.equal(ui.arrival.hidden, true);
});

test('iOS：弹层停留期间又来新文件时更新“另有”数量，稍后一次结清整批', async () => {
  const { ui, emit } = connected();
  emit('inbox', { items: [file] });
  assert.equal(ui.arrivalMeta.textContent, '2 KiB · 来自电脑');
  const later = [{ id: 's2', name: '第二个.bin', size: 10 }, file];
  emit('inbox', { items: later });
  assert.equal(ui.arrival.hidden, false);
  assert.equal(ui.arrivalFile.textContent, '报告 #1 100%.pdf');
  assert.equal(ui.arrivalMeta.textContent, '2 KiB · 来自电脑 · 另有 1 个文件待接收');
  ui.arrivalLater.click();
  await wait(230);
  emit('inbox', { items: later });
  assert.equal(ui.arrival.hidden, true);
});
test('iOS：传输进行中不弹出，结束后补弹期间新到的文件', () => {
  const { ui, emit } = connected();
  emit('start', { name: '发到电脑.bin' });
  emit('inbox', { items: [file] });
  assert.equal(ui.arrival.hidden, true);
  emit('done', { message: '已发送 发到电脑.bin，电脑端 SHA-256 校验一致。' });
  assert.equal(ui.arrival.hidden, false);
  assert.equal(ui.arrivalFile.textContent, '报告 #1 100%.pdf');
});

test('iOS：电脑撤回分享或断开连接后提示自动收起', async () => {
  const { ui, emit } = connected();
  emit('inbox', { items: [file] });
  emit('inbox', { items: [] });
  assert.equal(ui.arrival.classList.contains('closing'), true);
  await wait(230);
  assert.equal(ui.arrival.hidden, true);

  const page = connected();
  page.emit('inbox', { items: [file] });
  page.emit('home', { address: '' });
  assert.equal(page.ui.arrival.classList.contains('closing'), true);
  await wait(230);
  assert.equal(page.ui.arrival.hidden, true);
});

test('iOS：离线时收起提示，重连后同一文件再次提醒', async () => {
  const { ui, emit } = connected();
  emit('inbox', { items: [file] });
  emit('offline');
  assert.equal(ui.arrival.classList.contains('closing'), true);
  await wait(230);
  assert.equal(ui.arrival.hidden, true);
  emit('inbox', { items: [file] });
  assert.equal(ui.arrival.hidden, false);
});

test('iOS：提示弹出即聚焦，键盘焦点锁在弹层内，Escape 等同稍后', () => {
  const { ui, commands, emit, document } = connected();
  emit('inbox', { items: [file] });
  assert.equal(document.activeElement, ui.arrivalSheet);
  ui.arrivalAccept.focus();
  ui.arrival.fire('keydown', { key: 'Tab', shiftKey: true });
  assert.equal(document.activeElement, ui.arrivalLater);
  ui.arrival.fire('keydown', { key: 'Tab', shiftKey: false });
  assert.equal(document.activeElement, ui.arrivalAccept);
  ui.arrival.fire('keydown', { key: 'Escape' });
  assert.deepEqual(commands, []);
  assert.equal(ui.arrival.classList.contains('closing'), true);
});