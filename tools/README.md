# tools/remote_diff.py

对比本地 Git 变更文件与线上服务器（SSH 同一台机器）上的文件是否一致，并在确认后把不一致
的文件**上传到服务器**。本仓库默认只部署 `web/` 静态站点：

```
仓库内的 web/ 目录  ==  线上 remotePath
web/index.html      ↔   <remotePath>/index.html
web/pets/fire.pet   ↔   <remotePath>/pets/fire.pet
```

- **比对阶段只读**：只算哈希，不上传、不删除、不改动线上任何文件。
- 发现差异后会询问，**手动输入 `1` 或 `y`** 才上传；上传完再单独询问是否清理线上多余
  文件，输入 `1` 或 `d` 才清理。任何一步拒绝都不影响线上。
- 上传只覆盖「内容不一致 + 线上缺失」的文件；覆盖前把线上原文件备份，并把原有属主/权限
  还原回去（线上多是 `root:root 777`，tar 解包会按本地权限改成 `644`，不还原会导致站点
  读不到或写不了）。
- 上传后自动重新算哈希校验，不一致会报错退出（退出码 2）。
- 线上多余文件（本地已删除或改名前的旧路径）会移到备份目录，相当于回收站，可随时取回，
  **不会直接 rm**。
- 仓库里 `web/` 之外的改动（`app/`、`firmware/` 等）会被自动忽略。

## 连接配置

服务器和路径默认从 `tools/sftp.json`（`--config` 均可指定）读取，没有时再找仓库根目录的
`.vscode/sftp.json`（`host` / `username` / `remotePath` / `port` / `privateKeyPath`）。
`remotePath` 是**线上站点根目录**。

```bash
cp tools/sftp.example.json tools/sftp.json
# 编辑 host / username / remotePath / privateKeyPath
```

`tools/sftp.json` 与 `.vscode/` 一样在 `.gitignore` 里，不会被提交；换服务器时也可以放到
`.vscode/sftp.json`。

**配置文件不存在或缺少 `host` / `username` / `remotePath` 时直接报错退出**，不会回退到
写死的地址——连错服务器比报错危险得多。启动时会打印 `配置来源`，可据此确认连的是哪个目标。

命令行 `--host` / `--user` / `--port` / `--identity` / `--remote-path` 可以显式覆盖；
`--config 文件` 可以指定配置文件（如 `.vscode/sftp-prod.json`）。

前提是本机到该主机已配置 SSH 免密钥登录（脚本走 ssh，不走 sftp 交互）。

## 备份目录

不做按时间戳分目录的版本快照，备份**镜像线上真实目录结构**，同名覆盖、只留最新一份：

```
<remotePath>/.deploy_backup/
├── deploy.log                    # 每次上传/删除的追加日志（时间、动作、路径）
└── pets/...                      # 与线上相同的相对路径，存被覆盖或被清理的旧文件
```

> 注意：备份目录在站点根目录下。若 Nginx / Apache 直接对外提供 `<remotePath>`，建议在
> 站点配置里对 `/.deploy_backup/` 返回 403/404（例如 `location ^~ /.deploy_backup/ { deny all; }`）。

## 常用用法

```bash
# 最常用：不带参数。启动先打印线上地址和排除规则，再选模式
# （1 未提交 / 2 已提交 → 再选提交），比对完如遇差异会问要不要同步
python3 tools/remote_diff.py

# 对比未提交改动（含新建但未 add 的文件），确认后上传
python3 tools/remote_diff.py --uncommitted

# 只看看会传什么、会清理什么，不动线上
python3 tools/remote_diff.py --uncommitted --dry-run

# 只看，不问同步也不问删除
python3 tools/remote_diff.py --uncommitted --no-sync

# 对比某个提交改过的文件
python3 tools/remote_diff.py --commit c2b40756

# 对比从某个提交（含该提交本身）到 HEAD 的所有变更文件，可再配 --to 指定截止提交
python3 tools/remote_diff.py --from c2b40756
python3 tools/remote_diff.py --from c2b40756 --to a2ecda9f

# 对比一段区间（git diff 语义，不含左端点；要含左端点用 --from 或写 c2b40756~1..HEAD）
python3 tools/remote_diff.py --range main~3..HEAD

# 手动给一批路径（换行分隔；相对 web/ 或写仓库路径 web/xxx 都可以）
python3 tools/remote_diff.py --paths "index.html
sw.js
web/pets/"

# 首次部署 / 整站上传：把整个 web/ 目录（经排除规则过滤后）与线上比对
python3 tools/remote_diff.py --paths "web/" --dry-run
python3 tools/remote_diff.py --paths "web/"

# 从文件读路径清单
python3 tools/remote_diff.py --paths-file /tmp/sync-list.txt

# 从标准输入读（可管道）
printf 'index.html\n' | python3 tools/remote_diff.py --paths-file -

# 隐藏一致的文件，只看有问题和汇总
python3 tools/remote_diff.py --commit HEAD --quiet-ok

# 把线上不一致的版本下载下来，方便逐行 diff
python3 tools/remote_diff.py --commit HEAD --pull /tmp/online

# 部署仓库的其它子目录 / 整个仓库（默认是 web/）
python3 tools/remote_diff.py --src web --uncommitted
python3 tools/remote_diff.py --src . --uncommitted
```

### 未提交改动的同步流程

```bash
$ python3 tools/remote_diff.py --uncommitted

仓库    : /Users/xxx/develop/ai/AIPASSPORT/points-pet-card
部署目录: web/（映射到线上根目录）
线上    : root@your-server.example.com:/var/www/aipass
配置来源: tools/sftp.json
排除规则: test/, scripts/, *.md, package.json

本次将处理，共 2 个文件：
    1) app.js
    2) pets/new.pet

输入 1 继续（y 也可），其他任意输入取消：

对比内容: 未提交改动（工作区）
本地版本: 工作区文件（当前磁盘内容）

状态    文件
------  ------------------------------------------------------------
DIFF    app.js
MISSING pets/new.pet
OK      index.html

汇总: 一致 1 | 不一致 1 | 线上缺失 1 | 线上已更新 0 | 线上多余 0 | 已排除 0

需要上传（不一致 + 线上缺失，共 2 个）：
  app.js
  pets/new.pet

是否把上面 2 个文件同步到 root@your-server.example.com:/var/www/aipass ？
覆盖前会备份线上原文件到 /var/www/aipass/.deploy_backup/ 下，并还原被覆盖文件的原有属主/权限
这一步不改动任何其他线上文件。
输入 1 同步（y 也可），其他任意输入取消：
```

上传完会再问一次是否清理线上多余文件：

```
以上 1 个文件本地已不存在（删除或改名），线上还在：
  old.js
会按原目录结构移到 /var/www/aipass/.deploy_backup/ 下，可以随时取回。
是否从线上清理这些文件？输入 1 删除（d 也可），其他任意输入保留：
```

### 手动路径清单的写法

`--paths` / `--paths-file` 接受一批路径，每行一个。下面这些写法都支持：

```
index.html                                 # 部署目录（web/）内相对路径
web/index.html                             # 仓库相对路径（自动去掉 web/ 前缀）
icons/                                     # 目录，自动展开成目录下所有文件
web/ 或 .                                  # 整个部署目录（首次部署整站用）
test/*.mjs                                 # 通配符，支持 ** 递归
/abs/path/to/web/index.html                # 绝对路径，需在部署目录内
app.js  # 行尾注释会被忽略
# 整行注释会被跳过
```

本地不存在、不在部署目录内、通配符没匹配到的路径会被跳过并单独列出来。

任何模式下选完后，都会先列出本次涉及的文件，输入 `1`（或 `y`）才连服务器比对；其他任何
输入（包括连续回车）都取消，不会误跑。想跳过这一步、选完直接比对，加 `--no-confirm`；
非交互终端（管道/脚本）没法确认，本来就自动中止。

### 关于清理范围的限制

只处理**本次改动涉及的路径**。线上那些历史遗留、和本次改动无关的孤儿文件不会被发现，
需要你自己上去看。这是有意的：全盘扫描线上目录容易误删运行时生成的文件。

另外，用 `--ref` 对比历史提交时**不会提供删除**——那种情况下「本地没有」不代表线上该删，
否则会把该提交之后新增的文件全删掉。

## 状态含义

| 状态 | 含义 | 处理建议 |
|------|------|----------|
| `OK` | 两侧内容完全一致 | 无需处理 |
| `DIFF` | 两侧都有但内容不同 | 需要上传 |
| `MISSING` | 本地有、线上没有 | 需要上传 |
| `NEWER` | 线上内容等于当前工作区，是比该提交更新的版本 | 无需处理（提交模式专用） |
| `EXTRA` | 本地已删除，或改名前的旧路径，线上仍在 | 会单独询问，同意后移入回收目录 |
| `GONE` | 本地已删除，线上也没有 | 无需处理 |
| `SKIP` | 命中排除规则 | 无 |

## 排除规则

内置排除（相对 `web/`，不参与比对与上传）：

```
test/  scripts/  *.md  package.json
```

这些只用于本地开发和测试（Node 单测、图标生成脚本、README、ES 模块声明），线上站点不需要。
追加或取消：

```bash
python3 tools/remote_diff.py --uncommitted --exclude 'pets/*'              # 额外排除
python3 tools/remote_diff.py --uncommitted --include 'README.md'          # 强制包含
python3 tools/remote_diff.py --uncommitted --no-default-excludes          # 不要内置排除
```

## 本地侧取哪一版内容

- 所有模式默认都取**当前工作区磁盘内容**（`worktree`）：对比的是「这些文件现在要不要推上线」。
- 想精确对比某个历史快照：`--ref HEAD`（截止提交版本）、`--ref index`（暂存区）、
  `--ref <提交号>`（任意提交）。
- 只有 `worktree` 模式下才会提供清理线上多余文件；非 `worktree` 模式下「本地没有」
  不代表线上该删，因此不询问删除，上传前也会额外提示当前比对的不是工作区内容。

## 退出码

`0` 一致 / 已同步 / 1 存在差异 / 2 出错 / 3 用户取消。