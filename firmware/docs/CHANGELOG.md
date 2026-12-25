<p align="right">
  <a href="CHANGELOG.zh_CN.md">简体中文</a> · <strong>English</strong>
</p>

# Changelog

## Unreleased

- Added a 2 s CW2017 battery monitor to the points-card firmware. Fractional SOC (`bsp_battery_soc_q8()`) and voltage are grouped by backlight state to infer charging only after a sustained same-load rise, so screen-off voltage rebound is not misreported and the header lightning icon is explicitly a trend estimate rather than a hardware charger status. Any key activity on any screen now resets idle timers; after 60 s the backlight and pet animation stop, and after 5 min `points_power_enter_deep_sleep()` flushes pending storage (retrying the latest failed write once and cancelling sleep if persistence still fails), configures GPIO0 low-level wake, sleeps the display, audio codec, and fuel gauge, then enters deep sleep. IDF's internal deep-sleep pull-up on GPIO0 is disabled because the board already has an external 10 kΩ pull-up. Boot logs report `esp_sleep_get_wakeup_cause()` for on-device wake verification.

- Rebalanced pet growth targets to **50 / 100 / 150 points** (10 / 20 / 30 feeds at 5 points each, still 300 points total). Egg warmth now caps at 50 after hatching, and the card, app, web UI, backups, and protocol contract render raw progress against the current stage goal (for example, four egg feeds show 20/50 and 40%).

- Added an in-firmware **App download entry**: the card menu now has a "Download App" item that opens a dedicated LVGL QR-code page encoding the Pgyer install link (`https://www.pgyer.com/aijifenka`), with the short URL and an OK-to-return hint. Enabled `CONFIG_LV_USE_QRCODE` in `sdkconfig.defaults`; the home-screen hint now explicitly calls out the long-press menu so the entry is discoverable. Community docs and submission copy were updated to tell users to install the Android companion app before using the card.

- Expanded the built-in 16 px CJK font from a source-literal-only subset to also include the 7,909 BMP characters of the Table of General Standard Chinese Characters (`tools/vpet_font_charset.txt`, merged by `tools/build_vpet_font.py`), so parent-defined card titles (including common personal-name characters) render on the card instead of tofu boxes. The generator now rejects fonts whose 4 bpp bitmap exceeds LVGL's default 20-bit `bitmap_index` limit (1 MB) or whose code-point span overflows the 16-bit sparse cmap offset. The app image grows about 1 MB and still leaves 27% of the 3 MB factory partition free. A host regression test (`tests/test_vpet_font.py`, wired into `tools/validate.sh --static`) checks that every charset codepoint has a glyph, that the generated font reproduces from the generator when Pillow and Noto Sans SC are available, and that the LVGL 20-bit bitmap and 16-bit cmap bounds hold.

- Hardened persistence and upload consistency: `PET_DELETE` (0x14) now clears and saves pet-book references before deleting the pet resource (rolling back if the book save fails, with best-effort compensation if resource deletion fails); BLE-triggered book writes (`0x07`/`0x16`/`0x18`/restore commit) snapshot, save, roll back and return status `7` when the NVS book save fails instead of reporting OK; synchronous pet-book saves and the async `save_task` are serialized with a book mutex so a stale pending book cannot overwrite a newer one; `PET_COMMIT` validates the APET `payload_len` against overflow/range and invalidates the slot header if structural-cleanup erase fails; app/mock align BIND retry, AUTH-failure state refresh, and 11-byte AUTH flag parsing.

- Aligned the pet-transfer and pet-book protocol between firmware and app (see `docs/CONTRACT.md`): `PET_BEGIN`/`PET_COMMIT` now carry and verify the payload CRC32 (after the 32 B file header) instead of the whole package; `PET_LIST` always pushes 32 fixed 24-byte records in physical slot order with empty slots as `used=0` and a `[0xFF,32]` terminator; a four-slot pet book (`0x15`–`0x19`) with per-slot growth, titles (up to 8 chars / 24 bytes), and a protocol-level uniqueness rule that `0x17` rejects a non-zero `pet_id` already occupying another slot (status `7`, target slot unchanged; rewriting its current slot and `pet_id=0` clearing remain allowed). Unified write-op authentication (ADD/FEED/SET_PET/PET_BEGIN/PET_DELETE/BOOK_SET_ACTIVE/BOOK_SET_SLOT/TITLE_SET) with session logout and `pet_store_abort` on disconnect, deleting a resource also clears non-active book slots that referenced it, and a full store returns `NO_SPACE` instead of erasing an unrelated pet on `PET_BEGIN`.

- Rebuilt the firmware as the points-card application: removed the digital-monster game (`vpet_model/species/battle/link/app/view/sprite`) and renamed `vpet_audio` to `app_audio` keeping the synthesized sound effects. New modules: a pure-C `points_model` kernel (480-entry 8-byte ledger ring, idempotent `client_seq`, 8 parent PIN slots with a 5-try/60 s lockout, egg/baby/child/elder pet state machine), an NVS A/B double-slot store (3984 B per slot, CRC32), a `pets_data` partition manager (32 x 32 KB slots, six built-in procedural 48x48 4-bit pets (101–106) preset on first boot with a seventh (107) transferred by the app, `PET_BEGIN/CHUNK/COMMIT/DELETE` with payload CRC verification), a NimBLE GATT peripheral (`AIPASS-XXXX`, STATE/CONTROL/HISTORY/PET_XFER), and a new LVGL home screen with a 3x nearest-neighbour 144x144 pet, a large total score, read-only history paging, feed/menu, a 30 s rebind window on a 5 s UP hold, and 60 s idle backlight sleep. The existing 48x48 3x flow, the 16 px subset font (regenerated with Noto Sans SC, OFL) and the host test `tests/test_points_model.c` (992 assertions) are wired into `tools/validate.sh`.

- Added the supplied 80-byte CW2017 profile for the specified 520 mAh cell, including content/update-flag checks, verified writes, the required restart sequence, and bounded SOC-readiness polling.

- Expanded the environment bootstrap document: added Espressif's Git service mirror (`git.espressif.com.cn`) as the preferred mainland-China route for ESP-IDF v5.5.3 and its submodules, documented submodule long-wait/timeout handling, in-place repair, and the pinned-commit shallow fetch for large submodules such as `esp32-wifi-lib`, warned about stale per-repository Jihulab `insteadOf` residue, and added the official offline release archive as a last-resort fallback (learned from `esp-mosaico/esp-mosaico-vibe`).

- Reorganized the documentation by function area with a dual entry point: the root `AGENTS.md` is now a thin router (hard constraints + task routing only) and the detailed AI workflow lives in `docs/development/ai-guide.md`; `agent-guide.md` was folded in. `docs/development/` gained a second level (`engineering/`, `ci/`, `release/`), and the `plays/` application archive and `experiences/` moved into a `docs/reference/` area with a dedicated README. Removed `docs/software-design/` (empty scaffold); folded the three `assets/{fonts,images,music}/README` leaves into the `assets/` README; flattened the six `project-completion` sub-documents into a single file; and unified each directory to a single README, eliminating every `INDEX` file and a duplicated experience index. All cross-references and bibliographic links were updated; no content was dropped.

- Removed the obsolete app/test partition at `0x700000` and its related
  bootloader, validation, and documentation requirements. The fixed protected
  `cardid` partition and its CI checks remain unchanged.
- Documented a release-title convention for multi-app releases: name tags as `v<version>-<app-name>` (e.g. `v0.1.0-voice-keychain`) so the release title carries the version and the app, and confirm the title after the release is published so a release list is scannable by app.
- Added a post-release follow-up workflow: an `issue-suggestions` skill for filing user feedback as issues against the upstream project, an `experience-pr` skill for submitting reusable development experience as a documentation PR, a `docs/experiences/` directory for per-entry experience files, and supporting `project-completion`, `file-issues`, and experience-index documents.
- Simplified the tracked repository root: moved GitHub-recognized community documents into `.github/`, moved the changelog into `docs/`, updated every reference, and added a root-document allowlist to repository checks.
- Repository-wide language policy: every maintained Markdown default `.md` file is English, Simplified Chinese uses a paired `.zh_CN.md`, and both provide language switches. Static checks reject missing peers, missing switches, and Chinese prose in English defaults.
- Phase one of the AI development workflow: streamlined task-based context routing, unified local/CI validation, added PR checks and a template, and committed the dependency lock for reproducible builds.
- PR review fixes: pinned GitHub Actions to full commit SHAs, split build/release jobs by least privilege, disabled persisted sync checkout credentials, added Feature Request and Usage Question forms, clarified private security-report fallback, and corrected stale README, CI-trigger, and branch descriptions.
- Changed commit titles, PR titles, and PR bodies from Chinese-default to English; updated the Chinese punctuation rule so it no longer applies to PR descriptions.
- Reworked `build-firmware.yml` to pass `SDKCONFIG_DEFAULTS=sdkconfig.defaults`, enable `partitions.csv`, preserve the 8 MB image header, merge a flashable `FoloToy-AI-Passport-full.bin`, publish only that artifact, and use Actions cache v5.
- Integrated upstream PR #6 to resolve PR #4 conflicts: Wi-Fi, Bluetooth LE, radio lifecycle, and low-power demos; a 3 MB factory partition; build/menu/configuration updates; hardware-guide coverage; and bilingual capability tables.
- Defined English imperative Conventional Commit formatting for both commits and PR titles.
- Removed stale sync-workflow template comments and generalized an irrelevant Redis TTL rule to cache components.
- Added Chinese punctuation, credential safety, and recoverable file-deletion conventions.
- Expanded source-comment requirements for functions, state, ownership, concurrency, timing, registers, and magic values.
- Removed AI execution instructions from product READMEs so they remain human-facing product and repository overviews.
- Added `docs/development/agent-guide.md` as the focused AI workflow guide.
- Updated `AGENTS.md`, `docs/INDEX.md`, and the development index for the agent guide.
- Documented why the root README path is reserved for fork owners and how GitHub README precedence supports it.
- Created `main-update` from the upstream-aligned baseline and combined the repository-structure, firmware-CI, and upstream-sync work.
- Corrected the merged documentation index, workflow path, project tree, and CI references.
- Moved CI documentation from software design to `docs/development/`.
- Moved fork-only documentation assets from `assets/docs/` to `docs/assets/`.
- Moved the upstream English/Chinese project READMEs under `docs/` and renamed the documentation catalog to `docs/INDEX.md`.
- Initialized `AGENTS.md`, `CLAUDE.md`, and `CHANGELOG.md`.
- Standardized the initial project README language filenames.
- Added the `docs/`, `assets/`, and `skills/` directory structure.
- Moved the upstream hardware guide into `docs/hardware-design/`.
- Standardized subdirectory README capitalization and introduced fork conventions.
- Allowed fork-owned root README and supplemental documentation content on fork `main`.
- Added and documented the fork-only supplemental-document directory.
- Moved the build CI document to its dedicated CI branch before consolidation.
- Documented clean-`main` reasons, the direct-development exception, and Actions enablement for forks.
- Split the original agent rules into contribution, development, and fork documents with a compact root index.
- Updated software-design and project README references for the new documentation structure.
- Added the documentation catalog and task-triggered routing based on the earlier repository model.
- Added bilingual contribution, code-of-conduct, security, and support documents tailored to this ESP-IDF and fork workflow.
