/**
 * 标准 CRC-32/ISO-HDLC（多项式 0xEDB88320，初值 0xFFFFFFFF，末尾异或 0xFFFFFFFF）。
 * 与 Python `zlib.crc32`、固件 `esp_crc32_le` 结果一致（契约 §1）。
 */

const TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i += 1) {
    let c = i;
    for (let k = 0; k < 8; k += 1) {
      c = (c & 1) !== 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c >>> 0;
  }
  return table;
})();

/**
 * 计算字节序列 [start, end) 的 CRC32，返回无符号 32 位整数。
 * @param {Uint8Array|number[]} bytes
 * @param {number} [start]
 * @param {number} [end]
 * @returns {number}
 */
export function crc32(bytes, start = 0, end = bytes.length) {
  let crc = 0xffffffff;
  for (let i = start; i < end; i += 1) {
    crc = TABLE[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

/** @param {string} text */
export function crc32String(text) {
  return crc32(new TextEncoder().encode(text));
}

/** `pin_hash = crc32(ASCII("AIPASS" + 4 位数字密码))`（契约 §3）。 */
export function pinHash(pin) {
  return crc32String(`AIPASS${pin}`);
}

/** 无符号 32 位整数 → `0x1234abcd`。 */
export function hex32(value) {
  return `0x${(value >>> 0).toString(16).padStart(8, '0')}`;
}
