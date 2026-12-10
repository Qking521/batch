#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-03
# Desc:   Thermal 信息实时监听工具（循环刷新 thermal_cat 同款表格，Ctrl+C 退出，不落盘）
# Usage:  adb shell "sh -s [tz|cd|hm|all] [filter] [interval_sec]" < thermal_watch.sh
#
# Params:
#   目标      必填且必须是第一个参数，tz | cd | hm | all
#   filter    过滤关键字，可写多个（空格分隔）；大小写不敏感子串匹配 tz/cd 的 type、hm 的 name，
#             条目命中任意一个关键字即显示；省略则显示全部
#   interval  刷新周期(秒)，取最后一个纯数字参数，默认 5
#
# Example:
#   therm watch tz ddr 2        - 目标 + 过滤关键字 + 周期(秒)
#   therm watch tz ddr cpu ap   - 目标 + 多个过滤关键字，只显示 type 含 ddr / cpu / ap 的 zone
# ============================================================

# ---- 全局变量 ----
TARGET=""
FILTERS=""
INTERVAL=5
CI_PATS=""

# ---- 帮助信息 ----
usage() {
    cat <<EOF
Usage:
  therm watch <tz|cd|hm|all> [filter ...] [interval_sec]

  目标      必填且必须是第一个参数，tz | cd | hm | all
  filter    过滤关键字，可写多个；大小写不敏感子串匹配 tz/cd 的 type、hm 的 name，
             条目命中任意一个关键字即显示，省略则显示全部
  interval  刷新周期(秒)，默认 5；有多个数字时以最后一个为准

Example:
  therm watch tz ddr 2        目标 + 过滤关键字 + 周期(秒)
  therm watch tz ddr cpu ap   目标 + 多个过滤关键字，只显示 type 含 ddr / cpu / ap 的 zone
EOF
}

# ---- 工具函数 ----

# 生成大小写不敏感的 case 匹配模式: ddr -> [dD][dD][rR]，之后逐行匹配无需再 fork tr/grep
ci_pattern() {
    up=$(echo "$1" | tr '[:lower:]' '[:upper:]')
    lo=$(echo "$1" | tr '[:upper:]' '[:lower:]')
    pat=""
    while [ -n "$lo" ]; do
        pat="$pat[${up%"${up#?}"}${lo%"${lo#?}"}]"
        up=${up#?}
        lo=${lo#?}
    done
    echo "$pat"
}

# 判断 $1 是否匹配任一过滤关键字（无关键字时恒为真）
match() {
    [ -z "$FILTERS" ] && return 0
    for pat in $CI_PATS; do
        case "$1" in *$pat*) return 0 ;; esac
    done
    return 1
}

# 过滤关键字未命中任何条目时给出提示
no_match_hint() {
    [ "$1" -eq 0 ] && [ -n "$FILTERS" ] && echo "  (未找到匹配 \"$FILTERS\" 的$2)"
    return 0
}

# ---- 表格输出 ----

# 输出 Thermal Zone 表（按 type 过滤）
show_tz() {
    printf '%-3s %-25s %-10s %-12s %-8s\n' 'ID' 'TYPE' 'TEMP(C)' 'POLICY' 'MODE'
    echo "--------------------------------------------------------------------"
    found=0
    for d in $(ls -d /sys/class/thermal/thermal_zone[0-9]* 2>/dev/null | sort -V); do
        id=${d##*zone}
        type="unknown"; read -r type < "$d/type" 2>/dev/null
        match "$type" || continue
        found=1
        raw_temp=""; read -r raw_temp < "$d/temp" 2>/dev/null

        if [ -z "$raw_temp" ]; then
            temp='N/A'
        elif [ "$raw_temp" -gt 1000 ] 2>/dev/null || [ "$raw_temp" -lt -1000 ] 2>/dev/null; then
            temp="$(( raw_temp / 1000 )).$(( (raw_temp % 1000) / 100 ))"
        else
            temp="$raw_temp"
        fi

        policy="N/A"; read -r policy < "$d/policy" 2>/dev/null
        mode="N/A"; read -r mode < "$d/mode" 2>/dev/null

        printf '%-3s %-25s %-10s %-12s %-8s\n' "$id" "$type" "$temp" "$policy" "$mode"
    done
    no_match_hint "$found" "Thermal Zone"
}

# 输出冷却设备表（按 type 过滤）
show_cd() {
    printf '%-3s %-25s %-12s %-12s\n' 'ID' 'TYPE' 'CUR_STATE' 'MAX_STATE'
    echo "------------------------------------------------------------"
    found=0
    for d in $(ls -d /sys/class/thermal/cooling_device[0-9]* 2>/dev/null | sort -V); do
        id=${d##*device}
        type="N/A"; read -r type < "$d/type" 2>/dev/null
        match "$type" || continue
        found=1
        cur_state="N/A"; read -r cur_state < "$d/cur_state" 2>/dev/null
        max_state="N/A"; read -r max_state < "$d/max_state" 2>/dev/null
        printf '%-3s %-25s %-12s %-12s\n' "$id" "$type" "$cur_state" "$max_state"
    done
    no_match_hint "$found" "冷却设备"
}

# 输出硬件监控器表（按 name 过滤）
show_hm() {
    BASE_DIR="/sys/class/hwmon"
    if [ ! -d "$BASE_DIR" ]; then
        echo "[错误] 未找到 $BASE_DIR 接口"
        return 1
    fi

    found=0
    for d in $(ls -d $BASE_DIR/hwmon* 2>/dev/null | sort -V); do
        name="unknown"; read -r name < "$d/name" 2>/dev/null
        match "$name" || continue
        found=1
        printf '%-10s [ %s ]\n' "${d##*/}" "$name"

        for f in $d/*_input; do
            [ -f "$f" ] || continue
            prefix=${f##*/}; prefix=${prefix%_input}
            val=""; read -r val < "$f" 2>/dev/null
            label_val=""; read -r label_val < "$d/${prefix}_label" 2>/dev/null
            [ -n "$label_val" ] && l_str="($label_val)" || l_str=""

            display_val="$val"
            case "$prefix" in temp*) [ -n "$val" ] && display_val=$((val / 1000)) ;; esac
            printf '  %-10s %-20s : %s\n' "$prefix" "$l_str" "$display_val"
        done

        for f in $(ls $d/pwm[0-9]* 2>/dev/null | grep -v "_enable"); do
            [ -f "$f" ] || continue
            en=""; read -r en < "${f}_enable" 2>/dev/null
            pwm_val=""; read -r pwm_val < "$f" 2>/dev/null
            printf '  %-10s %-20s : %s\n' "${f##*/}" "(en:$en)" "$pwm_val"
        done
    done
    no_match_hint "$found" "hwmon"
}

# ---- 参数解析：目标（必填，第一个参数）/ 过滤关键字（可多个）/ 周期（取最后一个纯数字参数）----
parse_args() {
    # 无参数时显示 Usage
    [ -z "$1" ] && { usage; exit 0; }

    # 第一个参数必须是目标，这样后面的关键字即使叫 tz / cd / hm / all 也不会被当成目标
    case "$1" in
        tz|cd|hm|all) TARGET="$1" ;;
        help|usage|-h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 第一个参数必须是 tz | cd | hm | all，当前为: $1" >&2; usage; exit 1 ;;
    esac
    shift

    # 其余参数：纯数字为刷新周期，其它都是过滤关键字
    for arg in "$@"; do
        case "$arg" in
            *[!0-9]*|'') FILTERS="$FILTERS $arg" ;;
            *)           INTERVAL="$arg" ;;
        esac
    done
    FILTERS="${FILTERS# }"

    if ! [ "$INTERVAL" -ge 1 ] 2>/dev/null; then
        echo "[ERROR] 无效的刷新周期: $INTERVAL (需为 >= 1 的整数)" >&2
        usage
        exit 1
    fi

    # 为每个关键字预生成大小写不敏感匹配模式
    CI_PATS=""
    for kw in $FILTERS; do
        CI_PATS="$CI_PATS $(ci_pattern "$kw")"
    done
    CI_PATS="${CI_PATS# }"
}

# ---- 业务：循环刷新 ----
do_watch() {
    trap 'echo ""; echo "[Thermal Watch 已退出]"; exit 0' INT TERM
    desc="$TARGET"
    [ -n "$FILTERS" ] && desc="$TARGET (过滤: $FILTERS)"
    while true; do
        clear 2>/dev/null || printf '\033[2J\033[H'
        echo "更新时间: $(date '+%Y-%m-%d %H:%M:%S')  目标: $desc  刷新间隔: ${INTERVAL}s  (按 Ctrl+C 停止监听)"
        case "$TARGET" in
            tz)  show_tz ;;
            cd)  show_cd ;;
            hm)  show_hm ;;
            all)
                echo "===== [Thermal Zone] ====="; show_tz; echo ""
                echo "===== [Cooling Devices] ====="; show_cd; echo ""
                echo "===== [Hardware Monitor (hwmon)] ====="; show_hm
                ;;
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
