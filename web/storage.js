/**
 * 极简本地存储：优先 localStorage，隐私模式/无痕下自动退回内存。
 */

/** @param {Storage|undefined} backend */
export function createJsonStore(prefix = 'aipass.web.v2', backend = safeLocalStorage()) {
  return {
    get(key, fallback = null) {
      if (!backend) return fallback;
      try {
        const raw = backend.getItem(`${prefix}:${key}`);
        return raw === null ? fallback : JSON.parse(raw);
      } catch {
        return fallback;
      }
    },
    set(key, value) {
      if (!backend) return;
      try {
        backend.setItem(`${prefix}:${key}`, JSON.stringify(value));
      } catch {
        // 配额满或隐私模式：忽略，页面仍可继续用
      }
    },
    remove(key) {
      if (!backend) return;
      try {
        backend.removeItem(`${prefix}:${key}`);
      } catch {
        // ignore
      }
    },
  };
}

export function createMemoryStore() {
  const map = new Map();
  return {
    get(key, fallback = null) {
      return map.has(key) ? map.get(key) : fallback;
    },
    set(key, value) {
      map.set(key, value);
    },
    remove(key) {
      map.delete(key);
    },
  };
}

function safeLocalStorage() {
  try {
    return typeof localStorage === 'undefined' ? undefined : localStorage;
  } catch {
    return undefined;
  }
}
