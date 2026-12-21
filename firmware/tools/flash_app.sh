#!/usr/bin/env bash
# 只刷 app 分区（0x10000），保留卡上全部用户数据。
#
# 保留：nvs（积分/流水/家长绑定/4 槽宠物册/标题）、cardid、pets_data。
# 不要用本脚本刷 full.bin：合并镜像从 0x0 开始，会把 nvs 一起写成 0xFF。
set -euo pipefail

APP_OFFSET="0x10000"
APP_MAX_SIZE=$((0x300000))
APP_BIN_NAME="FoloToy-AI-Passport.bin"

firmware_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${firmware_dir}"

port="${ESP_PORT:-}"
baud="${ESP_BAUD:-460800}"
do_build=1
assume_yes=0
dry_run=0

usage() {
    cat >&2 <<'EOF'
用法: tools/flash_app.sh [选项]

只写 app 分区 0x10000，不动 nvs / cardid / pets_data。

  -p, --port <设备>   串口，默认自动探测（也可用 ESP_PORT）
  -b, --baud <波特率> 默认 460800（也可用 ESP_BAUD）
      --no-build      跳过 idf.py build，直接刷现有产物
      --build         强制先构建（默认行为）
  -y, --yes           跳过确认
  -n, --dry-run       只打印将要执行的命令，不连接设备
  -h, --help          显示本帮助
EOF
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--port)
            [[ $# -ge 2 ]] || die "$1 需要参数"
            port="$2"
            shift 2
            ;;
        -b|--baud)
            [[ $# -ge 2 ]] || die "$1 需要参数"
            baud="$2"
            shift 2
            ;;
        --no-build)
            do_build=0
            shift
            ;;
        --build)
            do_build=1
            shift
            ;;
        -y|--yes)
            assume_yes=1
            shift
            ;;
        -n|--dry-run)
            dry_run=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: 未知参数 $1" >&2
            usage
            exit 2
            ;;
    esac
done

detect_port() {
    local candidates=()
    local pattern
    for pattern in \
        "/dev/cu.usbmodem*" \
        "/dev/cu.wchusbserial*" \
        "/dev/tty.usbmodem*" \
        "/dev/ttyACM*" \
        "/dev/ttyUSB*"; do
        while IFS= read -r device; do
            [[ -n "${device}" ]] && candidates+=("${device}")
        done < <(compgen -G "${pattern}" 2>/dev/null || true)
    done
    if [[ ${#candidates[@]} -eq 1 ]]; then
        printf '%s\n' "${candidates[0]}"
        return 0
    fi
    if [[ ${#candidates[@]} -eq 0 ]]; then
        return 1
    fi
    echo "检测到多个串口，请用 --port 指定：" >&2
    printf '  %s\n' "${candidates[@]}" >&2
    return 2
}

if [[ -z "${port}" ]]; then
    if ! port="$(detect_port)"; then
        die "没找到串口设备；请用 --port /dev/cu.usbmodemXXXX 指定（插好 USB 后再试）"
    fi
fi

if [[ ${do_build} -eq 1 ]]; then
    command -v idf.py >/dev/null 2>&1 || \
        die "idf.py 不可用；先执行 source ~/esp/esp-idf-v5.5.3/export.sh，或加 --no-build"
    echo "==> 构建固件（idf.py build）"
    idf.py build
fi

app_bin="${firmware_dir}/build/${APP_BIN_NAME}"
[[ -f "${app_bin}" ]] || die "找不到 ${app_bin}；先构建，或去掉 --no-build"

app_size="$(wc -c < "${app_bin}" | tr -d '[:space:]')"
if [[ "${app_size}" -le 0 || "${app_size}" -gt "${APP_MAX_SIZE}" ]]; then
    die "app 镜像大小 ${app_size} 超出 0x10000 起 0x300000 的分区上限"
fi

# 合并镜像的 bootloader 也以 0xE9 开头，光看魔数区分不了；
# 若产物被误替换成 full.bin，这里必须拦住，否则会清空 nvs。
full_bin="${firmware_dir}/build/FoloToy-AI-Passport-full.bin"
if [[ -f "${full_bin}" ]] && cmp -s -- "${app_bin}" "${full_bin}"; then
    die "build/${APP_BIN_NAME} 与 full.bin 完全相同，疑似被整包镜像覆盖；拒绝写入（会清空 nvs）"
fi

magic="$(od -An -tx1 -N1 -- "${app_bin}" | tr -d '[:space:]')"
if [[ "${magic}" != "e9" ]]; then
    die "${app_bin} 不是 ESP 应用镜像（首字节应为 0xE9），拒绝写入"
fi

if command -v esptool.py >/dev/null 2>&1; then
    esptool_cmd=(esptool.py)
elif python3 -c 'import esptool' >/dev/null 2>&1; then
    esptool_cmd=(python3 -m esptool)
else
    die "找不到 esptool.py；先 source ESP-IDF 的 export.sh"
fi

printf '==> 只刷 app 分区（用户数据保留）\n'
printf '    串口   : %s\n' "${port}"
printf '    镜像   : %s (%s 字节)\n' "${app_bin}" "${app_size}"
printf '    地址   : %s\n' "${APP_OFFSET}"
printf '    保留   : nvs(积分/流水/绑定/4 槽宠物/标题)、cardid、pets_data\n'

if [[ ${dry_run} -eq 1 ]]; then
    printf '    dry-run: '
    printf '%q ' "${esptool_cmd[@]}" --chip esp32c3 -p "${port}" -b "${baud}" \
        --before default_reset --after hard_reset \
        write_flash "${APP_OFFSET}" "${app_bin}"
    printf '\n'
    exit 0
fi

if [[ ${assume_yes} -ne 1 ]]; then
    printf '确认写入？[y/N] '
    read -r answer
    case "${answer}" in
        y|Y|yes|YES) ;;
        *) echo "已取消，未写入卡片。"; exit 1 ;;
    esac
fi

"${esptool_cmd[@]}" --chip esp32c3 -p "${port}" -b "${baud}" \
    --before default_reset --after hard_reset \
    write_flash "${APP_OFFSET}" "${app_bin}"

printf '\n==> 完成。看日志：idf.py -p %s monitor\n' "${port}"
