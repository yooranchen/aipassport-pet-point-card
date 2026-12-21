#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
对比本地 Git 变更文件与线上服务器（SFTP/SSH 同一台机器）上的文件是否一致，
并在确认后把不一致的文件上传到服务器（部署本仓库的 web/ 静态站点）。

默认行为：只读比对，绝不上传、绝不删除。
上传必须手动输入确认词才会执行；清理线上多余文件也有独立的二次确认。

  python3 tools/remote_diff.py                      # 交互选择提交
  python3 tools/remote_diff.py --commit c2b40756    # 指定提交
  python3 tools/remote_diff.py --from c2b40756      # 指定提交（含本身）到 HEAD 的所有变更
  python3 tools/remote_diff.py --range master..HEAD # 指定区间
  python3 tools/remote_diff.py --uncommitted        # 未提交改动（含未跟踪文件）
  python3 tools/remote_diff.py --uncommitted --sync # 对比 → 手动确认 → 上传

路径映射：仓库内的 web/ 目录 == 线上 --remote-path（即 web/index.html 对应
<remotePath>/index.html）。只想部署仓库的其它子目录或整个仓库，用 --src 指定。

连接配置默认读取 tools/sftp.json（脚本同目录），没有时再找仓库根目录的
.vscode/sftp.json（host / username / remotePath / port / privateKeyPath），
可用 --host / --user / --port / --identity / --remote-path 覆盖。
模板见 tools/sftp.example.json，完整说明见 tools/README.md。
"""

import argparse
import base64
import datetime
import fnmatch
import glob
import hashlib
import json
import os
import shlex
import subprocess
import sys

DEFAULT_SRC_DIR = "web"              # 仓库内要部署的子目录（映射到线上 remotePath）
BACKUP_DIR = ".deploy_backup"        # 线上备份根目录，镜像真实目录结构
# 只比对/部署站点运行需要的文件。不部署的内容在这里显式排除（均为相对部署目录的路径）：
#   test/、scripts/、*.md、package.json 只用于本地开发与测试，线上不需要
# 不确定线上要不要某个文件，就加 --no-default-excludes 后手动 --include。
DEFAULT_EXCLUDES = ["test/", "scripts/", "*.md", "package.json"]
DEFAULT_HISTORY_LIMIT = 25
CONFIRM_WORD = "UPLOAD"

# 状态含义
ST_OK = "OK"           # 一致
ST_DIFF = "DIFF"       # 两侧都有但内容不同
ST_MISSING = "MISSING" # 本地有、线上没有
ST_NEWER = "NEWER"     # 线上是更新的工作区版本（该提交版本未单独上过线）
ST_EXTRA = "EXTRA"     # 本地已删除（或改名前的旧路径），线上仍存在
ST_GONE = "GONE"       # 本地已删除，线上也没有
ST_SKIP = "SKIP"       # 被排除规则过滤

STATUS_ORDER = [ST_DIFF, ST_MISSING, ST_NEWER, ST_EXTRA, ST_GONE, ST_OK, ST_SKIP]


class Fatal(Exception):
    pass


# --------------------------------------------------------------------------
# 部署目录（仓库子目录）与仓库相对路径的换算
# --------------------------------------------------------------------------

def norm_src_dir(value):
    """规范化 --src：空 / . / ./ 都视为仓库根目录，其余去掉首尾斜杠。"""
    v = (value or "").replace("\\", "/").strip().strip("/")
    if v in ("", "."):
        return "."
    while v.startswith("./"):
        v = v[2:]
    return v or "."


def src_dir_prefix(src_dir):
    return "" if src_dir == "." else src_dir.rstrip("/") + "/"


def to_src_path(repo_rel, src_dir):
    """仓库相对路径 → 部署目录相对路径；不在部署目录内返回 None。"""
    rel = repo_rel.replace("\\", "/")
    prefix = src_dir_prefix(src_dir)
    if not prefix:
        if rel == ".." or rel.startswith("../"):
            return None
        return rel
    if rel.startswith(prefix) and len(rel) > len(prefix):
        return rel[len(prefix):]
    return None


def to_repo_path(src_rel, src_dir):
    """部署目录相对路径 → 仓库相对路径。"""
    return src_dir_prefix(src_dir) + src_rel


def local_file_path(repo, src_dir, src_rel):
    """部署目录相对路径 → 本地磁盘绝对路径。"""
    return os.path.join(repo, to_repo_path(src_rel, src_dir))


def scope_changes(changes, src_dir):
    """把仓库相对路径的变更收敛到部署目录内（路径改为部署目录相对路径）。

    changes 与 parse_name_status 同构：[(status, path, old_path)]。
    返回 (scoped_changes, ignored_count)，ignored_count 是被忽略的部署目录外路径数。
    """
    scoped, ignored = [], 0
    for st, path, old in changes:
        code = st[0]
        new_rel = to_src_path(path, src_dir)
        old_rel = to_src_path(old, src_dir) if old else None
        if code == "C":                        # 复制不影响源路径，只把新路径当新增
            if new_rel:
                scoped.append(("A", new_rel, None))
            else:
                ignored += 1
        elif code == "R":                      # 改名：按新旧路径是否落在部署目录内拆开
            if new_rel and old_rel:
                scoped.append(("R", new_rel, old_rel))
            elif new_rel:
                scoped.append(("A", new_rel, None))
            elif old_rel:
                scoped.append(("D", old_rel, None))
                ignored += 1
            else:
                ignored += 1
        elif new_rel:
            scoped.append((st, new_rel, None))
        else:
            ignored += 1
    return scoped, ignored


# --------------------------------------------------------------------------
# git 辅助
# --------------------------------------------------------------------------

def git(repo, *args, **kwargs):
    check = kwargs.pop("check", True)
    input_bytes = kwargs.pop("input_bytes", None)
    if kwargs:
        raise TypeError("未知参数：%s" % ", ".join(kwargs))
    proc = subprocess.run(["git", "-C", repo] + list(args), input=input_bytes,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and proc.returncode != 0:
        raise Fatal("git %s 失败：%s" % (" ".join(args),
                                         proc.stderr.decode("utf-8", "replace").strip()))
    return proc.stdout


def repo_root():
    proc = subprocess.run(["git", "rev-parse", "--show-toplevel"],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode != 0:
        raise Fatal("当前目录不在 Git 仓库内")
    return proc.stdout.decode("utf-8", "surrogateescape").strip()


def parse_name_status(raw):
    """解析 git --name-status -z 输出，返回 [(status, path, old_path)]。"""
    parts = raw.split(b"\0")
    if parts and parts[-1] == b"":
        parts.pop()
    changes, i = [], 0
    while i < len(parts):
        st = parts[i].decode("utf-8", "surrogateescape")
        i += 1
        if not st:
            continue
        if st[0] in "RC":                      # 改名 / 复制：后面跟新旧两个路径
            old = parts[i].decode("utf-8", "surrogateescape")
            new = parts[i + 1].decode("utf-8", "surrogateescape")
            i += 2
            changes.append((st, new, old))
        else:
            changes.append((st, parts[i].decode("utf-8", "surrogateescape"), None))
            i += 1
    return changes


def commit_parents(repo, ref):
    out = git(repo, "rev-list", "--parents", "-n", "1", ref).decode().split()
    return out[1:]


def collect_commit_changes(repo, ref):
    sha = git(repo, "rev-parse", "--verify", ref + "^{commit}").decode().strip()
    parents = commit_parents(repo, sha)
    if len(parents) > 1:                       # 合并提交：以第一个父提交为基准
        raw = git(repo, "diff-tree", "-r", "--no-commit-id", "--name-status",
                  "-z", "--find-renames", parents[0], sha)
        note = "合并提交，按第一父提交 %s 对比" % parents[0][:8]
    else:
        raw = git(repo, "diff-tree", "-r", "--root", "--no-commit-id",
                  "--name-status", "-z", "--find-renames", sha)
        note = ""
    subject = git(repo, "log", "-1", "--format=%s", sha).decode("utf-8", "replace").strip()
    return sha, parse_name_status(raw), note, subject


def resolve_commit(repo, ref):
    return git(repo, "rev-parse", "--verify", ref + "^{commit}").decode().strip()


def collect_range_changes(repo, rng):
    raw = git(repo, "diff", "--name-status", "-z", "--find-renames", rng)
    return parse_name_status(raw)


def collect_from_changes(repo, start_ref, end_ref="HEAD"):
    """收集 start_ref（含该提交本身）到 end_ref 之间所有提交涉及的文件变更。

    汇总区间内各提交（合并提交以第一父提交为基准）触及过的全部路径，再按路径在
    end_ref 是否存在标记为 M / D：存在的参与哈希比对，不存在的用于检查并清理线上残留。
    返回 (changes, start_sha, end_sha, commit_count, note)。
    """
    end_ref = end_ref or "HEAD"
    start = resolve_commit(repo, start_ref)
    end = resolve_commit(repo, end_ref)
    if start != end:
        proc = subprocess.run(
            ["git", "-C", repo, "merge-base", "--is-ancestor", start, end],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if proc.returncode != 0:
            raise Fatal("起始提交 %s 不是 %s（%s）的祖先提交，无法按「该提交及之后」对比"
                        % (start[:8], end_ref, end[:8]))

    lines = [l.split() for l in git(repo, "rev-list", "--parents",
                                    "%s..%s" % (start, end)).decode().splitlines() if l.strip()]
    lines.append([start] + commit_parents(repo, start))
    payload = "".join("%s\n" % " ".join(cols[:2] if len(cols) > 1 else cols[:1])
                      for cols in lines).encode("ascii")
    raw = git(repo, "diff-tree", "-r", "--root", "--no-commit-id", "--name-status",
              "-z", "--find-renames", "--stdin", input_bytes=payload)
    touched = set()
    for st, path, old in parse_name_status(raw):
        touched.add(path)
        if old and st[0] == "R":             # 复制不影响源路径，无需纳入
            touched.add(old)

    existing = set(git(repo, "ls-tree", "-r", "-z", "--name-only", end)
                   .decode("utf-8", "surrogateescape").split("\0"))
    changes = [(("M" if p in existing else "D"), p, None) for p in sorted(touched)]

    start_parents = lines[-1][1:]
    if not start_parents:
        note = "起始为根提交"
    elif len(start_parents) > 1:
        note = "起始为合并提交，按第一父提交 %s 为基准" % start_parents[0][:8]
    else:
        note = ""
    return changes, start, end, len(lines), note


def strip_line_comment(line):
    """去掉行尾注释：`path/file.php    # 说明` → `path/file.php`。

    只在 # 前有空白时才算注释，避免误伤文件名里真的带 # 的情况。
    """
    idx = line.find("#")
    while idx != -1:
        if idx == 0 or line[idx - 1] in " \t":
            return line[:idx]
        idx = line.find("#", idx + 1)
    return line


def expand_glob(src_root, pattern):
    """在部署目录内展开通配符（支持 **），只返回部署目录内的文件（相对路径）。"""
    root = os.path.realpath(src_root)
    hits = []
    for full in sorted(glob.glob(os.path.join(root, pattern), recursive=True)):
        if os.path.isfile(full):
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            if not (rel == ".." or rel.startswith("../")):
                hits.append(rel)
    return hits


def expand_glob_abs(src_root, pattern):
    """展开放到绝对路径上的通配符，只返回部署目录内的文件（相对路径）。"""
    root = os.path.realpath(src_root)
    hits = []
    for full in sorted(glob.glob(pattern, recursive=True)):
        if not os.path.isfile(full):
            continue
        real = os.path.realpath(full)
        if real.startswith(root + os.sep):
            hits.append(os.path.relpath(real, root).replace(os.sep, "/"))
    return hits


def normalize_paths(repo, src_dir, raw_paths):
    """把手动给的路径列表整理成「部署目录相对路径」。

    支持的写法（默认部署目录为 web/）：
      index.html                            部署目录内相对路径
      web/index.html                        仓库相对路径（自动去掉 web/ 前缀）
      icons/                                目录，展开成目录下所有文件
      web/ 或 .                             整个部署目录（首次部署整站用）
      test/*.mjs                            通配符（支持 **）
      /abs/path/to/web/index.html           绝对路径，需在部署目录内
      index.html  # 说明                    行尾注释会被忽略
      # 整行注释                            跳过

    返回 (changes, problems)。changes 与 parse_name_status 同构：[(st, path, old)]，
    其中 path 均为部署目录相对路径。
    """
    root = os.path.realpath(repo)
    src_root = os.path.realpath(os.path.join(root, src_dir) if src_dir != "." else root)
    prefix = src_dir_prefix(src_dir)
    changes, problems, seen = [], [], set()

    def add(rel):
        rel = rel.replace(os.sep, "/")
        if rel not in seen:
            seen.add(rel)
            changes.append(("M", rel, None))

    def outside_note():
        if src_dir == ".":
            return "不在当前仓库内"
        return "不在部署目录 %s/ 内" % src_dir

    def add_tree(dirpath, raw_line):
        found = 0
        for walk_root, _, files in os.walk(dirpath):
            for name in sorted(files):
                add(os.path.relpath(os.path.join(walk_root, name), src_root))
                found += 1
        if not found:
            problems.append((raw_line.strip(), "目录下没有文件"))

    for raw in raw_paths:
        line = strip_line_comment(raw).strip().strip("'\"")
        if not line:
            continue
        is_glob = any(c in line for c in "*?[")

        if os.path.isabs(line):
            if is_glob:
                hits = expand_glob_abs(src_root, line)
                if not hits:
                    problems.append((raw.strip(), "通配符没有匹配到文件"))
                for h in hits:
                    add(h)
                continue
            abspath = os.path.realpath(line)
            if abspath == src_root:
                add_tree(src_root, raw)
                continue
            if not abspath.startswith(src_root + os.sep):
                problems.append((raw.strip(), outside_note()))
                continue
            add(os.path.relpath(abspath, src_root))
            continue

        rel = line.replace("\\", "/")
        if prefix and (rel == src_dir or rel == prefix):
            rel = ""
        elif prefix and rel.startswith(prefix):
            rel = rel[len(prefix):]
        rel = os.path.normpath(rel).replace(os.sep, "/")
        if rel in ("", "."):                   # 整个部署目录
            add_tree(src_root, raw)
            continue
        if rel == ".." or rel.startswith("../"):
            problems.append((raw.strip(), outside_note()))
            continue

        if is_glob:
            hits = expand_glob(src_root, rel)
            if not hits:
                problems.append((raw.strip(), "通配符没有匹配到文件"))
            for h in hits:
                add(h)
            continue

        abspath = os.path.realpath(os.path.join(src_root, rel))
        if abspath != src_root and not abspath.startswith(src_root + os.sep):
            problems.append((raw.strip(), outside_note()))
            continue

        if os.path.isdir(abspath):
            add_tree(abspath, raw)
            continue

        if not os.path.exists(abspath):
            problems.append((raw.strip(), "本地不存在"))
            continue

        add(os.path.relpath(abspath, src_root))

    return changes, problems


def read_paths_text(text):
    return [l for l in text.splitlines() if l.strip()]


def confirm_changes(changes, desc):
    """列出手头要对比/同步的文件，等用户输入 1（或 y）才继续。

    changes 是 [(status, path, old)]。返回 True 继续，False 表示已取消/中止。
    """
    if not changes:
        return True
    print("")
    print("%s，共 %d 个文件：" % (desc, len(changes)))
    for i, (_, p, _) in enumerate(changes, 1):
        print("  %3d) %s" % (i, p))
    if not sys.stdin.isatty():
        print("\n（当前不是交互终端，无法确认；已中止）")
        return False
    try:
        ans = input("\n输入 1 继续（y 也可），其他任意输入取消：").strip().lower()
    except (EOFError, KeyboardInterrupt):
        print("")
        return False
    return ans in ("1", "y", "yes")


def collect_uncommitted_changes(repo):
    """已跟踪的改动（暂存+未暂存）加上未跟踪的新文件。"""
    raw = git(repo, "diff", "--name-status", "-z", "--find-renames", "HEAD", "--")
    changes = parse_name_status(raw)
    seen = set(c[1] for c in changes)
    untracked = git(repo, "ls-files", "-z", "--others", "--exclude-standard")
    for p in untracked.split(b"\0"):
        if not p:
            continue
        path = p.decode("utf-8", "surrogateescape")
        if path not in seen:
            changes.append(("A", path, None))
    return changes


# --------------------------------------------------------------------------
# 本地内容哈希
# --------------------------------------------------------------------------

def hash_worktree(repo, src_dir, paths):
    result = {}
    for p in paths:
        full = local_file_path(repo, src_dir, p)
        try:
            if not os.path.isfile(full):
                result[p] = None
                continue
            h = hashlib.sha256()
            with open(full, "rb") as fh:
                for chunk in iter(lambda: fh.read(1 << 20), b""):
                    h.update(chunk)
            result[p] = h.hexdigest()
        except OSError:
            result[p] = None
    return result


def hash_from_git(repo, src_dir, paths, spec):
    """通过 git cat-file --batch 取某版本的 blob 内容哈希。spec(repo_path) 返回查询表达式。"""
    if not paths:
        return {}
    payload = b"".join(spec(to_repo_path(p, src_dir)).encode("utf-8", "surrogateescape") + b"\n"
                       for p in paths)
    proc = subprocess.run(["git", "-C", repo, "cat-file", "--batch"],
                          input=payload, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode != 0:
        raise Fatal("git cat-file 失败：%s" % proc.stderr.decode("utf-8", "replace").strip())

    data, pos, result = proc.stdout, 0, {}
    for path in paths:
        nl = data.find(b"\n", pos)
        if nl < 0:
            raise Fatal("git cat-file 输出不完整")
        header = data[pos:nl]
        pos = nl + 1
        if header.endswith(b" missing"):
            result[path] = None
            continue
        size = int(header.split(b" ")[2])
        result[path] = hashlib.sha256(data[pos:pos + size]).hexdigest()
        pos += size + 1                        # 跳过 blob 内容后紧跟的换行
    return result


# --------------------------------------------------------------------------
# 远端
# --------------------------------------------------------------------------

class Remote(object):
    def __init__(self, host, user, port, identity, path):
        self.host, self.user, self.port = host, user, port
        self.identity, self.path = identity, path

    @property
    def label(self):
        return "%s@%s:%s" % (self.user, self.host, self.path)

    def _ssh_base(self):
        cmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
               "-o", "LogLevel=ERROR"]
        if self.identity:
            cmd += ["-i", os.path.expanduser(self.identity)]
        if self.port:
            cmd += ["-p", str(self.port)]
        cmd.append("%s@%s" % (self.user, self.host))
        return cmd

    def run_script(self, script, stdin_bytes=None):
        """脚本经 base64 传过去解码执行，路径列表走独立管道，避开引号嵌套问题。

        返回 (退出码, 标准输出, 标准错误)。
        """
        b64 = base64.b64encode(script.encode("utf-8")).decode("ascii")
        payload = stdin_bytes or b""
        # base64 只含 A-Za-z0-9+/=，裸放命令行不会有引号问题；
        # 解码进变量后用 "$S" 执行，变量展开不会再解析引号，路径列表仍走 stdin。
        remote_cmd = "S=$(printf %s %s | base64 -d) && bash -c \"$S\"" % (b64, "")
        cmd = self._ssh_base() + [remote_cmd]
        proc = subprocess.run(cmd, input=payload,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        return (proc.returncode,
                proc.stdout.decode("utf-8", "replace"),
                proc.stderr.decode("utf-8", "replace").strip())

    def hashes(self, paths):
        script = (
            "cd %s || { echo '__CD_FAIL__'; exit 3; }\n"
            "while IFS= read -r -d '' p; do\n"
            "  if [ -f \"$p\" ]; then\n"
            "    h=$(sha256sum -- \"$p\" 2>/dev/null) || h=''\n"
            "    h=${h%%%% *}\n"
            "    printf 'OK\\t%%s\\t%%s\\n' \"$h\" \"$p\"\n"
            "  else\n"
            "    printf 'ABSENT\\t\\t%%s\\n' \"$p\"\n"
            "  fi\n"
            "done\n" % shlex.quote(self.path)
        )
        payload = b"".join(p.encode("utf-8", "surrogateescape") + b"\0" for p in paths)
        rc, out, err = self.run_script(script, payload)
        if "__CD_FAIL__" in out:
            raise Fatal("远端目录不存在：%s" % self.path)
        if rc != 0:
            raise Fatal("读取线上文件哈希失败（退出码 %s）：%s" % (rc, err or "无输出"))

        found = {}
        for line in out.splitlines():
            cols = line.split("\t", 2)
            if len(cols) != 3:
                continue
            tag, digest, path = cols
            if tag == "OK" and digest:
                found[path] = digest
            elif tag == "ABSENT":
                found[path] = None
        return found

    @property
    def backup_root(self):
        return os.path.join(self.path, BACKUP_DIR)

    def trash_files(self, paths):
        """把线上多余文件移到备份目录（相当于回收站），而不是直接 rm。

        备份目录镜像线上真实目录结构（.deploy_backup/v2/api/xxx.php），
        不按时间戳另开文件夹，所以目录数量由文件数决定，不会随部署次数膨胀。

        移动后顺带清理因此变空的父目录；只删真正空了的目录，有内容就停。
        返回 (已移动列表, 失败列表)。
        """
        script = (
            "cd %s || exit 3\n"
            "T=%s\n"
            "while IFS= read -r -d '' p; do\n"
            "  if [ ! -e \"$p\" ] && [ ! -L \"$p\" ]; then continue; fi\n"
            "  mkdir -p \"$T/$(dirname -- \"$p\")\" || { printf 'FAIL\\t%%s\\n' \"$p\"; continue; }\n"
            "  if mv -f -- \"$p\" \"$T/$p\"; then\n"
            "    printf 'MOVED\\t%%s\\n' \"$p\"\n"
            "  else\n"
            "    printf 'FAIL\\t%%s\\n' \"$p\"\n"
            "    continue\n"
            "  fi\n"
            "  d=$(dirname -- \"$p\")\n"
            "  while [ \"$d\" != \".\" ] && [ \"$d\" != \"/\" ]; do\n"
            "    rmdir --ignore-fail-on-non-empty -- \"$d\" 2>/dev/null || break\n"
            "    d=$(dirname -- \"$d\")\n"
            "  done\n"
            "done\n" % (shlex.quote(self.path), shlex.quote(self.backup_root))
        )
        payload = b"".join(p.encode("utf-8", "surrogateescape") + b"\0" for p in paths)
        rc, out, err = self.run_script(script, payload)
        if rc != 0:
            raise Fatal("移动线上多余文件失败（退出码 %s）：%s" % (rc, err or "无输出"))
        moved, failed = [], []
        for line in out.splitlines():
            cols = line.split("\t", 1)
            if len(cols) == 2:
                (moved if cols[0] == "MOVED" else failed).append(cols[1])
        return moved, failed

    def log_ops(self, entries):
        """把本次操作追加到 .deploy_backup/deploy.log，代替按时间戳分目录的历史记录。"""
        if not entries:
            return
        script = (
            "cd %s || exit 3\n"
            "T=%s\n"
            "mkdir -p \"$T\"\n"
            "while IFS=$'\\t' read -r ts action p; do\n"
            "  [ -n \"$p\" ] || continue\n"
            "  printf '%%s  %%-9s %%s\\n' \"$ts\" \"$action\" \"$p\" >> \"$T/deploy.log\"\n"
            "done\n" % (shlex.quote(self.path), shlex.quote(self.backup_root))
        )
        payload = "".join("%s\t%s\t%s\n" % (ts, action, p) for ts, action, p in entries)
        rc, _, err = self.run_script(script, payload.encode("utf-8", "surrogateescape"))
        if rc != 0:
            raise Fatal("写入部署日志失败（退出码 %s）：%s" % (rc, err or "无输出"))

    def find_apple_double(self, paths):
        """检查刚上传的文件旁边是否被塞了 AppleDouble 的 ._xxx 垃圾文件。"""
        if not paths:
            return []
        script = (
            "cd %s || exit 3\n"
            "while IFS= read -r -d '' p; do\n"
            "  d=$(dirname -- \"$p\"); b=$(basename -- \"$p\")\n"
            "  [ -e \"$d/._$b\" ] && printf '%%s\\n' \"$d/._$b\"\n"
            "done\n" % shlex.quote(self.path)
        )
        payload = b"".join(p.encode("utf-8", "surrogateescape") + b"\0" for p in paths)
        rc, out, err = self.run_script(script, payload)
        if rc != 0:
            return []
        return [l for l in out.splitlines() if l.strip()]

    def backup(self, paths):
        """备份线上原文件并记录其属主/权限。

        备份镜像线上目录结构：.deploy_backup/xxx.php，同名覆盖、只留最新一份，
        不按时间戳另开目录。历史记录写到 .deploy_backup/deploy.log。
        tar 解包会按本地权限覆盖线上文件（实测会把 root:root 777 变成 644），
        所以覆盖前记下 uid:gid mode，上传后由 restore_meta 还原。
        返回 {path: (owner, group, mode)}。
        """
        backup_dir = self.backup_root
        # 远端老 coreutils 的 stat 不认 \t，这里用 find -printf（已验证支持 %u %g %m）
        script = (
            "cd %s || exit 3\n"
            "mkdir -p %s\n"
            "while IFS= read -r -d '' p; do\n"
            "  [ -f \"$p\" ] || continue\n"
            "  find \"$p\" -maxdepth 0 -printf '%%u %%g %%m %%p\\n'\n"
            "  mkdir -p \"%s/$(dirname -- \"$p\")\"\n"
            "  cp -p -- \"$p\" \"%s/$p\" 2>/dev/null || true\n"
            "done\n" % (shlex.quote(self.path), shlex.quote(backup_dir),
                        shlex.quote(backup_dir), shlex.quote(backup_dir))
        )
        payload = b"".join(p.encode("utf-8", "surrogateescape") + b"\0" for p in paths)
        rc, out, err = self.run_script(script, payload)
        if rc != 0:
            raise Fatal("备份线上原文件失败（退出码 %s）：%s" % (rc, err or "无输出"))
        meta = {}
        for line in out.splitlines():
            cols = line.split(" ", 3)          # owner group mode path（路径可含空格）
            if len(cols) == 4:
                meta[cols[3]] = (cols[0], cols[1], cols[2])
        return meta

    def restore_meta(self, meta):
        """把备份里记录的属主/权限还原到刚上传的文件上。"""
        if not meta:
            return 0
        script = (
            "cd %s || exit 3\n"
            "n=0\n"
            "while IFS=' ' read -r owner group mode p; do\n"
            "  [ -n \"$p\" ] || continue\n"
            "  chown \"$owner:$group\" -- \"$p\" 2>/dev/null || true\n"
            "  chmod \"$mode\" -- \"$p\" 2>/dev/null || true\n"
            "  n=$((n+1))\n"
            "done\n"
            "echo \"restored=$n\"\n" % shlex.quote(self.path)
        )
        payload = "".join("%s %s %s %s\n" % (owner, group, mode, p)
                          for p, (owner, group, mode) in meta.items())
        rc, out, err = self.run_script(script, payload.encode("utf-8", "surrogateescape"))
        if rc != 0:
            raise Fatal("还原线上文件属主/权限失败（退出码 %s）：%s" % (rc, err or "无输出"))
        try:
            return int(out.strip().split("=", 1)[1])
        except (IndexError, ValueError):
            return 0

    def extract_tar(self, src_root, names, dry_run=False):
        # macOS 的 bsdtar 会把扩展属性写成 AppleDouble 的 ._xxx 文件一起打包，
        # 在线上留下一堆垃圾文件（还可能是可执行的 .php）。COPYFILE_DISABLE=1 关掉它，
        # --no-xattrs / -X 作为额外保险，GNU tar 不认 -X 也无所谓（本地是 bsdtar）。
        # names 是「部署目录相对路径」，所以 tar 必须在部署目录（src_root）下打包。
        env = dict(os.environ, COPYFILE_DISABLE="1")
        remote_cmd = "tar -x -C %s --no-same-owner --no-overwrite-dir" % shlex.quote(self.path)
        tar_cmd = ["tar", "-c", "--null", "-T", "-", "-f", "-", "--no-xattrs"]
        if dry_run:
            proc = subprocess.run(tar_cmd, input=names, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, env=env, cwd=src_root)
            if proc.returncode != 0:
                raise Fatal("打包失败：%s" % proc.stderr.decode("utf-8", "replace").strip())
            return len(proc.stdout)
        tar = subprocess.Popen(tar_cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, env=env, cwd=src_root)
        ssh = subprocess.Popen(self._ssh_base() + [remote_cmd],
                               stdin=tar.stdout, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE)
        tar.stdout.close()
        tar.stdin.write(names)
        tar.stdin.close()
        out, err = ssh.communicate()
        tar_err = tar.stderr.read()
        tar.wait()
        if ssh.returncode != 0 or tar.returncode != 0:
            raise Fatal("上传失败（tar=%s, ssh=%s）：%s"
                        % (tar.returncode, ssh.returncode,
                           (err or tar_err).decode("utf-8", "replace").strip()))
        return 0


# --------------------------------------------------------------------------
# 配置
# --------------------------------------------------------------------------

def load_sftp_config(repo, config_path=None):
    """读取服务器配置，返回 (配置 dict, 实际使用的文件路径)；找不到时返回 (None, None)。

    查找顺序：--config 指定的文件 → tools/sftp.json（脚本同目录）→ .vscode/sftp.json。
    """
    if config_path:
        path = config_path if os.path.isabs(config_path) else os.path.join(repo, config_path)
        candidates = [path]
    else:
        candidates = [
            os.path.join(os.path.dirname(os.path.abspath(__file__)), "sftp.json"),
            os.path.join(repo, ".vscode", "sftp.json"),
        ]
    for path in candidates:
        if not os.path.isfile(path):
            continue
        try:
            with open(path, "r", encoding="utf-8") as fh:
                data = json.load(fh)
        except (OSError, ValueError) as exc:
            raise Fatal("无法解析 %s：%s" % (path, exc))
        return (data if isinstance(data, dict) else {}), path
    return None, None


def conf_source(repo, args, conf_path=None):
    """说明本次的服务器信息来自哪里，方便确认连对了目标。"""
    shown = conf_path or ""
    if conf_path:
        try:
            rel = os.path.relpath(conf_path, repo)
            if not rel.startswith(".."):
                shown = rel
        except ValueError:
            pass
    if args.host or args.user or args.remote_path:
        if shown:
            return "命令行参数（覆盖了 %s）" % shown
        return "命令行参数"
    return shown


# --------------------------------------------------------------------------
# 过滤
# --------------------------------------------------------------------------

def matches(path, patterns):
    for pat in patterns:
        pat = pat.strip()
        if not pat:
            continue
        if fnmatch.fnmatch(path, pat):
            return True
        if pat.endswith("/") and path.startswith(pat):
            return True
        if fnmatch.fnmatch(path, pat.rstrip("/") + "/*"):
            return True
    return False


def filter_changes(changes, excludes, includes):
    kept, skipped = [], []
    for ch in changes:
        paths = [ch[1]] + ([ch[2]] if ch[2] else [])
        if any(matches(p, includes) for p in paths):
            kept.append(ch)
        elif any(matches(p, excludes) for p in paths):
            skipped.append(ch)
        else:
            kept.append(ch)
    return kept, skipped


# --------------------------------------------------------------------------
# 交互选择提交
# --------------------------------------------------------------------------

def pick_mode(repo, limit):
    """无参数时的第一步：先选对比模式。"""
    branch = git(repo, "rev-parse", "--abbrev-ref", "HEAD").decode().strip()
    print("\n当前分支: %s" % branch)
    print("\n请选择对比模式：")
    print("  1) 未提交的改动（工作区，含新建未跟踪文件）")
    print("  2) 已提交的改动（选某个提交或区间）")
    print("  3) 手动指定文件路径（每行一个）")
    print("  4) 从某个提交到最新 HEAD（含该提交本身及之后的所有提交）")
    try:
        ans = input("请输入 1、2、3 或 4（回车默认 1）：").strip()
    except (EOFError, KeyboardInterrupt):
        print("")
        raise Fatal("已取消")
    if ans in ("", "1"):
        return ("uncommitted", None)
    if ans == "2":
        return pick_target(repo, limit)
    if ans == "3":
        print("\n请粘贴文件路径，每行一个；空行结束。")
        lines = []
        while True:
            try:
                line = input()
            except (EOFError, KeyboardInterrupt):
                break
            if not line.strip():
                break
            lines.append(line)
        if not lines:
            raise Fatal("没有输入任何路径")
        return ("paths", "\n".join(lines))
    if ans == "4":
        return pick_from(repo, limit)
    raise Fatal("无效选择：%s" % ans)


def recent_commit_lines(repo, limit):
    out = git(repo, "log", "-n", str(limit), "--format=%h\t%ad\t%s", "--date=short")
    lines = [l for l in out.decode("utf-8", "replace").splitlines() if l.strip()]
    print("\n最近的提交（当前分支）：")
    for i, line in enumerate(lines, 1):
        sha, date, subject = line.split("\t", 2)
        print("  %2d) %s  %s  %s" % (i, sha, date, subject))
    return lines


def pick_from(repo, limit):
    """模式 4：选一个起始提交（含该提交本身），对比它到 HEAD 的所有变更。"""
    lines = recent_commit_lines(repo, limit)
    print("\n提示：直接回车取消；输入序号或 提交号/分支名 作为起始提交，对比到 HEAD。")
    try:
        ans = input("请选择起始提交：").strip()
    except (EOFError, KeyboardInterrupt):
        print("")
        raise Fatal("已取消")
    if not ans:
        raise Fatal("已取消")
    if ans.isdigit():
        idx = int(ans)
        if not 1 <= idx <= len(lines):
            raise Fatal("序号超出范围")
        return ("from", (lines[idx - 1].split("\t", 1)[0], "HEAD"))
    if ".." in ans:
        raise Fatal("模式 4 固定对比到 HEAD；如需指定截止提交，请用命令行 --from A --to B")
    return ("from", (ans, "HEAD"))


def pick_target(repo, limit):
    lines = recent_commit_lines(repo, limit)
    print("\n提示：直接回车取消；输入序号选提交；也可输入 提交号/分支名 或 a..b 区间。")
    try:
        ans = input("请选择：").strip()
    except (EOFError, KeyboardInterrupt):
        print("")
        raise Fatal("已取消")
    if not ans:
        raise Fatal("已取消")
    if ans.lower() == "u":                  # 兼容旧习惯
        return ("uncommitted", None)
    if ans.isdigit():
        idx = int(ans)
        if not 1 <= idx <= len(lines):
            raise Fatal("序号超出范围")
        return ("commit", lines[idx - 1].split("\t", 1)[0])
    if ".." in ans:
        return ("range", ans)
    return ("commit", ans)


# --------------------------------------------------------------------------
# 主流程
# --------------------------------------------------------------------------

def main(argv=None):
    ap = argparse.ArgumentParser(
        description="对比 Git 变更文件与线上文件是否一致，并在确认后上传（默认部署 web/）。\n"
                    "不带参数运行：先选对比模式（未提交 / 已提交），比对后如存在差异会询问是否同步。",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--commit", metavar="REF", help="对比某个提交改动的文件")
    g.add_argument("--from", dest="from_ref", metavar="REF",
                   help="对比从该提交（含该提交本身）到 --to（默认 HEAD）的所有变更文件")
    g.add_argument("--range", metavar="A..B", help="对比某个提交区间（不含左端点，含左端点可用 --from）")
    g.add_argument("--uncommitted", action="store_true", help="对比未提交改动（含未跟踪文件）")
    g.add_argument("--paths", metavar="PATHS", help="手动指定文件路径（相对 web/ 或仓库路径），换行分隔")
    g.add_argument("--paths-file", metavar="FILE",
                   help="从文件读取路径清单，每行一个（- 表示从标准输入读）")

    ap.add_argument("--to", dest="to_ref", metavar="REF",
                    help="配合 --from 指定截止提交（含该提交），默认 HEAD")
    ap.add_argument("--ref", help="本地侧取哪一版内容：worktree / index / 任意提交号（默认自动）")
    ap.add_argument("--src", default=DEFAULT_SRC_DIR,
                    help="仓库内要部署的子目录，默认 %s；传 . 表示仓库根目录" % DEFAULT_SRC_DIR)
    ap.add_argument("--config", metavar="FILE",
                    help="服务器配置文件路径，默认优先 tools/sftp.json，其次 .vscode/sftp.json")
    ap.add_argument("--remote-path", help="线上根目录，默认取 sftp.json 的 remotePath")
    ap.add_argument("--host")
    ap.add_argument("--user")
    ap.add_argument("--port", type=int)
    ap.add_argument("--identity", help="私钥路径")
    ap.add_argument("--exclude", action="append", default=[], help="追加排除规则（可多次）")
    ap.add_argument("--no-default-excludes", action="store_true",
                    help="不套用内置排除规则（%s）" % ", ".join(DEFAULT_EXCLUDES))
    ap.add_argument("--include", action="append", default=[], help="强制包含（优先于排除）")
    ap.add_argument("--list-file", help="把需要上传的文件列表写到该文件，每行一个")
    ap.add_argument("--pull", metavar="DIR",
                    help="把「线上不一致」的文件下载到该目录，方便逐行 diff")
    ap.add_argument("--quiet-ok", action="store_true", help="不逐条列出一致的文件")
    ap.add_argument("--history-limit", type=int, default=DEFAULT_HISTORY_LIMIT,
                    help="交互模式列出的提交条数，默认 %d" % DEFAULT_HISTORY_LIMIT)
    ap.add_argument("--no-sync", action="store_true",
                    help="只比对，不询问是否同步（默认发现差异就会询问）")
    ap.add_argument("--sync", action="store_true",
                    help="兼容旧用法：等同于默认行为（发现差异即询问），可省略")
    ap.add_argument("--dry-run", action="store_true",
                    help="只显示将上传哪些文件，不问也不传")
    ap.add_argument("--no-backup", action="store_true", help="覆盖前不备份线上原文件")
    ap.add_argument("--no-delete", action="store_true",
                    help="不询问、也不清理线上多余文件（本地已删除或改名前的旧路径）")
    ap.add_argument("--no-confirm", action="store_true",
                    help="跳过对比前的文件确认（交互模式下默认会先列出文件、输入 1 后"
                         "才连服务器比对；非交互终端本来就自动跳过）")
    args = ap.parse_args(argv)
    if args.sync and args.no_sync:
        ap.error("--sync 与 --no-sync 不能同时使用")
    if args.to_ref and not args.from_ref:
        ap.error("--to 需与 --from 一起使用")
    del args.sync                           # 默认就会询问，保留该参数只是为了兼容旧命令

    repo = repo_root()
    src_dir = norm_src_dir(args.src)
    src_root = repo if src_dir == "." else os.path.join(repo, src_dir)
    if src_dir != "." and not os.path.isdir(src_root):
        raise Fatal("仓库内找不到部署目录：%s" % src_root)

    conf, conf_path = load_sftp_config(repo, args.config)
    if conf is None:
        conf = {}
        if not (args.host and args.user and args.remote_path):
            raise Fatal("找不到服务器配置文件（默认查找 tools/sftp.json 和 .vscode/sftp.json），"
                        "无法确定要连接哪台服务器。\n"
                        "请参考 tools/sftp.example.json 创建 tools/sftp.json"
                        "（host / username / remotePath），"
                        "或用 --config / --host / --user / --remote-path 指定。")

    # 服务器和路径以配置文件为准，不回退到写死的值：
    # 配置缺失或改了却仍连旧地址，比直接报错更危险。
    host = args.host or conf.get("host")
    user = args.user or conf.get("username")
    remote_path = args.remote_path or conf.get("remotePath")
    missing = [name for name, val in (("host", host), ("username", user),
                                      ("remotePath", remote_path)) if not val]
    if missing:
        raise Fatal("缺少服务器配置：%s。\n"
                    "请在 tools/sftp.json 里配置 host / username / remotePath，"
                    "或用 --host / --user / --remote-path 指定。"
                    % ", ".join(missing))

    port = args.port or conf.get("port") or 22
    identity = args.identity or conf.get("privateKeyPath")
    remote = Remote(host, user, port, identity, remote_path.rstrip("/"))

    # -------- 启动信息：先亮出连的是哪、排除了什么 --------
    excludes = ([] if args.no_default_excludes else DEFAULT_EXCLUDES) + args.exclude
    print("")
    print("仓库    : %s" % repo)
    if src_dir == ".":
        print("部署目录: 仓库根目录")
    else:
        print("部署目录: %s/（映射到线上根目录）" % src_dir)
    print("线上    : %s" % remote.label)
    print("配置来源: %s" % conf_source(repo, args, conf_path))
    print("排除规则: %s" % ("无" if not excludes else ", ".join(excludes)))
    if args.include:
        print("强制包含: %s" % ", ".join(args.include))

    # -------- 选择对比内容 --------
    if args.commit:
        mode, value = "commit", args.commit
    elif args.from_ref:
        mode, value = "from", (args.from_ref, args.to_ref or "HEAD")
    elif args.range:
        mode, value = "range", args.range
    elif args.uncommitted:
        mode, value = "uncommitted", None
    elif args.paths or args.paths_file:
        mode, value = "paths", None
    else:
        if not sys.stdin.isatty():
            raise Fatal("未指定 --commit / --from / --range / --uncommitted / --paths，"
                        "且当前不是交互终端")
        mode, value = pick_mode(repo, args.history_limit)

    # 不同模式只是决定「对比哪些文件」，内容一律取当前工作区（部署语义直白：
    # 这些文件现在要不要推上线）。想精确用某个历史版本的快照，再加 --ref。
    # 注意：既处理 CLI 参数（args.commit 等），也处理交互模式（mode == "commit"）。
    desc_extra = []
    changes_scoped = False                # --paths 模式给出的已是部署目录相对路径
    if args.commit or mode == "commit":
        cval = args.commit or value
        sha, changes, note, subject = collect_commit_changes(repo, cval)
        ref = args.ref or "worktree"
        desc = "提交 %s %s" % (sha[:8], subject)
        if note:
            desc += "（%s）" % note
    elif args.from_ref or mode == "from":
        start_ref, end_ref = (args.from_ref, args.to_ref or "HEAD") if args.from_ref else value
        changes, start_sha, end_sha, commit_count, note = collect_from_changes(
            repo, start_ref, end_ref)
        ref = args.ref or "worktree"
        end_label = "HEAD" if end_ref == "HEAD" else "%s（%s）" % (end_ref, end_sha[:8])
        desc = "从 %s（含）到 %s，共 %d 个提交" % (start_sha[:8], end_label, commit_count)
        start_subject = git(repo, "log", "-1", "--format=%s", start_sha).decode("utf-8", "replace").strip()
        end_subject = git(repo, "log", "-1", "--format=%s", end_sha).decode("utf-8", "replace").strip()
        desc_extra.append("起始提交: %s %s" % (start_sha[:8], start_subject))
        desc_extra.append("截止提交: %s %s" % (end_sha[:8], end_subject))
        if note:
            desc_extra.append(note)
    elif args.range or mode == "range":
        rval = args.range or value
        right = (rval or "").replace("...", "..").split("..")[-1] or "HEAD"
        sha = git(repo, "rev-parse", "--verify", right + "^{commit}").decode().strip()
        changes = collect_range_changes(repo, rval)
        ref = args.ref or "worktree"
        desc = "区间 %s（末尾 %s）" % (rval, sha[:8])
    elif args.paths or args.paths_file or mode == "paths":
        # 交互模式选 3 时，用户粘贴的路径在 value 里
        lines = read_paths_text(args.paths or "")
        if mode == "paths" and value:
            lines += read_paths_text(value)
        if args.paths_file:
            if args.paths_file == "-":
                lines += read_paths_text(sys.stdin.read())
            else:
                try:
                    with open(args.paths_file, "r", encoding="utf-8") as fh:
                        lines += read_paths_text(fh.read())
                except OSError as exc:
                    raise Fatal("读取路径清单失败：%s" % exc)
        changes, problems = normalize_paths(repo, src_dir, lines)
        changes_scoped = True
        if problems:
            print("")
            print("以下路径已跳过：")
            for bad, why in problems:
                print("  %s  # %s" % (bad, why))
        ref = args.ref or "worktree"
        desc = "手动指定的 %d 个路径" % len(changes)
    else:
        changes = collect_uncommitted_changes(repo)
        ref = args.ref or "worktree"
        desc = "未提交改动（工作区）"

    # -------- 只保留部署目录内的文件（web/）--------
    if not changes_scoped:
        changes, ignored_outside = scope_changes(changes, src_dir)
        if ignored_outside and src_dir != ".":
            print("\n部署目录 %s/ 之外的 %d 个改动已忽略。" % (src_dir, ignored_outside))

    # -------- 过滤（先过滤，确认清单只列实际要比对的，不含被排除项）--------
    kept, skipped = filter_changes(changes, excludes, args.include)
    changes = kept

    if not changes:
        if skipped:
            print("本次涉及的文件全部被排除规则过滤掉，没有需要对比的文件。")
        else:
            print("没有需要对比的文件。")
        return 0

    # -------- 统一确认门槛：先列文件，输 1（或 y）再连服务器比对 --------
    # 交互模式下，任何选择（commit / range / paths / uncommitted）都先打印本次
    # 涉及的文件，等用户输入 1 后再真正连接远程，避免一选完就直接跑或错选。
    # 非交互（管道/脚本）没有终端无法确认，自动跳过；用 --no-confirm 显式关掉。
    if sys.stdin.isatty() and not args.no_confirm \
            and not confirm_changes(changes, "本次将处理"):
        print("已取消。")
        return 3

    # -------- 本地哈希 --------
    local = {}
    to_check = [c[1] for c in kept if c[0][0] in "AMTRC"]
    if ref == "worktree":
        local.update(hash_worktree(repo, src_dir, to_check))
    else:
        spec = (lambda p: ":" + p) if ref == "index" else (lambda p: "%s:%s" % (ref, p))
        local.update(hash_from_git(repo, src_dir, to_check, spec))

    # 本地已删除 / 改名前的旧路径，也要去线上看一眼
    remote_targets = set(to_check)
    for st, path, old in kept:
        if st[0] == "D":
            remote_targets.add(path)
        if old:
            remote_targets.add(old)

    # -------- 远端哈希 --------
    remote_hashes = remote.hashes(sorted(remote_targets))

    # 工作区内容用于判断「线上是否已经比该提交更新」，避免误报未同步
    worktree = hash_worktree(repo, src_dir, to_check) if ref != "worktree" else local

    # -------- 汇总结果 --------
    rows = []                                  # (status, path, note)
    for st, path, old in kept:
        code = st[0]
        local_hash = local.get(path)
        remote_hash = remote_hashes.get(path)
        if code == "D":
            status = ST_EXTRA if remote_hash else ST_GONE
            rows.append((status, path, "本地已删除"))
        elif local_hash is None:
            rows.append((ST_GONE, path, "本地取不到内容"))
        elif remote_hash is None:
            rows.append((ST_MISSING, path, ""))
        elif local_hash == remote_hash:
            rows.append((ST_OK, path, ""))
        elif remote_hash == worktree.get(path):
            rows.append((ST_NEWER, path, "线上已是更新版本"))
        else:
            rows.append((ST_DIFF, path, ""))
        if old:
            old_remote = remote_hashes.get(old)
            rows.append((ST_EXTRA if old_remote else ST_GONE, old,
                         "改名前的旧路径"))
    for st, path, old in skipped:
        rows.append((ST_SKIP, path, "已排除"))

    rows.sort(key=lambda r: (STATUS_ORDER.index(r[0]), r[1]))
    counts = {s: sum(1 for r in rows if r[0] == s) for s in STATUS_ORDER}

    # -------- 输出 --------
    print("")
    print("对比内容: %s" % desc)
    for line in desc_extra:
        print("          %s" % line)
    if ref == "worktree":
        print("本地版本: 工作区文件（当前磁盘内容）")
    elif ref == "index":
        print("本地版本: 暂存区")
    else:
        print("本地版本: %s" % ref[:8] if len(ref) >= 8 else "本地版本: %s" % ref)

    color = sys.stdout.isatty()
    palette = {
        ST_OK: "\033[32m", ST_DIFF: "\033[31m", ST_MISSING: "\033[31m",
        ST_NEWER: "\033[36m", ST_EXTRA: "\033[33m", ST_GONE: "\033[90m",
        ST_SKIP: "\033[90m",
    }
    print("")
    print("状态    文件")
    print("------  " + "-" * 60)
    for status, path, note in rows:
        if status == ST_OK and args.quiet_ok:
            continue
        tag = "%-6s" % status
        if color:
            tag = palette.get(status, "") + tag + "\033[0m"
        suffix = ("  # " + note) if note else ""
        print("%s  %s%s" % (tag, path, suffix))

    print("")
    print("汇总: 一致 %d | 不一致 %d | 线上缺失 %d | 线上已更新 %d | 线上多余 %d | 已排除 %d"
          % (counts[ST_OK], counts[ST_DIFF], counts[ST_MISSING],
             counts[ST_NEWER], counts[ST_EXTRA], counts[ST_SKIP]))

    upload = [r[1] for r in rows if r[0] in (ST_DIFF, ST_MISSING)]
    extra = [r[1] for r in rows if r[0] == ST_EXTRA]

    if upload:
        print("")
        print("需要上传（不一致 + 线上缺失，共 %d 个）：" % len(upload))
        for p in upload:
            print("  " + p)
    newer = [r[1] for r in rows if r[0] == ST_NEWER]
    if newer:
        print("")
        print("线上已是更新版本（线上内容 == 当前工作区，共 %d 个，无需处理）：" % len(newer))
        for p in newer:
            print("  " + p)
    if extra:
        print("")
        print("线上多余（本地已删除或改名前的旧路径，共 %d 个）：" % len(extra))
        for p in extra:
            print("  " + p)
        print("  → 确认后会移到线上备份目录（相当于回收站），不会直接删掉")
    if not upload and not extra:
        print("\n线上与本地一致，无需同步。")

    if args.pull:
        pulled = snapshot_remote(repo, remote, [r[1] for r in rows if r[0] == ST_DIFF],
                                 args.pull)
        print("\n已把 %d 个不一致的线上文件下载到: %s" % (pulled, os.path.abspath(args.pull)))

    if args.list_file and upload:
        with open(args.list_file, "w", encoding="utf-8") as fh:
            fh.write("\n".join(upload) + "\n")
        print("\n上传清单已写入: %s" % args.list_file)

    uploaded_ok = False

    # -------- 上传 / 删除线上多余（各自独立询问，必须手动确认） --------
    # 只有拿工作区内容对比时，「本地没有」才等价于「可以删」。
    # 用 --ref 指向某个历史提交时不能删，否则会把该提交之后新增的文件全删掉。
    deletable = extra if ref == "worktree" else []

    if args.dry_run:
        if upload:
            print("\n[dry-run] 将上传上述 %d 个文件，未做任何改动。" % len(upload))
        if deletable:
            print("[dry-run] 将把上述 %d 个线上多余文件移到回收目录，未做任何改动。"
                  % len(deletable))
        if not upload and not deletable:
            print("\n[dry-run] 没有需要上传或删除的文件。")
        return 1 if (upload or deletable) else 0

    interactive = sys.stdin.isatty()
    if not interactive and not args.no_sync and (upload or deletable):
        print("\n（当前不是交互终端，无法确认；已跳过上传和删除，线上未做改动）")
        return 1

    if ref != "worktree" and extra:
        print("\n提示：当前比对的是 %s，本地没有不代表线上该删，"
              "所以不会处理这 %d 个线上多余文件。" % (ref, len(extra)))

    if upload and not args.no_sync:
        if ref != "worktree":
            print("\n注意：当前比对的是 %s，不是工作区内容，"
                  "同步会把该版本的文件覆盖到线上。" % ref)
        print("")
        print("是否把上面 %d 个文件同步到 %s ？" % (len(upload), remote.label))
        if not args.no_backup:
            print("覆盖前会备份线上原文件到 %s/ 下，"
                  "并还原被覆盖文件的原有属主/权限" % remote.path)
        print("这一步不改动任何其他线上文件。")
        try:
            ans = input("输入 1 同步（y 也可），其他任意输入取消：").strip().lower()
        except (EOFError, KeyboardInterrupt):
            print("")
            return 3
        if ans not in ("1", "y", "yes"):
            print("已取消，未做任何改动。")
            return 3

        meta = {}
        if not args.no_backup:
            meta = remote.backup(upload)
            print("已备份被覆盖的原文件到: %s/（同名覆盖，只留最新一份）"
                  % remote.backup_root)

        names = b"".join(p.encode("utf-8", "surrogateescape") + b"\0" for p in upload)
        remote.extract_tar(src_root, names)

        restored = remote.restore_meta(meta)
        if restored:
            print("已还原 %d 个被覆盖文件的线上属主/权限。" % restored)
        print("上传完成，正在校验...")

        after = remote.hashes(sorted(upload))
        bad = [p for p in upload if after.get(p) != local.get(p)]
        if bad:
            print("校验未通过（%d 个）：" % len(bad))
            for p in bad:
                print("  " + p)
            return 2
        print("校验通过：%d 个文件与本地一致。" % len(upload))
        uploaded_ok = True

        junk = remote.find_apple_double(upload)
        if junk:
            print("警告：线上被写入了 %d 个 macOS 元数据垃圾文件，需要手动删除：" % len(junk))
            for p in junk:
                print("  " + os.path.join(remote.path, p))
            return 2

    # -------- 删除线上多余（单独确认，移入回收目录而不是 rm） --------
    deleted = []
    if deletable and not args.no_delete and not args.no_sync:
        print("")
        print("以上 %d 个文件本地已不存在（删除或改名），线上还在：" % len(deletable))
        for p in deletable:
            print("  " + p)
        print("会按原目录结构移到 %s/ 下，可以随时取回。" % remote.backup_root)
        try:
            ans = input("是否从线上清理这些文件？输入 1 删除（d 也可），其他任意输入保留：") \
                .strip().lower()
        except (EOFError, KeyboardInterrupt):
            print("")
            return 3
        if ans in ("1", "d", "delete"):
            deleted, failed = remote.trash_files(deletable)
            if deleted:
                print("已清理 %d 个文件，回收路径: %s"
                      % (len(deleted), remote.backup_root))
                for p in deleted:
                    print("  " + p)
            if failed:
                print("以下 %d 个未能移动（权限或占用），需要手动处理：" % len(failed))
                for p in failed:
                    print("  " + p)
        else:
            print("已保留，线上未删除任何文件。")

    remaining = [p for p in extra if p not in deleted]
    if remaining:
        print("提醒：仍有 %d 个线上多余文件未清理。" % len(remaining))

    if uploaded_ok or deleted:
        stamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        entries = [(stamp, "upload", p) for p in (upload if uploaded_ok else [])]
        entries += [(stamp, "delete", p) for p in deleted]
        remote.log_ops(entries)

    if upload or deleted:
        return 0
    return 0 if not (counts[ST_DIFF] or counts[ST_MISSING] or counts[ST_EXTRA]) else 1


def snapshot_remote(repo, remote, names, out_path):
    """把线上文件原样拉到本地目录，便于逐行 diff。"""
    os.makedirs(out_path, exist_ok=True)
    fetched = 0
    for name in names:
        dst = os.path.join(out_path, name)
        os.makedirs(os.path.dirname(dst) or out_path, exist_ok=True)
        cmd = remote._ssh_base() + ["cat %s" % shlex.quote(os.path.join(remote.path, name))]
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if proc.returncode != 0:
            continue
        with open(dst, "wb") as fh:
            fh.write(proc.stdout)
        fetched += 1
    return fetched


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Fatal as exc:
        sys.stderr.write("错误：%s\n" % exc)
        sys.exit(2)
    except KeyboardInterrupt:
        sys.stderr.write("\n已取消\n")
        sys.exit(3)