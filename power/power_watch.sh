#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-04
# Desc:   Power 信息实时监听工具（循环刷新，Ctrl+C 退出，不落盘）
# Usage:  adb shell "sh -s <bl|all> [interval_sec]" < power_watch.sh
#
# Params:
#   目标      必填，bl = 亮度（settings 的 screen_brightness + 背光节点 brightness/max_brightness）；all = 全部
#   interval  刷新周期(秒)，取最后一个纯数字参数，默认 5
#
# Example:
#   power watch bl 2   - 目标 + 周期(秒)，周期可省略
# ============================================================

# ---- 全局变量 ----
TARGET=""
INTERVAL=5

# ---- 帮助信息 ----
usage() {
    cat <<EOF
Usage:
  power watch <bl|all> [interval_sec]

  目标      必填，bl = 亮度（settings 的 screen_brightness + 背光节点 brightness/max_brightness）；all = 全部
  interval  刷新周期(秒)，默认 5；有多个数字时以最后一个为准

Example:
  power watch bl 2   目标 + 周期(秒)，周期可省略
EOF
}

# ---- 表格输出 ----

# 输出亮度表：settings 的 screen_brightness + 背光节点 brightness / max_brightness
show_bl() {
    bl_dir="/sys/class/backlight/panel0-backlight"
    printf '%-32s %s\n' 'ITEM' 'VALUE'
    echo "--------------------------------------------------------------"
    setting_val=$(settings get system screen_brightness 2>/dev/null)
    node_val=""; read -r node_val < "$bl_dir/brightness" 2>/dev/null
    max_val=""; read -r max_val < "$bl_dir/max_brightness" 2>/dev/null
    printf '%-32s %s\n' 'screen_brightness(settings)' "${setting_val:-N/A}"
    printf '%-32s %s\n' "${bl_dir##*/}/brightness" "${node_val:-N/A}"
    printf '%-32s %s\n' "${bl_dir##*/}/max_brightness" "${max_val:-N/A}"
}

# ---- 参数解析：目标（必填）/ 周期（取最后一个纯数字参数）----
parse_args() {
    for arg in "$@"; do
        case "$arg" in
            bl|all)                TARGET="$arg" ;;
            help|usage|-h|--help) usage; exit 0 ;;
            *[!0-9]*)              echo "[ERROR] 未知参数: $arg" >&2; usage; exit 1 ;;
            *)                     INTERVAL="$arg" ;;
        esac
    done

    # 未指定目标（含无参数）时显示 Usage
    [ -z "$TARGET" ] && { usage; exit 0; }

    if ! [ "$INTERVAL" -ge 1 ] 2>/dev/null; then
        echo "[ERROR] 无效的刷新周期: $INTERVAL (需为 >= 1 的整数)" >&2
        usage
        exit 1
    fi
}

# ---- 业务：循环刷新 ----
do_watch() {
    trap 'echo ""; echo "[Power Watch 已退出]"; exit 0' INT TERM
    while true; do
        clear 2>/dev/null || printf '\033[2J\033[H'
        echo "更新时间: $(date '+%Y-%m-%d %H:%M:%S')  目标: $TARGET  刷新间隔: ${INTERVAL}s  (按 Ctrl+C 停止监听)"
        case "$TARGET" in
            bl)   show_bl ;;
            all)  show_bl ;;
        esac
        sleep "$INTERVAL"
    done
}

# ---- 主入口 ----
main() {
    # 1. 参数解析与校验（含 usage/exit）
    parse_args "$@"

    # 2. 业务调用
    do_watch
}

main "$@"
