#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-09
# Desc:   Android 计算工具集（结果直接打印到屏幕，不落盘）
# Usage:  adb shell "sh -s <lcd> [value]" < android_calc.sh
# ============================================================

ACTION="$1"
VALUE="$2"

BL_DIR="/sys/class/backlight/panel0-backlight"
# 背光 cooling device 的 type（位于 /sys/class/thermal/cooling_device*）
COOLING_TYPE="panel0-backlight"

usage() {
    echo "Usage:"
    echo "  ad calc lcd [value]    Calculate LCD brightness from a backlight value"
}

# 在 /sys/class/thermal/cooling_device* 下查找 type 为背光的设备，输出其 max_state
get_backlight_max_state() {
    local d
    for d in /sys/class/thermal/cooling_device*; do
        if [ "$(cat "$d/type" 2>/dev/null | tr -d '\r\n')" = "$COOLING_TYPE" ]; then
            cat "$d/max_state" 2>/dev/null | tr -d '\r\n'
            return 0
        fi
    done
    return 1
}

# LCD 背光值计算：
#   1) value / max_brightness -> 百分比（整数，向下取整）
#   2) max_state - (max_state * 百分比 / 100) -> action_info
calc_lcd() {
    local value="$1"
    local max=$(cat "$BL_DIR/max_brightness" 2>/dev/null | tr -d '\r\n')
    local pct_max=$(get_backlight_max_state)

    case "$value" in
        ''|*[!0-9]*) echo "[ERROR] Invalid value: [$value], expected a non-negative integer"; return 1 ;;
    esac
    case "$max" in
        ''|*[!0-9]*) echo "[ERROR] Cannot read max_brightness from $BL_DIR (node missing or unreadable)"; return 1 ;;
    esac
    case "$pct_max" in
        ''|*[!0-9]*) echo "[ERROR] Cannot read max_state of cooling device [$COOLING_TYPE] under /sys/class/thermal/cooling_device*"; return 1 ;;
    esac
    if [ "$pct_max" -eq 0 ]; then
        echo "[ERROR] max_state is 0 for cooling device [$COOLING_TYPE]"
        return 1
    fi

    local pct=$(( value * 100 / max ))
    # 百分比对应的 max_state 档位：max_state * 百分比（向下取整）
    local scaled=$(( pct_max * pct / 100 ))
    local action_info=$(( pct_max - scaled ))

    echo "===== [LCD 背光计算] ====="
    echo "  背光hal值:       ${value}"
    echo "  背光最大值:      ${max}"
    echo "  百分比:          ${pct}% (${value} / ${max})"
    echo "  action_info:     ${action_info} (${pct_max} - ${scaled}, max_state - (max_state * 百分比))"
}

case "$ACTION" in
    lcd) calc_lcd "$VALUE" ;;
    *)   usage ;;
esac
