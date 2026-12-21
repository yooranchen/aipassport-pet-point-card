# 社区玩法图 · 预留槽位（待明日新截图替换）

官方社区要求：封面必填，另可选最多 4 张玩法图；每张都必须是**精确 3:4 竖版**（建议 `1152×1536`），支持 JPEG / PNG / WebP，单张 ≤ 10 MiB，且与封面不重复。

明天截好新图后，按下面文件名把文件放进本目录覆盖即可，不需要改 `submission.md` 里的命令：

| 文件名 | 建议画面 |
| --- | --- |
| `01-home.png` | App 首页：大积分 + 出战宠物 + 本周/累计（待放） |
| `02-add-points.png` | 去加分页：行为选择（完成作业 / 阅读 30 分 / 按时睡觉等）（待放） |
| `03-pets.png` | 宠物页：喂养、成长阶段与 32 槽宠物仓库（已用新版 `design/app-imgs/s5.jpg` 套 3:4 米色画框生成） |
| `04-nfc.png` | 「碰一碰」写入卡片页，或卡片主页实拍（待放） |

替换主封面时直接覆盖 `../ai-points-card-cover.png` 即可。

注意：
- 若新截图不是 3:4，请放在同色背景画布里留白或加手机外框，不要拉伸变形。
- 放好后运行一次：

```bash
python3 /tmp/publisher_skill/folotoy-ai-passport-publisher/scripts/publisher.py validate \
  --firmware firmware/build/FoloToy-AI-Passport-full.bin \
  --cover docs/community/ai-points-card-cover.png \
  --image docs/community/images/01-home.png \
  --image docs/community/images/02-add-points.png \
  --image docs/community/images/03-pets.png \
  --image docs/community/images/04-nfc.png
```

目前 `03-pets.png` 已生成，可以直接带 `--image docs/community/images/03-pets.png`；其余 01、02、04 放好后再补对应 `--image` 参数（最多 4 张）。