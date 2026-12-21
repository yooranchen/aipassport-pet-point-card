/**
 * 生成 PWA 图标（无第三方依赖）：橙色圆角方块 + 奶油白爪印。
 * 用法：node scripts/make-icons.mjs
 */

import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';
import { crc32 } from '../crc32.js';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const outDir = path.join(root, 'icons');
fs.mkdirSync(outDir, { recursive: true });

const ORANGE = [255, 159, 67];
const CREAM = [255, 248, 238];
const SS = 4;

function insideRoundedRect(x, y, size, radius) {
  const half = size / 2;
  const dx = Math.abs(x - half) - (half - radius);
  const dy = Math.abs(y - half) - (half - radius);
  if (dx > 0 && dy > 0) return dx * dx + dy * dy <= radius * radius;
  return Math.max(dx, dy) <= radius;
}

function insideEllipse(x, y, cx, cy, rx, ry) {
  const dx = (x - cx) / rx;
  const dy = (y - cy) / ry;
  return dx * dx + dy * dy <= 1;
}

function pawCoverage(x, y, scale = 1) {
  const cx = 0.5;
  const cy = 0.5;
  const points = [
    [0.5, 0.655, 0.17, 0.135],
    [0.295, 0.435, 0.078, 0.09],
    [0.5, 0.35, 0.083, 0.095],
    [0.705, 0.435, 0.078, 0.09],
  ];
  return points.some(([px, py, rx, ry]) =>
    insideEllipse(x, y, cx + (px - cx) * scale, cy + (py - cy) * scale, rx * scale, ry * scale),
  );
}

function render(size, { maskable = false } = {}) {
  const pixels = Buffer.alloc(size * size * 4);
  const radius = maskable ? 0 : size * 0.225;
  const pawScale = maskable ? 0.68 : 1;
  for (let y = 0; y < size; y += 1) {
    for (let x = 0; x < size; x += 1) {
      let bgHits = 0;
      let pawHits = 0;
      for (let sy = 0; sy < SS; sy += 1) {
        for (let sx = 0; sx < SS; sx += 1) {
          const px = x + (sx + 0.5) / SS;
          const py = y + (sy + 0.5) / SS;
          const inBg = maskable || insideRoundedRect(px, py, size, radius);
          if (!inBg) continue;
          bgHits += 1;
          if (pawCoverage(px / size, py / size, pawScale)) pawHits += 1;
        }
      }
      const offset = (y * size + x) * 4;
      const total = SS * SS;
      if (!bgHits) {
        pixels[offset + 3] = 0;
        continue;
      }
      const pawRatio = pawHits / bgHits;
      pixels[offset] = Math.round(ORANGE[0] * (1 - pawRatio) + CREAM[0] * pawRatio);
      pixels[offset + 1] = Math.round(ORANGE[1] * (1 - pawRatio) + CREAM[1] * pawRatio);
      pixels[offset + 2] = Math.round(ORANGE[2] * (1 - pawRatio) + CREAM[2] * pawRatio);
      pixels[offset + 3] = Math.round((bgHits / total) * 255);
    }
  }
  return encodePng(size, size, pixels);
}

function chunk(type, data) {
  const typeBytes = Buffer.from(type, 'ascii');
  const body = Buffer.concat([typeBytes, data]);
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length, 0);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(body), 0);
  return Buffer.concat([length, body, crc]);
}

function encodePng(width, height, rgba) {
  const signature = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // RGBA
  ihdr[10] = 0;
  ihdr[11] = 0;
  ihdr[12] = 0;
  const raw = Buffer.alloc((width * 4 + 1) * height);
  for (let y = 0; y < height; y += 1) {
    raw[y * (width * 4 + 1)] = 0;
    rgba.copy(raw, y * (width * 4 + 1) + 1, y * width * 4, (y + 1) * width * 4);
  }
  const idat = zlib.deflateSync(raw, { level: 9 });
  return Buffer.concat([
    signature,
    chunk('IHDR', ihdr),
    chunk('IDAT', idat),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

fs.writeFileSync(path.join(outDir, 'icon-192.png'), render(192));
fs.writeFileSync(path.join(outDir, 'icon-512.png'), render(512));
fs.writeFileSync(path.join(outDir, 'icon-maskable-512.png'), render(512, { maskable: true }));
console.log('icons written to', outDir);
