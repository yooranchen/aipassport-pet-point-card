import test from 'node:test';
import assert from 'node:assert/strict';
import zlib from 'node:zlib';
import { crc32, crc32String, pinHash, hex32 } from '../crc32.js';

test('CRC32 契约向量：pin_hash', () => {
  assert.equal(crc32String('AIPASS1234'), 0x1897cc42);
  assert.equal(crc32String('AIPASS0000'), 0x8fefe893);
  assert.equal(pinHash('1234'), 0x1897cc42);
  assert.equal(hex32(pinHash('1234')), '0x1897cc42');
});

test('CRC32 与 zlib.crc32 一致', () => {
  const samples = [
    '',
    'a',
    'hello 世界',
    'AIPASS9999',
    'The quick brown fox jumps over the lazy dog',
  ];
  for (const text of samples) {
    assert.equal(crc32String(text), zlib.crc32(Buffer.from(text, 'utf8')), text);
  }
  const bytes = Uint8Array.from({ length: 4096 }, (_, i) => (i * 37) & 0xff);
  assert.equal(crc32(bytes), zlib.crc32(Buffer.from(bytes)));
  assert.equal(crc32(new Uint8Array(0)), 0);
});

test('CRC32 支持区间计算', () => {
  const bytes = new TextEncoder().encode('xxAPET-payloadyy');
  assert.equal(crc32(bytes, 2, 14), zlib.crc32(Buffer.from(bytes.subarray(2, 14))));
});
