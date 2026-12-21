/**
 * Web Bluetooth 连接层（契约 §3）。
 *
 * 只支持 Android Chrome / Edge 等实现 Web Bluetooth 的浏览器，且必须
 * HTTPS 或 localhost。iOS Safari 不支持 Web Bluetooth。
 */

import { crc32 } from './crc32.js';
import {
  CardError,
  CardState,
  CONTROL_OP,
  CONTROL_UUID,
  HISTORY_UUID,
  PET_SLOT_COUNT,
  PET_XFER_UUID,
  PetSlotInfo,
  SERVICE_UUID,
  STATE_UUID,
  STATUS,
  TxRecord,
  buildControlRequest,
  buildPetXferFrame,
  looksLikeCardName,
  parsePetXferAck,
  statusLabel,
} from './protocol.js';
import { parsePetPackage } from './pet-package.js';

const CONTROL_TIMEOUT = 10000;
const ACK_TIMEOUT = 700;

/** 浏览器是否具备 Web Bluetooth 与安全上下文。 */
export function bluetoothEnvironment() {
  const supported = typeof navigator !== 'undefined' && Boolean(navigator.bluetooth);
  const secure =
    typeof window !== 'undefined' &&
    (window.isSecureContext ||
      location.hostname === 'localhost' ||
      location.hostname === '127.0.0.1' ||
      location.protocol === 'https:');
  const ua = typeof navigator !== 'undefined' ? navigator.userAgent : '';
  const isWeChat = /MicroMessenger/i.test(ua);
  const isIOS = /iPhone|iPad|iPod/i.test(ua);
  return { supported, secure, isWeChat, isIOS };
}

export class BleCardTransport {
  /** @param {BluetoothDevice} device */
  constructor(device, { onState = null, onDisconnect = null } = {}) {
    this.device = device;
    this.deviceName = device.name || 'AIPASS 积分卡';
    this.isMock = false;
    this.connected = false;
    this.state = null;
    this._onState = onState;
    this._onDisconnect = onDisconnect;

    this._server = null;
    this._chars = {};
    this._pending = new Map();
    this._pendingList = null;
    this._ack = null;
    this._historySink = [];
    this._collectingHistory = false;
    this._chunkSize = 180;
    this._handleDisconnect = this._handleDisconnect.bind(this);
  }

  static isSupported() {
    return typeof navigator !== 'undefined' && Boolean(navigator.bluetooth);
  }

  /**
   * 弹出系统蓝牙选择器。
   * @param {{acceptAll?: boolean}} options
   * @returns {Promise<BluetoothDevice>}
   */
  static async requestDevice({ acceptAll = false } = {}) {
    if (!BleCardTransport.isSupported()) {
      throw new CardError(null, '当前浏览器不支持 Web Bluetooth');
    }
    const options = { optionalServices: [SERVICE_UUID] };
    if (acceptAll) {
      options.acceptAllDevices = true;
    } else {
      options.filters = [{ namePrefix: 'AIPASS-' }];
    }
    return navigator.bluetooth.requestDevice(options);
  }

  /** 已授权过的设备（Chrome 的 getDevices）。 */
  static async authorizedDevices() {
    if (!BleCardTransport.isSupported() || typeof navigator.bluetooth.getDevices !== 'function') {
      return [];
    }
    const devices = await navigator.bluetooth.getDevices();
    return devices
      .map((device) => ({
        device,
        id: device.id,
        name: device.name || '未命名积分卡',
        isCard: looksLikeCardName(device.name),
      }))
      .sort((a, b) => Number(b.isCard) - Number(a.isCard));
  }

  setHandlers({ onState, onDisconnect }) {
    this._onState = onState ?? this._onState;
    this._onDisconnect = onDisconnect ?? this._onDisconnect;
  }

  _handleDisconnect() {
    this.connected = false;
    this._rejectAll(new CardError(null, '卡片连接已断开'));
    this._onDisconnect?.();
  }

  async connect() {
    if (!this.device?.gatt) throw new CardError(null, '蓝牙设备不可用');
    this.device.addEventListener('gattserverdisconnected', this._handleDisconnect);
    const server = await this.device.gatt.connect();
    this._server = server;
    const service = await server.getPrimaryService(SERVICE_UUID);
    this._chars = {
      state: await service.getCharacteristic(STATE_UUID),
      control: await service.getCharacteristic(CONTROL_UUID),
      history: await service.getCharacteristic(HISTORY_UUID),
      xfer: await service.getCharacteristic(PET_XFER_UUID),
    };
    await this._bindNotifications();
    this.connected = true;
    try {
      await this.readState();
    } catch {
      // 部分固件会在订阅后主动推送 STATE，读失败不致命。
    }
    return this;
  }

  async _bindNotifications() {
    const { state, control, history, xfer } = this._chars;
    const started = [];
    if (state) {
      state.addEventListener('characteristicvaluechanged', (event) => {
        try {
          const bytes = toBytes(event.target.value);
          if (bytes.length >= CardState.byteLength) this._publishState(bytes);
        } catch (error) {
          console.warn('STATE 解析失败', error);
        }
      });
      started.push(state.startNotifications().catch(() => {}));
    }
    if (control) {
      control.addEventListener('characteristicvaluechanged', (event) => {
        this._onControlValue(toBytes(event.target.value));
      });
      started.push(control.startNotifications().catch(() => {}));
    }
    if (history) {
      history.addEventListener('characteristicvaluechanged', (event) => {
        this._onHistoryValue(toBytes(event.target.value));
      });
      started.push(history.startNotifications().catch(() => {}));
    }
    if (xfer) {
      xfer.addEventListener('characteristicvaluechanged', (event) => {
        const ack = parsePetXferAck(toBytes(event.target.value));
        if (!ack) return;
        const waiter = this._ack;
        if (waiter) {
          this._ack = null;
          waiter(ack.received > 0 ? ack.received : ack.offset);
        }
      });
      started.push(xfer.startNotifications().catch(() => {}));
    }
    await Promise.all(started);
  }

  _publishState(bytes) {
    this.state = CardState.fromBytes(bytes);
    this._onState?.(this.state);
  }

  async readState() {
    if (!this._chars.state) throw new CardError(null, 'STATE 特征值不可用');
    const value = await this._chars.state.readValue();
    this._publishState(toBytes(value));
    return this.state;
  }

  async startNotifications() {
    // connect() 已订阅；保留接口与 MockCard 对齐。
  }

  async _writeControl(op, payload) {
    if (!this.connected || !this._chars.control) {
      throw new CardError(null, '卡片未连接');
    }
    const request = buildControlRequest(op, payload);
    const characteristic = this._chars.control;
    if (typeof characteristic.writeValueWithResponse === 'function') {
      await characteristic.writeValueWithResponse(request);
    } else {
      await characteristic.writeValue(request);
    }
  }

  /**
   * 发送 CONTROL 请求并按 op 匹配通知响应。
   * @param {number} op
   * @param {Uint8Array} payload
   */
  async control(op, payload = new Uint8Array(0)) {
    if (this._pending.has(op)) {
      throw new CardError(null, '上一条指令还在等待卡片响应');
    }
    const promise = new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this._pending.delete(op);
        reject(new CardError(null, `等待卡片响应超时（op 0x${op.toString(16)}）`));
      }, CONTROL_TIMEOUT);
      this._pending.set(op, { resolve, reject, timer });
    });
    try {
      await this._writeControl(op, payload);
    } catch (error) {
      const pending = this._pending.get(op);
      if (pending) {
        clearTimeout(pending.timer);
        this._pending.delete(op);
        pending.reject(new CardError(null, `写入指令失败：${error.message}`));
      }
    }
    return promise;
  }

  _onControlValue(bytes) {
    if (bytes.length < 2) return;
    const op = bytes[0];
    const status = bytes[1];
    const data = bytes.subarray(2);

    // PET_LIST 是分片推送：每条 24 B，0xFF 结束。
    if (op === CONTROL_OP.PET_LIST && this._pendingList) {
      // 与 App 实现一致：只认 0xFF 结束标记，空包不结束（避免误吞首包）。
      if (data[0] === PetSlotInfo.terminator) {
        this._finishPetList(status);
        return;
      }
      const record = PetSlotInfo.fromRecord(data, this._pendingList.records.length);
      if (record) this._pendingList.records.push(record);
      return;
    }

    const pending = this._pending.get(op);
    if (!pending) return;
    clearTimeout(pending.timer);
    this._pending.delete(op);
    pending.resolve({ op, status, data: data.slice() });
  }

  _finishPetList(status) {
    const waiter = this._pendingList;
    if (!waiter) return;
    clearTimeout(waiter.timer);
    this._pendingList = null;
    if (status !== STATUS.OK) {
      waiter.reject(new CardError(status, statusLabel(status)));
    } else {
      waiter.resolve(waiter.records);
    }
  }

  _onHistoryValue(bytes) {
    if (!this._collectingHistory) return;
    for (let offset = 0; offset + TxRecord.byteLength <= bytes.length; offset += TxRecord.byteLength) {
      try {
        this._historySink.push(TxRecord.fromBytes(bytes, offset));
      } catch {
        break;
      }
    }
  }

  async syncHistory(sinceCount) {
    this._historySink = [];
    this._collectingHistory = true;
    try {
      const response = await this.control(
        CONTROL_OP.SYNC_REQ,
        new Uint8Array([sinceCount & 0xff, (sinceCount >>> 8) & 0xff, (sinceCount >>> 16) & 0xff, (sinceCount >>> 24) & 0xff]),
      );
      if (response.status !== STATUS.OK) {
        throw new CardError(response.status, statusLabel(response.status));
      }
      // 固件先推流水、再回响应；留一点时间收尾最后几包。
      await new Promise((resolve) => setTimeout(resolve, 250));
      return [...this._historySink].sort((a, b) => a.index - b.index);
    } finally {
      this._collectingHistory = false;
    }
  }

  async listPets() {
    if (this._pendingList) throw new CardError(null, '正在读取宠物仓库');
    const promise = new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this._pendingList = null;
        reject(new CardError(null, '读取宠物仓库超时'));
      }, 8000);
      this._pendingList = { records: [], resolve, reject, timer };
    });
    try {
      await this._writeControl(CONTROL_OP.PET_LIST, new Uint8Array(0));
    } catch (error) {
      const waiter = this._pendingList;
      if (waiter) {
        clearTimeout(waiter.timer);
        this._pendingList = null;
        waiter.reject(error);
      }
    }
    return promise;
  }

  async uploadPet(bytes, onProgress = () => {}) {
    const pkg = parsePetPackage(bytes);
    const crc = crc32(bytes);
    const beginPayload = new Uint8Array(10);
    const view = new DataView(beginPayload.buffer);
    view.setUint16(0, pkg.petId, true);
    view.setUint32(2, bytes.length, true);
    view.setUint32(6, crc, true);
    const begin = await this.control(CONTROL_OP.PET_BEGIN, beginPayload);
    if (begin.status !== STATUS.OK) throw new CardError(begin.status, statusLabel(begin.status));
    const slot = begin.data.length ? begin.data[0] : 0;

    let offset = 0;
    while (offset < bytes.length) {
      const size = Math.max(20, Math.min(this._chunkSize, bytes.length - offset));
      const end = Math.min(offset + size, bytes.length);
      const frame = buildPetXferFrame(offset, bytes.subarray(offset, end));
      const ack = this._waitAck();
      try {
        await this._writeXfer(frame);
      } catch {
        // MTU 比预期小：缩块重试，最低 14 B（BLE 默认 MTU 23，帧头 5 B）。
        this._ack = null;
        // 帧头占 5 B，最小 MTU 23 时可用数据只有 18 B，因此下限取 14 B。
        if (this._chunkSize <= 14) {
          throw new CardError(null, '宠物数据写入失败，请靠近卡片重试');
        }
        this._chunkSize = Math.max(14, Math.floor(this._chunkSize / 2));
        continue;
      }
      await ack;
      offset = end;
      onProgress(offset / bytes.length);
      // 给卡片一点时间落盘，避免 Write Without Response 洪泛。
      await new Promise((resolve) => setTimeout(resolve, 12));
    }

    const commitPayload = new Uint8Array([pkg.petId & 0xff, (pkg.petId >>> 8) & 0xff]);
    const commit = await this.control(CONTROL_OP.PET_COMMIT, commitPayload);
    if (commit.status !== STATUS.OK) throw new CardError(commit.status, statusLabel(commit.status));
    return { petId: pkg.petId, slot, bytesWritten: bytes.length };
  }

  async _writeXfer(frame) {
    const characteristic = this._chars.xfer;
    if (!characteristic) throw new CardError(null, 'PET_XFER 特征值不可用');
    if (typeof characteristic.writeValueWithoutResponse === 'function') {
      await characteristic.writeValueWithoutResponse(frame);
    } else {
      await characteristic.writeValue(frame);
    }
  }

  _waitAck() {
    return new Promise((resolve) => {
      let done = false;
      const timer = setTimeout(() => {
        if (done) return;
        done = true;
        if (this._ack === finish) this._ack = null;
        resolve(-1);
      }, ACK_TIMEOUT);
      const finish = (value) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        resolve(value);
      };
      this._ack = finish;
    });
  }

  async deletePet(petId) {
    const response = await this.control(
      CONTROL_OP.PET_DELETE,
      new Uint8Array([petId & 0xff, (petId >>> 8) & 0xff]),
    );
    if (response.status !== STATUS.OK) throw new CardError(response.status, statusLabel(response.status));
  }

  _rejectAll(error) {
    for (const [, pending] of this._pending) {
      clearTimeout(pending.timer);
      pending.reject(error);
    }
    this._pending.clear();
    if (this._pendingList) {
      clearTimeout(this._pendingList.timer);
      this._pendingList.reject(error);
      this._pendingList = null;
    }
  }

  async disconnect() {
    this._rejectAll(new CardError(null, '已断开卡片'));
    if (this.device) {
      this.device.removeEventListener?.('gattserverdisconnected', this._handleDisconnect);
      try {
        this.device.gatt?.disconnect();
      } catch {
        // ignore
      }
    }
    this.connected = false;
  }
}

function toBytes(dataView) {
  return new Uint8Array(dataView.buffer, dataView.byteOffset, dataView.byteLength);
}

export { PET_SLOT_COUNT };
