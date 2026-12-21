/**
 * `.pet` 资源包解析（契约 §4）。
 *
 * 结构：32 B 文件头 + 4 个形态（蛋/幼体/成长体/进阶体）。
 * 每形态：8 B 头 + 32 B 调色板（16 × RGB565）+ frame_count × 1152 B（48×48，4bpp）。
 */

import { crc32 } from './crc32.js';
import { ByteReader } from './protocol.js';

export const PET_MAGIC = 'APET';
export const PET_HEADER_LENGTH = 32;
export const PET_FORM_COUNT = 4;
export const PET_PALETTE_SIZE = 16;
export const PET_FRAME_WIDTH = 48;
export const PET_FRAME_HEIGHT = 48;
export const PET_BITS_PER_PIXEL = 4;
export const PET_FRAME_BYTES = (PET_FRAME_WIDTH * PET_FRAME_HEIGHT * PET_BITS_PER_PIXEL) / 8;
export const PET_IDLE_FRAMES = 4;
export const PET_CELEBRATION_FRAMES = 2;
export const MAX_PET_BYTES = 512 * 1024;

export class PetFormatError extends Error {
  constructor(message) {
    super(message);
    this.name = 'PetFormatError';
  }
}

export class PetImportError extends Error {
  constructor(message) {
    super(message);
    this.name = 'PetImportError';
  }
}

/**
 * 严格解析 `.pet`；任何结构问题都会抛出 [PetFormatError]。
 * @param {Uint8Array|ArrayBuffer} input
 */
export function parsePetPackage(input) {
  const bytes = input instanceof Uint8Array ? input : new Uint8Array(input);
  if (bytes.length < PET_HEADER_LENGTH) {
    throw new PetFormatError(`文件过短：${bytes.length} < ${PET_HEADER_LENGTH}`);
  }
  const reader = new ByteReader(bytes);
  const magic = new TextDecoder('ascii').decode(reader.bytes(4));
  if (magic !== PET_MAGIC) {
    throw new PetFormatError(`magic 不匹配：${JSON.stringify(magic)}，应为 "APET"`);
  }
  const formatVersion = reader.u8();
  if (formatVersion !== 1) {
    throw new PetFormatError(`不支持的格式版本：${formatVersion}`);
  }
  const element = reader.u8();
  const petId = reader.u16();
  const name = reader.fixedString(16);
  const payloadLength = reader.u32();
  const payloadCrc = reader.u32();

  if (bytes.length - PET_HEADER_LENGTH !== payloadLength) {
    throw new PetFormatError(
      `payload 长度不符：声明 ${payloadLength}，实际 ${bytes.length - PET_HEADER_LENGTH}`,
    );
  }
  const actualCrc = crc32(bytes, PET_HEADER_LENGTH, bytes.length);
  if (actualCrc !== payloadCrc) {
    throw new PetFormatError('payload CRC32 不符，文件可能已损坏');
  }

  const forms = [];
  for (let index = 0; index < PET_FORM_COUNT; index += 1) {
    if (reader.remaining < 8 + PET_PALETTE_SIZE * 2) {
      throw new PetFormatError(`形态 ${index} 头部不完整`);
    }
    const frameCount = reader.u8();
    const width = reader.u8();
    const height = reader.u8();
    const bpp = reader.u8();
    const reserved = reader.u32();
    if (width === 0 || height === 0) {
      throw new PetFormatError(`形态 ${index} 尺寸非法：${width}×${height}`);
    }
    if (bpp !== PET_BITS_PER_PIXEL) {
      throw new PetFormatError(`形态 ${index} 仅支持 4bpp，实际 ${bpp}`);
    }
    const palette = [];
    for (let p = 0; p < PET_PALETTE_SIZE; p += 1) palette.push(reader.u16());

    const frameByteLength = (width * height * bpp) / 8;
    const frames = [];
    for (let f = 0; f < frameCount; f += 1) {
      frames.push(reader.bytes(frameByteLength));
    }
    forms.push({ frameCount, width, height, bpp, reserved, palette, frames });
  }
  if (reader.remaining !== 0) {
    throw new PetFormatError(`payload 尾部多余 ${reader.remaining} 字节`);
  }
  return {
    formatVersion,
    element,
    petId,
    name: name.trim(),
    forms,
    byteLength: bytes.length,
  };
}

/**
 * 上传前的家长可读校验（长度上限、魔数、结构、CRC）。
 * @param {Uint8Array|ArrayBuffer} input
 */
export function inspectPetBytes(input) {
  const bytes = input instanceof Uint8Array ? input : new Uint8Array(input);
  if (bytes.length === 0) {
    throw new PetImportError('文件是空的，请重新选择 .pet 文件');
  }
  if (bytes.length < PET_HEADER_LENGTH) {
    throw new PetImportError(`文件太短（${bytes.length} 字节），不是有效的 .pet 宠物包`);
  }
  if (bytes.length > MAX_PET_BYTES) {
    throw new PetImportError(
      `宠物包过大（${(bytes.length / 1024).toFixed(0)} KB），请使用不超过 ${MAX_PET_BYTES / 1024} KB 的文件`,
    );
  }
  const magic = new TextDecoder('ascii').decode(bytes.subarray(0, 4));
  if (magic !== PET_MAGIC) {
    throw new PetImportError('这不是 .pet 宠物包（文件头应为 “APET”）');
  }
  try {
    const pkg = parsePetPackage(bytes);
    const totalFrames = pkg.forms.reduce((sum, form) => sum + form.frameCount, 0);
    return {
      petId: pkg.petId,
      element: pkg.element,
      name: pkg.name || `宠物 #${pkg.petId}`,
      byteLength: bytes.length,
      totalFrames,
      sizeLabel: formatByteSize(bytes.length),
      summary: `${pkg.name || `宠物 #${pkg.petId}`} · ${bytes.length} B · ${totalFrames} 帧`,
      package: pkg,
    };
  } catch (error) {
    if (error instanceof PetFormatError) {
      throw new PetImportError(`宠物包校验失败：${error.message}`);
    }
    throw new PetImportError(`宠物包解析失败：${error.message}`);
  }
}

export function formatByteSize(byteLength) {
  if (byteLength < 1024) return `${byteLength} B`;
  const kb = byteLength / 1024;
  if (kb < 1024) return `${kb.toFixed(1)} KB`;
  return `${(kb / 1024).toFixed(2)} MB`;
}

/** RGB565 → `[r, g, b]`。 */
export function rgb565ToRgb(value) {
  const r = (value >> 11) & 0x1f;
  const g = (value >> 5) & 0x3f;
  const b = value & 0x1f;
  return [(r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2)];
}

/**
 * 把某形态某帧解码成 RGBA8888（索引 0 → 透明）。
 * @returns {Uint8ClampedArray}
 */
export function decodeFrameRgba(pkg, stage, frameIndex, { transparentBackground = true } = {}) {
  const form = pkg.forms[Math.min(Math.max(stage, 0), pkg.forms.length - 1)];
  if (!form || form.frames.length === 0) {
    throw new PetFormatError(`阶段 ${stage} 没有帧数据`);
  }
  const packed = form.frames[((frameIndex % form.frames.length) + form.frames.length) % form.frames.length];
  const pixels = form.width * form.height;
  const out = new Uint8ClampedArray(pixels * 4);
  for (let i = 0; i < pixels; i += 1) {
    const byte = packed[i >> 1];
    const nibble = (i & 1) === 0 ? (byte >> 4) & 0x0f : byte & 0x0f;
    if (nibble === 0 && transparentBackground) continue;
    const [r, g, b] = rgb565ToRgb(form.palette[nibble]);
    const offset = i * 4;
    out[offset] = r;
    out[offset + 1] = g;
    out[offset + 2] = b;
    out[offset + 3] = 255;
  }
  return out;
}

/**
 * 在 canvas 上画一帧：48×48 最近邻放大，保持像素风。
 * @param {HTMLCanvasElement} canvas
 */
export function drawPetFrame(canvas, pkg, stage, frameIndex, scale = 3) {
  const form = pkg.forms[Math.min(Math.max(stage, 0), pkg.forms.length - 1)];
  if (!form || form.frames.length === 0) return;
  const width = form.width;
  const height = form.height;
  const rgba = decodeFrameRgba(pkg, stage, frameIndex);
  const offscreen = document.createElement('canvas');
  offscreen.width = width;
  offscreen.height = height;
  const offCtx = offscreen.getContext('2d');
  offCtx.putImageData(new ImageData(rgba, width, height), 0, 0);

  canvas.width = width * scale;
  canvas.height = height * scale;
  const ctx = canvas.getContext('2d');
  ctx.imageSmoothingEnabled = false;
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  ctx.drawImage(offscreen, 0, 0, canvas.width, canvas.height);
}
