/**
 * AI Passport 儿童积分卡 · 网页版主程序（零构建 ES Modules）。
 */

import { CardSession } from './card-session.js';
import { MockCard } from './mock-card.js';
import { BleCardTransport, bluetoothEnvironment } from './ble.js';
import {
  BUILT_IN_PETS,
  CardError,
  QUICK_REASONS,
  PET_BOOK_SLOT_COUNT,
  STATUS,
  builtInPetByElement,
  builtInPetById,
  clampCardTitle,
  DEFAULT_CARD_TITLE,
  elementLabel,
  feedCost,
  reasonIcon,
  stageGoal,
  stageLabel,
  titleCharCount,
} from './protocol.js';
import { drawPetFrame, parsePetPackage, PetImportError } from './pet-package.js';
import {
  encodeHistoryCsv,
  formatClock,
  groupHistory,
  historyCsvFileName,
} from './history.js';
import { createJsonStore } from './storage.js';

const store = createJsonStore('aipass.web.v2');
const env = bluetoothEnvironment();
const $ = (id) => document.getElementById(id);

const ELEMENT_EMOJI = { 1: '🔥', 2: '💧', 3: '⚡', 4: '🌿', 5: '❄️', 6: '🪨', 7: '⭐' };
const NAME_SUGGESTIONS = ['妈妈', '爸爸', '奶奶', '爷爷'];

const state = {
  screen: 'connect',
  page: 'home',
  session: null,
  transport: null,
  pin: '',
  pinError: '',
  parentName: store.get('parentName', '妈妈'),
  authorized: [],
  connecting: false,
  adding: false,
  uploading: false,
  animator: null,
  lastPoints: null,
  customOpen: false,
  /** 卡上 4 槽宠物本缓存（PetBookSlot[]），null 表示未读取/不支持。 */
  book: null,
  bookLoading: false,
  bookError: '',
  bookLoadPromise: null,
  /** 槽位选择弹层当前选中的仓库宠物 id。 */
  pickerPetId: null,
};

// ====================================================================== 启动

init();

function init() {
  $('parent-name').value = state.parentName;
  renderEnv();
  renderReasonGrid();
  renderNameChips();
  bindEvents();
  updateConnectCard();
  if (env.supported && env.secure && !env.isWeChat) {
    loadAuthorizedDevices();
  }
  registerServiceWorker();
}

function renderEnv() {
  const banner = $('env-banner');
  let html = '';
  if (env.isWeChat) {
    html =
      '<b>请在浏览器中打开</b>微信内置浏览器不能使用蓝牙。请点右上角 ··· 选择「在浏览器打开」（推荐 Chrome/Edge）。' +
      '<div class="banner-arrow">↗</div>';
  } else if (!env.secure) {
    html =
      '<b>需要 HTTPS</b>当前页面不是 HTTPS，浏览器不会开放蓝牙。请改用 https:// 网址，或在本机用 http://localhost 调试。';
  } else if (!env.supported) {
    html = env.isIOS
      ? '<b>iPhone 不支持 Web Bluetooth</b>请改用家长 App；你也可以先进入演示模式体验加分流程。'
      : '<b>当前浏览器不支持蓝牙连接</b>安卓请用 Chrome / Edge 打开；也可以先进入演示模式体验。';
  }
  if (html) {
    banner.innerHTML = html;
    banner.hidden = false;
  }
}

function updateConnectCard() {
  const ready = env.supported && env.secure && !env.isWeChat;
  const status = $('ble-status');
  const dot = $('ble-dot');
  if (env.isWeChat) {
    status.textContent = '微信内无法使用蓝牙，请在浏览器打开';
  } else if (!env.secure) {
    status.textContent = '需要 HTTPS 才能连接蓝牙';
  } else if (!env.supported) {
    status.textContent = env.isIOS ? 'iPhone 不支持 Web Bluetooth' : '当前浏览器不支持 Web Bluetooth';
  } else {
    status.textContent = '蓝牙能力就绪 · 等待连接卡片';
    dot.classList.add('is-online');
  }
  $('btn-connect').disabled = !ready;
  $('btn-connect-any').hidden = !ready;
  $('btn-refresh-authorized').hidden = !ready;
}

function bindEvents() {
  $('btn-connect').addEventListener('click', () => requestCard({ acceptAll: false }));
  $('btn-connect-any').addEventListener('click', () => requestCard({ acceptAll: true }));
  $('btn-refresh-authorized').addEventListener('click', () => loadAuthorizedDevices(true));
  $('btn-demo').addEventListener('click', startDemo);
  $('btn-auth-submit').addEventListener('click', submitAuth);
  $('btn-lock').addEventListener('click', lockSession);
  $('btn-export').addEventListener('click', exportCsv);
  $('btn-feed').addEventListener('click', feedPet);
  $('pet-file').addEventListener('change', onPetFilePicked);
  $('btn-disconnect').addEventListener('click', disconnectSession);
  $('btn-back-connect').addEventListener('click', () => showConnect());
  $('btn-save-title').addEventListener('click', saveCardTitle);
  $('title-input').addEventListener('input', onTitleInput);
  $('btn-edit-title').addEventListener('click', editTitle);
  $('slot-picker').addEventListener('click', (event) => {
    if (event.target === $('slot-picker')) closeSlotPicker();
  });

  $('name-chips').addEventListener('click', (event) => {
    const chip = event.target.closest('[data-name]');
    if (!chip) return;
    state.parentName = chip.dataset.name;
    $('parent-name').value = state.parentName;
    renderNameChips();
    updateAuthSubmit();
  });

  $('parent-name').addEventListener('input', (event) => {
    state.parentName = event.target.value;
    renderNameChips();
    updateAuthSubmit();
  });

  $('pin-keypad').addEventListener('click', (event) => {
    const key = event.target.closest('[data-key]')?.dataset.key;
    if (key) pressKey(key);
  });

  document.addEventListener('keydown', (event) => {
    if (state.screen !== 'auth') return;
    if (/^\d$/.test(event.key)) pressKey(event.key);
    else if (event.key === 'Backspace') pressKey('back');
    else if (event.key === 'Enter') submitAuth();
  });

  document.addEventListener('click', (event) => {
    const nav = event.target.closest('[data-nav]');
    if (nav) {
      goNav(nav.dataset.nav);
      return;
    }
    const action = event.target.closest('[data-action]');
    if (action) {
      handleAction(action.dataset.action, action);
      return;
    }
    const reason = event.target.closest('[data-reason]');
    if (reason) {
      addPoints(
        Number(reason.dataset.reason),
        Number(reason.dataset.delta),
        reason.dataset.label || '加分',
      );
    }
  });

  $('custom-value').addEventListener('input', () => {
    const input = $('custom-value');
    const value = Math.max(1, Math.min(99, Number(input.value) || 1));
    if (String(value) !== input.value) input.value = String(value);
  });
}

// ====================================================================== 连接

async function requestCard({ acceptAll }) {
  if (!env.supported || !env.secure || env.isWeChat) {
    showConnectHelp();
    return;
  }
  try {
    state.connecting = true;
    setConnectBusy(true, '正在打开蓝牙选择器…');
    const device = await BleCardTransport.requestDevice({ acceptAll });
    await connectTransport(device);
  } catch (error) {
    if (error?.name === 'NotFoundError') {
      // 用户取消选择，静默返回
    } else if (error?.name === 'SecurityError') {
      toast('需要 HTTPS 才能连接蓝牙', 'error');
    } else if (error instanceof CardError) {
      toast(error.message, 'error');
    } else {
      toast(`连接失败：${error?.message ?? error}`, 'error');
    }
  } finally {
    state.connecting = false;
    setConnectBusy(false);
  }
}

async function connectTransport(device) {
  const transport = new BleCardTransport(device);
  await transport.connect();
  await attachSession(transport, device.id || device.name || 'ble-card');
}

async function attachSession(transport, cardKey) {
  const session = new CardSession({
    transport,
    cardKey,
    store,
    onUpdate: handleSessionUpdate,
  });
  // 换卡时清掉上一张卡的 4 槽缓存,避免加载完成前用旧数据判断覆盖/出战。
  state.book = null;
  state.bookLoading = false;
  state.bookError = '';
  state.bookLoadPromise = null;
  state.pickerPetId = null;
  $('slot-picker').hidden = true;
  state.session = session;
  state.transport = transport;
  state.connecting = false;
  try {
    await session.readState();
  } catch {
    // 有些固件连上后需要稍等才会推送 STATE
  }
  setConnectBusy(false);
  if (session.state?.isAuthenticated) showMain();
  else showAuth();
}

function handleSessionUpdate(session) {
  if (!session.connected) {
    if (state.session === session) {
      toast('卡片连接已断开，请重新连接', 'error');
      state.session = null;
      state.transport = null;
      state.book = null;
      state.bookLoading = false;
      state.bookError = '';
      state.bookLoadPromise = null;
      state.pickerPetId = null;
      showConnect();
    }
    return;
  }
  if (state.screen === 'main') {
    renderHome();
    if (state.page === 'history') renderHistory();
    if (state.page === 'pets') renderPets();
  }
}

async function loadAuthorizedDevices(manual = false) {
  const list = $('authorized-list');
  try {
    const devices = await BleCardTransport.authorizedDevices();
    state.authorized = devices;
    if (!devices.length) {
      list.innerHTML = '<li class="device-empty">还没有授权过的卡片。点上面的按钮，在系统弹窗里选一次即可。</li>';
      if (manual) toast('暂无已授权卡片');
      return;
    }
    list.innerHTML = devices
      .map(
        (item) => `
        <li>
          <button class="device-row" type="button" data-device-id="${escapeHtml(item.id)}">
            <span class="device-icon">📶</span>
            <span>
              <b>${escapeHtml(item.name)}</b>
              <small>已授权 · 点击直接重连</small>
            </span>
          </button>
        </li>`,
      )
      .join('');
    list.querySelectorAll('[data-device-id]').forEach((button) => {
      button.addEventListener('click', async () => {
        const item = state.authorized.find((entry) => entry.id === button.dataset.deviceId);
        if (!item) return;
        try {
          setConnectBusy(true, '正在重连已授权卡片…');
          await connectTransport(item.device);
        } catch (error) {
          toast(`重连失败：${error?.message ?? error}`, 'error');
        } finally {
          setConnectBusy(false);
        }
      });
    });
  } catch (error) {
    list.innerHTML = '<li class="device-empty">无法读取已授权列表，请直接点「连接我的积分卡」。</li>';
  }
}

async function startDemo() {
  try {
    setConnectBusy(true, '正在准备演示卡片…');
    const mock = new MockCard({ latency: 110 });
    await mock.connect();
    await attachSession(mock, 'demo');
    toast('已进入演示模式，密码 1234');
  } catch (error) {
    toast(`演示模式启动失败：${error?.message ?? error}`, 'error');
  } finally {
    state.connecting = false;
    setConnectBusy(false);
  }
}

function setConnectBusy(busy, text) {
  const button = $('btn-connect');
  button.disabled = busy || !(env.supported && env.secure && !env.isWeChat);
  $('btn-demo').disabled = busy;
  if (busy && text) {
    $('ble-status').textContent = text;
    $('ble-dot').classList.add('is-online');
  } else if (!busy) {
    updateConnectCard();
  }
}

function showConnectHelp() {
  if (env.isWeChat) toast('请点右上角 ··· 选择「在浏览器打开」');
  else if (!env.secure) toast('请用 HTTPS 打开本页后再连接');
  else if (!env.supported) toast('当前浏览器不支持蓝牙，请用安卓 Chrome / Edge');
  if (!env.isWeChat && env.secure && env.supported) return;
  window.scrollTo({ top: 0, behavior: 'smooth' });
}

async function disconnectSession() {
  const session = state.session;
  state.session = null;
  state.transport = null;
  state.book = null;
  state.bookLoading = false;
  state.bookError = '';
  state.bookLoadPromise = null;
  state.pickerPetId = null;
  $('slot-picker').hidden = true;
  showConnect();
  try {
    await session?.disconnect();
  } catch {
    // ignore
  }
  toast('已断开卡片');
}

// ====================================================================== 鉴权

function showAuth() {
  state.pin = '';
  state.pinError = '';
  const session = state.session;
  const bound = Boolean(session?.state?.isBound);
  $('auth-title').textContent = bound ? '输入家长密码' : '设置家长密码';
  $('auth-device').textContent = session
    ? `${session.deviceName}${session.isDemo ? ' · 演示模式（默认密码 1234）' : ' · 首次连接会登记这台手机'}`
    : '';
  $('parent-name').value = state.parentName;
  $('btn-auth-submit').textContent = bound ? '确认解锁' : '设置并绑定';
  renderNameChips();
  renderPin();
  $('auth-error').hidden = true;
  setScreen('auth');
}

function renderNameChips() {
  const current = $('parent-name')?.value ?? state.parentName;
  const names = NAME_SUGGESTIONS.includes(current) ? NAME_SUGGESTIONS : [...NAME_SUGGESTIONS, current].filter(Boolean);
  $('name-chips').innerHTML = names
    .map(
      (name) =>
        `<button class="chip${name === current ? ' is-active' : ''}" type="button" data-name="${escapeHtml(name)}">${escapeHtml(name)}</button>`,
    )
    .join('');
}

function pressKey(key) {
  if (state.pinError) state.pinError = '';
  if (key === 'back') state.pin = state.pin.slice(0, -1);
  else if (state.pin.length < 4) state.pin += key;
  renderPin();
}

function renderPin() {
  const dots = $('pin-dots').children;
  for (let i = 0; i < dots.length; i += 1) {
    dots[i].classList.toggle('is-filled', i < state.pin.length);
  }
  updateAuthSubmit();
}

function updateAuthSubmit() {
  const name = $('parent-name')?.value.trim() ?? '';
  $('btn-auth-submit').disabled = state.pin.length !== 4 || !name;
}

async function submitAuth() {
  const name = $('parent-name').value.trim();
  if (!name) {
    showAuthError('请先填写你的称呼，例如「妈妈」');
    return;
  }
  if (state.pin.length !== 4) {
    showAuthError('请输入 4 位家长密码');
    return;
  }
  const button = $('btn-auth-submit');
  button.disabled = true;
  button.textContent = '验证中…';
  const session = state.session;
  if (!session) {
    showConnect();
    return;
  }
  try {
    const result = await session.authenticate(state.pin, name);
    if (result.ok) {
      state.parentName = name;
      store.set('parentName', name);
      toast(`欢迎，${name}`);
      state.lastPoints = null;
      showMain();
      return;
    }
    state.pin = '';
    renderPin();
    showAuthError(result.error || '解锁失败');
    button.textContent = session.state?.isBound ? '确认解锁' : '设置并绑定';
  } catch (error) {
    showAuthError(error?.message ?? '解锁失败');
    button.textContent = '确认';
  }
}

function showAuthError(message) {
  const box = $('auth-error');
  box.textContent = message;
  box.hidden = false;
}

function lockSession() {
  if (!state.session) return;
  state.session.parent = null;
  state.pin = '';
  showAuth();
  toast('已锁定，请输入家长密码');
}

// ====================================================================== 主界面

function showMain() {
  setScreen('main');
  $('top-device').textContent = state.session?.cardTitle ?? '已连接';
  $('demo-chip').hidden = !state.session?.isDemo;
  $('btn-lock').hidden = false;
  $('btn-disconnect').hidden = false;
  $('btn-back-connect').hidden = true;
  showPage('home');
  ensureAnimator();
  renderHome();
}

function showHelpOnly() {
  setScreen('main');
  $('top-device').textContent = '使用帮助';
  $('demo-chip').hidden = true;
  $('btn-lock').hidden = true;
  $('btn-disconnect').hidden = true;
  $('btn-back-connect').hidden = false;
  showPage('help');
}

function showConnect() {
  setScreen('connect');
  state.screen = 'connect';
  $('btn-lock').hidden = true;
  $('btn-disconnect').hidden = true;
  $('btn-back-connect').hidden = true;
  updateConnectCard();
  if (env.supported && env.secure && !env.isWeChat) loadAuthorizedDevices();
  window.scrollTo({ top: 0, behavior: 'smooth' });
}

function setScreen(name) {
  state.screen = name;
  for (const screen of document.querySelectorAll('.screen')) {
    screen.classList.toggle('is-active', screen.id === `screen-${name}`);
  }
  window.scrollTo({ top: 0, behavior: 'smooth' });
}

function goNav(page) {
  if (!state.session) {
    if (page === 'help') {
      showHelpOnly();
    } else {
      toast('请先连接卡片，或进入演示模式');
      showConnect();
    }
    return;
  }
  showPage(page);
}

function showPage(page) {
  state.page = page;
  for (const section of document.querySelectorAll('.page')) {
    section.classList.toggle('is-active', section.id === `page-${page}`);
  }
  for (const tab of document.querySelectorAll('.tab')) {
    tab.classList.toggle('is-active', tab.dataset.nav === page);
  }
  if (page === 'home') renderHome();
  if (page === 'add') renderAdd();
  if (page === 'history') renderHistory();
  if (page === 'pets') {
    renderPets();
    loadPetBook();
  }
  if (page === 'help') renderTitleSettings();
  window.scrollTo({ top: 0, behavior: 'smooth' });
}

// ====================================================================== 首页

function renderHome() {
  const session = state.session;
  if (!session) return;
  const card = session.state ?? {};
  $('top-device').textContent = session.cardTitle;
  $('demo-chip').hidden = !session.isDemo;

  const points = card.totalPoints ?? 0;
  const pointsEl = $('home-points');
  pointsEl.textContent = String(points);
  if (state.lastPoints !== null && state.lastPoints !== points) {
    pointsEl.classList.remove('bump');
    void pointsEl.offsetWidth;
    pointsEl.classList.add('bump');
  }
  state.lastPoints = points;

  $('home-element').textContent = elementLabel(card.petElement ?? 0);
  $('home-stage').textContent = stageLabel(card.petStage ?? 0);

  const stage = card.petStage ?? 0;
  const goal = stageGoal(stage);
  const xp = card.growthXp ?? 0;
  const progress = stage >= 3 ? 1 : Math.min(1, xp / goal);
  $('home-progress').style.width = `${Math.round(progress * 100)}%`;
  if (stage >= 3) {
    $('home-progress-text').textContent = '已养满，可以继续陪伴它';
  } else if (stage >= 1) {
    $('home-progress-text').textContent = `成长 ${xp} / ${goal}`;
  } else {
    $('home-progress-text').textContent = `温暖 ${Math.round(progress * 100)}%`;
  }

  const cost = feedCost(stage);
  $('feed-cost').textContent = cost > 0 ? `-${cost}` : '满级';
  $('btn-feed').disabled =
    !session.isAuthenticated || cost === 0 || session.busy || state.adding;

  $('home-today').textContent = signed(session.todayEarned());
  $('home-week').textContent = signed(session.weeklyEarned());
  $('home-earned').textContent = String(session.totalEarned ?? 0);
  $('add-balance').textContent = String(points);

  const pendingCount = session.pending.length;
  $('home-sync').textContent = pendingCount
    ? `${pendingCount} 条记录待同步，重连后自动补写`
    : `已与卡片同步${session.parent ? ` · ${session.parent.name}` : ''}`;

  ensureAnimator().setPet({
    petId: card.activePetId ?? 0,
    element: card.petElement ?? 0,
    stage: card.petStage ?? 0,
  });
}

function ensureAnimator() {
  if (!state.animator) state.animator = new PetAnimator($('pet-canvas'));
  return state.animator;
}

class PetAnimator {
  constructor(canvas) {
    this.canvas = canvas;
    this.pkg = null;
    this.key = '';
    this.stage = 0;
    this.frame = 0;
    this.mode = 'idle';
    this.until = 0;
    this.token = 0;
    this.timer = setInterval(() => this.tick(), 260);
  }

  async setPet({ petId, element, stage }) {
    this.stage = stage ?? 0;
    const key = `${petId}:${element}`;
    if (key === this.key) {
      this.draw();
      return;
    }
    const token = ++this.token;
    this.key = key;
    try {
      const pkg = await loadPetFor(petId, element);
      if (token !== this.token) return;
      this.pkg = pkg;
      this.frame = 0;
      this.draw();
    } catch (error) {
      console.warn('宠物资源加载失败', error);
      this.pkg = null;
    }
  }

  tick() {
    if (!this.pkg) return;
    const form = this.pkg.forms[Math.min(this.stage, this.pkg.forms.length - 1)];
    if (!form || !form.frameCount) return;
    if (this.mode === 'celebrate') {
      if (Date.now() > this.until) {
        this.mode = 'idle';
        this.frame = 0;
      } else {
        const start = Math.min(4, form.frameCount - 1);
        const last = Math.min(5, form.frameCount - 1);
        this.frame = this.frame === start && last > start ? last : start;
      }
    } else {
      const idle = Math.min(4, form.frameCount);
      this.frame = (this.frame + 1) % Math.max(1, idle);
    }
    this.draw();
  }

  celebrate(ms = 1400) {
    if (!this.pkg) return;
    this.mode = 'celebrate';
    this.until = Date.now() + ms;
    this.frame = Math.min(4, (this.pkg.forms[this.stage]?.frameCount ?? 1) - 1);
    this.draw();
  }

  draw() {
    if (!this.pkg) return;
    drawPetFrame(this.canvas, this.pkg, this.stage, this.frame, 3);
  }
}

const petPackageCache = new Map();

async function loadPetFor(petId, element) {
  const cached = loadCachedPetBytes(petId);
  if (cached) {
    const key = `cache:${petId}`;
    if (!petPackageCache.has(key)) petPackageCache.set(key, parsePetPackage(cached));
    return petPackageCache.get(key);
  }
  const builtin = builtInPetByElement(element) || builtInPetByElement(1) || BUILT_IN_PETS[0];
  const key = `file:${builtin.file}`;
  if (!petPackageCache.has(key)) {
    const response = await fetch(builtin.file, { cache: 'force-cache' });
    if (!response.ok) throw new Error(`无法加载 ${builtin.file}`);
    petPackageCache.set(key, parsePetPackage(new Uint8Array(await response.arrayBuffer())));
  }
  return petPackageCache.get(key);
}

// ====================================================================== 加分

function renderReasonGrid() {
  $('reason-grid').innerHTML = QUICK_REASONS.map(
    (reason) => `
      <button class="reason-btn tone-${reason.tone}" type="button"
        data-reason="${reason.id}" data-delta="${reason.delta}" data-label="${escapeHtml(reason.label)}">
        <span class="reason-icon">${reason.icon}</span>
        <span class="reason-score">+${reason.delta}</span>
        <b>${escapeHtml(reason.label)}</b>
        <small>${reason.delta} 分</small>
      </button>`,
  ).join('');
}

function renderAdd() {
  const session = state.session;
  if (!session) return;
  $('add-balance').textContent = String(session.totalPoints);
}

async function addPoints(reasonId, delta, label) {
  if (!ensureAuthenticated()) return;
  if (state.adding) return;
  state.adding = true;
  try {
    const result = await state.session.addPoints(reasonId, delta);
    ensureAnimator().celebrate();
    toast(
      result.queued
        ? `${label}已记下，联网后自动同步`
        : `${label} ${delta > 0 ? `+${delta}` : delta} 分`,
    );
    renderAll();
  } catch (error) {
    const message = error instanceof CardError ? error.message : `加分失败：${error?.message ?? error}`;
    toast(message, 'error');
    renderAll();
  } finally {
    state.adding = false;
    renderHome();
  }
}

async function feedPet() {
  if (!ensureAuthenticated()) return;
  const session = state.session;
  if (session.busy) return;
  try {
    const result = await session.feed();
    ensureAnimator().celebrate(1800);
    // 卡上 4 槽各自成长，喂养后旧的槽位缓存失效，下次进宠物页重新读取。
    state.book = null;
    if (result.evolved) toast(`进化啦！现在是${stageLabel(result.stage)}`);
    else toast(`喂养成功 -${result.cost} 分`);
    renderAll();
  } catch (error) {
    toast(error instanceof CardError ? error.message : `喂养失败：${error?.message ?? error}`, 'error');
    renderAll();
  }
}

function handleAction(action, element) {
  switch (action) {
    case 'add-reward':
      addPoints(0x10, -10, '兑换奖励');
      break;
    case 'custom-open':
      state.customOpen = !state.customOpen;
      $('custom-panel').hidden = !state.customOpen;
      if (state.customOpen) $('custom-value').focus();
      break;
    case 'custom-minus':
    case 'custom-plus': {
      const input = $('custom-value');
      const step = action === 'custom-plus' ? 1 : -1;
      input.value = String(Math.max(1, Math.min(99, (Number(input.value) || 5) + step)));
      break;
    }
    case 'custom-submit': {
      const value = Math.max(1, Math.min(99, Number($('custom-value').value) || 1));
      const note = $('custom-note').value.trim();
      addPoints(0x00, value, note || `自定义 +${value}`);
      $('custom-note').value = '';
      break;
    }
    case 'feed':
      feedPet();
      break;
    case 'auth-back':
      showConnect();
      break;
    case 'activate-book':
      activateBookSlot(Number(element.dataset.slot));
      break;
    case 'pick-book-slot':
      openSlotPicker(Number(element.dataset.id));
      break;
    case 'pick-slot':
      confirmWriteBookSlot(Number(element.dataset.slot));
      break;
    case 'close-picker':
      closeSlotPicker();
      break;
    case 'delete-pet':
      deletePet(Number(element.dataset.id));
      break;
    case 'write-builtin':
      writeBuiltInPet(Number(element.dataset.id));
      break;
    default:
      break;
  }
}

function ensureAuthenticated() {
  if (!state.session) {
    toast('请先连接卡片，或进入演示模式');
    showConnect();
    return false;
  }
  if (!state.session.isAuthenticated) {
    toast('请先输入家长密码');
    showAuth();
    return false;
  }
  return true;
}

// ====================================================================== 明细

function allRecords() {
  const session = state.session;
  if (!session) return [];
  return [...session.history, ...session.pendingRecords];
}

function renderHistory() {
  const session = state.session;
  const container = $('history-list');
  if (!session) return;
  const records = allRecords();
  if (!records.length) {
    container.innerHTML =
      '<div class="empty-state"><b>还没有积分记录</b>去「加分」页记录孩子今天的表现吧。</div>';
    return;
  }
  const groups = groupHistory(records, new Date());
  container.innerHTML = groups
    .map((group) => {
      const total = group.total;
      return `
        <section class="day-group">
          <header class="day-head">
            <b>${escapeHtml(group.label)}</b>
            <span class="${total < 0 ? 'is-negative' : ''}">${signed(total)} 分</span>
          </header>
          <ul class="tx-list">
            ${group.records
              .map((record) => {
                const pending = Boolean(record.pending);
                const operator = session.parentNameFor(record);
                return `
                  <li class="tx-item">
                    <span class="tx-icon">${reasonIcon(record.reasonId)}</span>
                    <span class="tx-main">
                      <b>${escapeHtml(reasonLabelOf(record.reasonId))}</b>
                      <small>${formatClock(record.time)} · ${escapeHtml(operator)} · ${
                        pending ? '待同步' : '已同步'
                      }${record.isEstimated ? ' · 时间估算' : ''}</small>
                    </span>
                    <span class="tx-delta ${record.delta < 0 ? 'is-negative' : ''} ${
                      pending ? 'is-pending' : ''
                    }">${signed(record.delta)}</span>
                  </li>`;
              })
              .join('')}
          </ul>
        </section>`;
    })
    .join('');
}

function petMeta(pet) {
  const builtin = builtInPetById(pet.petId);
  const element = pet.element || builtin?.element || 0;
  return {
    element,
    emoji: ELEMENT_EMOJI[element] ?? '🐾',
    label: element ? elementLabel(element) : '外部宠物',
  };
}

function reasonLabelOf(id) {
  const reason = QUICK_REASONS.find((item) => item.id === id);
  if (reason) return reason.label;
  const map = {
    0x00: '自定义分值',
    0x07: '学习进步',
    0x08: '礼貌助人',
    0x10: '兑换奖励',
    0x11: '扣分',
    0x20: '喂养宠物',
    0xff: '特殊奖励',
  };
  return map[id] ?? '其他行为';
}

function exportCsv() {
  const session = state.session;
  if (!session) return;
  const records = allRecords();
  if (!records.length) {
    toast('还没有可导出的明细');
    return;
  }
  try {
    const bytes = encodeHistoryCsv(records, { nameOf: (record) => session.parentNameFor(record) });
    const blob = new Blob([bytes], { type: 'text/csv;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = historyCsvFileName(new Date());
    document.body.appendChild(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 4000);
    toast('CSV 已导出（含 UTF-8 BOM）');
  } catch (error) {
    toast(`导出失败：${error?.message ?? error}`, 'error');
  }
}

// ====================================================================== 宠物仓库

function renderPets() {
  const session = state.session;
  if (!session) return;
  const pets = session.pets ?? [];
  const bySlot = new Map(pets.map((pet) => [pet.slot, pet]));
  const used = pets.filter((pet) => pet.used).sort((a, b) => a.slot - b.slot);
  const activeId = session.state?.activePetId ?? 0;
  $('pet-count').textContent = `${used.length} / 32`;

  $('pets-used').innerHTML = used.length
    ? used
        .map((pet) => {
          const active = pet.petId === activeId;
          const meta = petMeta(pet);
          return `
            <div class="pet-item">
              <span class="pet-badge">${meta.emoji}</span>
              <span class="pet-info">
                <b>${escapeHtml(pet.name || `宠物 #${pet.petId}`)}
                  ${active ? '<span class="chip-mini">当前</span>' : ''}
                </b>
                <small>#${pet.petId} · ${meta.label} · 槽位 ${pet.slot + 1}</small>
              </span>
              <span class="pet-actions">
                <button class="btn btn-ghost" type="button" data-action="pick-book-slot" data-id="${pet.petId}">
                  放入卡槽
                </button>
                <button class="btn danger-link" type="button" data-action="delete-pet" data-id="${pet.petId}"
                  ${active ? 'disabled title="当前出战的宠物不能删除"' : ''}>删除</button>
              </span>
            </div>`;
        })
        .join('')
    : '<div class="empty-state"><b>仓库还是空的</b>把下面 7 只内置宠物写进卡片吧。</div>';

  $('builtin-pets').innerHTML = BUILT_IN_PETS.map((pet) => {
    const written = used.some((entry) => entry.petId === pet.id);
    return `
      <div class="builtin-row">
        <span class="emoji">${ELEMENT_EMOJI[pet.element] ?? '🐾'}</span>
        <span class="meta">
          <b>${escapeHtml(pet.name)}</b>
          <small>#${pet.id} · ${elementLabel(pet.element)} · ${written ? '已在卡片' : '未写入'}</small>
        </span>
        <button class="btn btn-primary" type="button" data-action="write-builtin" data-id="${pet.id}"
          ${state.uploading || !session.isAuthenticated ? 'disabled' : ''}>${written ? '重写' : '写入'}</button>
      </div>`;
  }).join('');

  $('slot-grid').innerHTML = Array.from({ length: 32 }, (_, slot) => {
    const pet = bySlot.get(slot);
    const isActive = pet?.used && pet.petId === activeId;
    const classes = ['slot'];
    if (pet?.used) classes.push('is-used');
    if (isActive) classes.push('is-active');
    const label = pet?.used ? String(pet.petId).slice(-2) : String(slot + 1);
    const title = pet?.used ? `${pet.name} #${pet.petId}` : `空槽位 ${slot + 1}`;
    return `<div class="${classes.join(' ')}" title="${escapeHtml(title)}">${label}</div>`;
  }).join('');

  renderBook();
}

// ====================================================================== 卡上 4 槽

function loadPetBook() {
  const session = state.session;
  if (!session) return Promise.resolve(null);
  if (state.bookLoadPromise) return state.bookLoadPromise;
  // 演示卡 / 新固件支持 0x15；旧固件返回不支持时保留仓库区，不阻塞页面。
  state.book = null;
  state.bookLoading = true;
  state.bookError = '';
  renderBook();
  let request;
  request = (async () => {
    try {
      const book = await session.fetchPetBook();
      // 请求期间可能已经换了卡/断开,只接受仍然属于当前会话的结果。
      if (state.session === session) state.book = book;
      return book;
    } catch (error) {
      if (state.session !== session) return null;
      state.book = null;
      if (error instanceof CardError && error.status === STATUS.NOT_ALLOWED) {
        state.bookError = '当前卡片固件暂不支持 4 槽宠物本，请更新卡片固件；下方仓库功能仍可使用。';
      } else {
        state.bookError = error?.message || '暂时读不到卡上槽位，重连后再试。';
      }
      return null;
    } finally {
      if (state.session === session) {
        state.bookLoading = false;
        if (state.bookLoadPromise === request) state.bookLoadPromise = null;
        renderBook();
      }
    }
  })();
  state.bookLoadPromise = request;
  return request;
}

function bookDisplayName(slot) {
  if (!slot?.used) return '空槽位';
  const builtin = builtInPetById(slot.petId);
  const warehouse = (state.session?.pets ?? []).find(
    (pet) => pet.used && pet.petId === slot.petId,
  );
  return warehouse?.name || builtin?.name || `宠物 #${slot.petId}`;
}

function renderBook() {
  const grid = $('book-grid');
  if (!grid) return;
  const book = state.book;
  if (!book) {
    const message = state.bookLoading
      ? '正在读取卡上宠物…'
      : state.bookError || '进入宠物页时读取卡上 4 个槽位…';
    grid.innerHTML = `<div class="book-loading hint">${escapeHtml(message)}</div>`;
    return;
  }

  grid.innerHTML = book
    .map((slot) => {
      if (!slot.used) {
        return `
          <button class="book-card is-empty" type="button" disabled
            title="空槽位，从下方仓库放入宠物">
            <span class="book-slot-no">槽位 ${slot.slot + 1}</span>
            <span class="book-empty-icon">＋</span>
            <b>空槽位</b>
            <small>从仓库放入</small>
          </button>`;
      }
      const meta = petMeta({ petId: slot.petId, element: slot.element });
      const name = bookDisplayName(slot);
      const stage = stageLabel(slot.stage);
      return `
        <button class="book-card${slot.active ? ' is-active' : ''}" type="button"
          data-action="activate-book" data-slot="${slot.slot}"
          title="${slot.active ? '当前出战宠物' : `设 ${escapeHtml(name)} 为出战`}">
          ${slot.active ? '<span class="book-ribbon">出战</span>' : ''}
          <span class="book-slot-no">槽位 ${slot.slot + 1}</span>
          <span class="book-art">
            <span class="book-emoji">${meta.emoji}</span>
            <canvas width="84" height="84" data-book-canvas="${slot.slot}" hidden></canvas>
          </span>
          <b class="book-name">${escapeHtml(name)}</b>
          <small class="book-stage">${escapeHtml(stage)}</small>
          <span class="progress book-progress"><i style="width:${Math.round(
            slot.progressRatio * 100,
          )}%"></i></span>
          <small class="book-progress-text">${escapeHtml(slot.progressText)}</small>
        </button>`;
    })
    .join('');

  book.forEach((slot) => {
    if (!slot.used) return;
    const canvas = grid.querySelector(`[data-book-canvas="${slot.slot}"]`);
    if (canvas) paintBookArt(canvas, slot);
  });
}

async function paintBookArt(canvas, slot) {
  try {
    const element =
      slot.element ||
      builtInPetById(slot.petId)?.element ||
      (state.session?.pets ?? []).find((pet) => pet.petId === slot.petId)?.element ||
      0;
    const pkg = await loadPetFor(slot.petId, element);
    if (!canvas.isConnected) return;
    drawPetFrame(canvas, pkg, Math.min(slot.stage, pkg.forms.length - 1), 0, 2);
    canvas.hidden = false;
    const emoji = canvas.parentElement?.querySelector('.book-emoji');
    if (emoji) emoji.hidden = true;
  } catch {
    // 保留 emoji 兜底图
  }
}

async function activateBookSlot(slot) {
  if (!ensureAuthenticated()) return;
  const session = state.session;
  const target = state.book?.[slot];
  if (!target?.used || target.active) return;
  try {
    await session.setActivePetSlot(slot);
    toast(`${bookDisplayName(target)} 已出战`);
    state.book = session.petBook;
    renderAll();
  } catch (error) {
    if (state.session === session) state.book = session.petBook;
    toast(error instanceof CardError ? error.message : '切换出战失败', 'error');
    renderAll();
  }
}

// ------------------------------------------------------------- 仓库 → 卡槽选择

async function openSlotPicker(petId) {
  if (!ensureAuthenticated()) return;
  if (!state.book) {
    // 缓存没有时等待当前读取（或现场拉一次），避免盲写覆盖进度。
    await loadPetBook();
    if (!state.book) {
      toast(state.bookError || '还没读到卡上槽位，请稍后重试', 'error');
      return;
    }
  }
  state.pickerPetId = petId;
  const pet = (state.session?.pets ?? []).find((item) => item.petId === petId);
  const name = pet?.name || builtInPetById(petId)?.name || `宠物 #${petId}`;
  $('picker-pet-name').textContent = `把「${name}」放入卡上槽位，写入后该槽成长进度会重置。`;
  renderSlotPicker();
  $('slot-picker').hidden = false;
}

function closeSlotPicker() {
  state.pickerPetId = null;
  $('slot-picker').hidden = true;
}

function renderSlotPicker() {
  const container = $('picker-slots');
  const book = state.book ?? [];
  container.innerHTML = Array.from({ length: PET_BOOK_SLOT_COUNT }, (_, slot) => {
    const current = book[slot];
    const occupied = current?.used;
    // 只要槽位已有宠物(含尚未孵化的蛋),替换后都会重置,统一按"占用"提示。
    const progressed = Boolean(occupied);
    const label = occupied ? bookDisplayName(current) : '空槽位';
    const detail = occupied
      ? `${stageLabel(current.stage)} · ${current.progressText}${current.active ? ' · 出战中' : ''}`
      : '还没有宠物';
    return `
      <button class="picker-slot${occupied ? ' is-occupied' : ''}${
      progressed ? ' has-progress' : ''
    }" type="button" data-action="pick-slot" data-slot="${slot}">
        <span class="picker-slot-no">${slot + 1}</span>
        <span class="picker-slot-meta">
          <b>${escapeHtml(label)}</b>
          <small>${escapeHtml(detail)}</small>
        </span>
        ${progressed ? '<span class="picker-warn">将重置</span>' : '<span class="picker-go">放入</span>'}
      </button>`;
  }).join('');
}

async function confirmWriteBookSlot(slot) {
  if (!ensureAuthenticated()) return;
  const petId = state.pickerPetId;
  if (petId == null) return;
  const current = state.book?.[slot];
  // 任何已占用的槽位(包括 warmth=0 的蛋)在覆盖前都必须确认。
  if (current?.used) {
    const ok = window.confirm(
      `槽位 ${slot + 1} 的「${bookDisplayName(current)}」已有宠物，写入新宠物会重置这只的成长进度，确定替换吗？`,
    );
    if (!ok) return;
  }
  try {
    const result = await state.session.setPetBookSlot(slot, petId);
    toast(`已写入槽位 ${result.slot + 1}`);
    state.book = state.session.petBook;
    closeSlotPicker();
    renderAll();
  } catch (error) {
    if (state.session) state.book = state.session.petBook;
    toast(error instanceof CardError ? error.message : '写入卡槽失败', 'error');
    renderAll();
  }
}

// ------------------------------------------------------------- 卡片标题

function editTitle() {
  if (!state.session) {
    toast('请先连接卡片，或进入演示模式');
    return;
  }
  goNav('help');
  window.setTimeout(() => {
    const input = $('title-input');
    input?.focus();
    input?.scrollIntoView({ behavior: 'smooth', block: 'center' });
  }, 250);
}

function renderTitleSettings() {
  const session = state.session;
  const input = $('title-input');
  if (!input) return;
  const authed = Boolean(session?.isAuthenticated);
  input.disabled = !authed;
  $('btn-save-title').disabled = !authed;
  if (!authed) {
    $('title-count').textContent = '0/8';
    input.placeholder = '解锁家长模式后可修改';
    return;
  }
  input.placeholder = DEFAULT_CARD_TITLE;
  // 正在输入时不要用卡片值覆盖用户草稿。
  if (document.activeElement !== input) {
    input.value = session.title ?? '';
  }
  updateTitleCount();
}

function updateTitleCount() {
  const input = $('title-input');
  const count = $('title-count');
  if (!input || !count) return;
  count.textContent = `${titleCharCount(input.value)}/8`;
  count.classList.toggle('is-over', titleCharCount(input.value) > 8);
}

function onTitleInput() {
  const input = $('title-input');
  const clamped = clampCardTitle(input.value);
  if (clamped !== input.value) {
    const pos = input.selectionStart;
    input.value = clamped;
    try {
      input.setSelectionRange(pos, pos);
    } catch {
      // 部分输入类型不支持选区，忽略
    }
  }
  updateTitleCount();
  const msg = $('title-msg');
  if (msg) msg.hidden = true;
}

async function saveCardTitle() {
  if (!ensureAuthenticated()) return;
  const session = state.session;
  const input = $('title-input');
  const button = $('btn-save-title');
  const title = clampCardTitle(input.value);
  input.value = title;
  updateTitleCount();
  button.disabled = true;
  button.textContent = '保存中…';
  try {
    const saved = await session.setTitle(title);
    input.value = saved;
    updateTitleCount();
    $('top-device').textContent = session.cardTitle;
    toast(saved ? '卡片标题已保存' : `已恢复默认标题「${DEFAULT_CARD_TITLE}」`);
    renderAll();
  } catch (error) {
    const msg = $('title-msg');
    msg.textContent = error instanceof CardError ? error.message : '标题保存失败，请重试';
    msg.hidden = false;
  } finally {
    button.disabled = false;
    button.textContent = '保存到卡片';
  }
}

async function writeBuiltInPet(petId) {
  if (!ensureAuthenticated() || state.uploading) return;
  const pet = BUILT_IN_PETS.find((entry) => entry.id === petId);
  if (!pet) return;
  try {
    setUploadState(0, `正在读取 ${pet.name}…`);
    const response = await fetch(pet.file, { cache: 'force-cache' });
    if (!response.ok) throw new Error(`无法加载 ${pet.file}`);
    await uploadPetBytes(new Uint8Array(await response.arrayBuffer()), pet.name);
  } catch (error) {
    toast(error?.message ?? '写入失败', 'error');
    setUploadState(null);
  }
}

async function onPetFilePicked(event) {
  if (state.uploading) return;
  const file = event.target.files?.[0];
  event.target.value = '';
  if (!file) return;
  if (!ensureAuthenticated()) return;
  try {
    const bytes = new Uint8Array(await file.arrayBuffer());
    await uploadPetBytes(bytes, file.name);
  } catch (error) {
    toast(error?.message ?? '读取文件失败', 'error');
    setUploadState(null);
  }
}

async function uploadPetBytes(bytes, label) {
  const session = state.session;
  if (!session || state.uploading) return;
  state.uploading = true;
  renderPets();
  try {
    setUploadState(0.02, `正在校验 ${label}…`);
    const result = await session.uploadPet(bytes, (progress) => {
      setUploadState(progress, `写入中 ${Math.round(progress * 100)}%`);
    });
    saveCachedPetBytes(result.petId, bytes);
    petPackageCache.set(`cache:${result.petId}`, result.package);
    setUploadState(1, `已写入槽位 ${result.slot + 1} · ${result.name}`);
    toast(`${result.name} 已写入卡片`);
    renderAll();
  } catch (error) {
    if (error instanceof PetImportError) toast(error.message, 'error');
    else if (error instanceof CardError) toast(error.message, 'error');
    else toast(`写入失败：${error?.message ?? error}`, 'error');
    setUploadState(null);
  } finally {
    state.uploading = false;
    const input = $('pet-file');
    if (input) input.disabled = false;
    renderPets();
  }
}

function setUploadState(progress, text) {
  const box = $('upload-progress');
  const bar = $('upload-bar');
  if (progress === null) {
    box.hidden = true;
    $('upload-text').textContent = '';
    return;
  }
  box.hidden = false;
  bar.style.width = `${Math.max(2, Math.min(100, Math.round(progress * 100)))}%`;
  $('upload-text').textContent = text ?? '';
}

async function deletePet(petId) {
  if (!ensureAuthenticated()) return;
  if (!window.confirm('删除后需要重新写入才能找回这只宠物，确定删除？')) return;
  try {
    await state.session.deletePet(petId);
    toast('已删除宠物');
    renderAll();
  } catch (error) {
    toast(error instanceof CardError ? error.message : '删除失败', 'error');
  }
}

// ====================================================================== 工具

function renderAll() {
  renderHome();
  renderAdd();
  if (state.page === 'history') renderHistory();
  if (state.page === 'pets') renderPets();
  if (state.page === 'help') renderTitleSettings();
}

function toast(message, type = 'info') {
  const el = $('toast');
  el.textContent = message;
  el.classList.toggle('is-error', type === 'error');
  el.classList.add('is-visible');
  clearTimeout(toast._timer);
  toast._timer = setTimeout(() => el.classList.remove('is-visible'), 2600);
}

function signed(value) {
  const number = Number(value) || 0;
  return number > 0 ? `+${number}` : String(number);
}

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (char) => {
    switch (char) {
      case '&':
        return '&amp;';
      case '<':
        return '&lt;';
      case '>':
        return '&gt;';
      case '"':
        return '&quot;';
      default:
        return '&#39;';
    }
  });
}

function bytesToBase64(bytes) {
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

function base64ToBytes(text) {
  const binary = atob(text);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

function saveCachedPetBytes(petId, bytes) {
  if (!petId || !bytes?.length) return;
  try {
    store.set(`pet-bytes:${petId}`, bytesToBase64(bytes));
  } catch {
    // 配额不足时忽略，首页会回退到内置图
  }
}

function loadCachedPetBytes(petId) {
  if (!petId) return null;
  const encoded = store.get(`pet-bytes:${petId}`, null);
  if (!encoded) return null;
  try {
    return base64ToBytes(encoded);
  } catch {
    return null;
  }
}

function registerServiceWorker() {
  if (!('serviceWorker' in navigator) || location.protocol === 'file:') return;
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('./sw.js').catch(() => {});
  });
}
