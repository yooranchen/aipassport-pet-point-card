import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {
  PET_FRAME_BYTES,
  PET_HEADER_LENGTH,
  PetFormatError,
  PetImportError,
  decodeFrameRgba,
  inspectPetBytes,
  parsePetPackage,
  rgb565ToRgb,
} from '../pet-package.js';
import { crc32 } from '../crc32.js';

const PET_FILES = [
  ['fire.pet', 101, 1, '火羽团雀', '#E8603C'],
  ['water.pet', 102, 2, '浪花小鲸', '#3D9BE9'],
  ['volt.pet', 103, 3, '紫电小貂', '#8E6FE0'],
  ['leaf.pet', 104, 4, '苔藓球宝', '#4CAF6D'],
  ['frost.pet', 105, 5, '霜尾冰狐', '#66C6D8'],
  ['stone.pet', 106, 6, '晶背小熊', '#A9744F'],
  ['star.pet', 107, 7, '星屑小灵', '#F2B530'],
];

const readPet = (name) => new Uint8Array(fs.readFileSync(new URL(`../pets/${name}`, import.meta.url)));

test('真实 7 个 .pet 全部可解析且结构一致', () => {
  for (const [file, id, element, name] of PET_FILES) {
    const bytes = readPet(file);
    assert.equal(bytes.length, 27840, file);
    const pkg = parsePetPackage(bytes);
    assert.equal(pkg.petId, id, file);
    assert.equal(pkg.element, element, file);
    assert.equal(pkg.name, name, file);
    assert.equal(pkg.formatVersion, 1);
    assert.equal(pkg.forms.length, 4);
    assert.equal(pkg.byteLength, 27840);
    for (const form of pkg.forms) {
      assert.equal(form.frameCount, 6);
      assert.equal(form.width, 48);
      assert.equal(form.height, 48);
      assert.equal(form.bpp, 4);
      assert.equal(form.palette.length, 16);
      assert.equal(form.frames.length, 6);
      assert.equal(form.frames[0].length, PET_FRAME_BYTES);
    }
    const payloadLength = bytes.length - PET_HEADER_LENGTH;
    assert.equal(payloadLength, 4 * (8 + 32 + 6 * PET_FRAME_BYTES));
  }
});

test('调色板索引 0 解码为透明背景，其余像素不透明', () => {
  const pkg = parsePetPackage(readPet('fire.pet'));
  const rgba = decodeFrameRgba(pkg, 0, 0);
  assert.equal(rgba.length, 48 * 48 * 4);
  let transparent = 0;
  let opaque = 0;
  for (let i = 0; i < 48 * 48; i += 1) {
    if (rgba[i * 4 + 3] === 0) transparent += 1;
    else opaque += 1;
  }
  assert.ok(transparent > 0, '应有透明背景像素');
  assert.ok(opaque > 0, '应有宠物实体像素');
});

test('RGB565 转 RGB888', () => {
  assert.deepEqual(rgb565ToRgb(0xf800), [255, 0, 0]);
  assert.deepEqual(rgb565ToRgb(0x07e0), [0, 255, 0]);
  assert.deepEqual(rgb565ToRgb(0x001f), [0, 0, 255]);
  assert.deepEqual(rgb565ToRgb(0xffff), [255, 255, 255]);
  assert.deepEqual(rgb565ToRgb(0x0000), [0, 0, 0]);
});

test('magic 错误被拒绝', () => {
  const bytes = readPet('fire.pet').slice();
  bytes.set([0x41, 0x50, 0x45, 0x58], 0);
  assert.throws(() => parsePetPackage(bytes), PetFormatError);
  assert.throws(() => inspectPetBytes(bytes), PetImportError);
  try {
    inspectPetBytes(bytes);
  } catch (error) {
    assert.match(error.message, /APET/);
  }
});

test('payload CRC 损坏被拒绝', () => {
  const bytes = readPet('water.pet').slice();
  bytes[100] ^= 0xff;
  assert.throws(() => parsePetPackage(bytes), /CRC32/);
  assert.throws(() => inspectPetBytes(bytes), PetImportError);
});

test('长度声明与实际不一致被拒绝', () => {
  const bytes = readPet('leaf.pet').slice();
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  view.setUint32(24, view.getUint32(24, true) - 1, true);
  assert.throws(() => parsePetPackage(bytes), /payload 长度不符/);
});

test('文件截断与尾部多余字节被拒绝', () => {
  const bytes = readPet('volt.pet');
  assert.throws(() => parsePetPackage(bytes.subarray(0, 100)), PetFormatError);
  const longer = new Uint8Array(bytes.length + 1);
  longer.set(bytes);
  assert.throws(() => parsePetPackage(longer), /长度不符/);
});

test('不支持的格式版本被拒绝', () => {
  const bytes = readPet('star.pet').slice();
  bytes[4] = 2;
  assert.throws(() => parsePetPackage(bytes), /格式版本/);
});

test('inspectPetBytes 返回可读预览并限制体积', () => {
  const preview = inspectPetBytes(readPet('stone.pet'));
  assert.equal(preview.petId, 106);
  assert.equal(preview.name, '晶背小熊');
  assert.equal(preview.element, 6);
  assert.equal(preview.totalFrames, 24);
  assert.match(preview.sizeLabel, /KB/);
  assert.match(preview.summary, /晶背小熊/);

  const huge = new Uint8Array(600 * 1024);
  huge.set(new TextEncoder().encode('APET'), 0);
  assert.throws(() => inspectPetBytes(huge), /宠物包过大/);
});

test('CRC 计算范围与文件头声明一致', () => {
  for (const [file] of PET_FILES) {
    const bytes = readPet(file);
    const declared = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getUint32(28, true);
    assert.equal(crc32(bytes, PET_HEADER_LENGTH), declared, file);
  }
});
