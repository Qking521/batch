#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-03
# Desc:   Thermal 信息实时监听工具（循环刷新 thermal_cat 同款表格，Ctrl+C 退出，不落盘）
# Usage:  adb shell "sh -s [tz|cd|hm|all] [filter] [interval_sec]" < thermal_watch.sh
#
# Params:
#   目标      必填，tz | cd | hm | all
#   filter    关键字，大小写不敏感子串匹配 tz/cd 的 type、hm 的 name，省略则显示全部
#   interval  刷新周期(秒)，取最后一个纯数字参数，默认 5
#
# Example:
#   therm watch tz ddr 2   - 目标 + 过滤关键字 + 周期(秒)，后两个参数可省略
# ============================================================

# ---- 全局变量 ----
TARGET=""
FILTER=""
INTERVAL=5
CI_PAT=""

# ---- 帮助信息 ----
usage() {
    cat <<EOF
Usage:
  therm watch <tz|cd|hm|all> [filter] [interval_sec]

  目标      必填，tz | cd | hm | all
  filter    关键字，大小写不敏感子串匹配 tz/cd 的 type、hm 的 name
  interval  刷新周期(秒)，默认 5；有多个数字时以最后一个为准

Example:
  therm watch tz ddr 2   目标 + 过滤关键字 + 周期(秒)，后两个参数可省略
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

# 判断 $1 是否匹配过滤关键字（无关键字时恒为真）
match() {
    [ -z "$FILTER" ] && return 0
    case "$1" in *$CI_PAT*) return 0 ;; esac
    return 1
}

# 过滤关键字未命中任何条目时给出提示
no_match_hint() {
    [ "$1" -eq 0 ] && [ -n "$FILTER" ] && echo "  (未找到匹配 \"$FILTER\" 的$2)"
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

# ---- 参数解析：目标（必填）/ 过滤关键字 / 周期（取最后一个纯数字参数）----
parse_args() {
    for arg in "$@"; do
        case "$arg" in
            tz|cd|hm|all)         TARGET="$arg" ;;
            help|usage|-h|--help) usage; exit 0 ;;
            *[!0-9]*)             FILTER="$arg" ;;
            *)                    INTERVAL="$arg" ;;
        esac
    done

    # 未指定目标（含无参数）时显示 Usage
    [ -z "$TARGET" ] && { usage; exit 0; }

    if ! [ "$INTERVAL" -ge 1 ] 2>/dev/null; then
        echo "[ERROR] 无效的刷新周期: $INTERVAL (需为 >= 1 的整数)" >&2
        usage
        exit 1
    fi

    # 预生成大小写不敏感匹配模式
    [ -n "$FILTER" ] && CI_PAT=$(ci_pattern "$FILTER")
}

# ---- 业务：循环刷新 ----
do_watch() {
    trap 'echo ""; echo "[Thermal Watch 已退出]"; exit 0' INT TERM
    desc="$TARGET"
    [ -n "$FILTER" ] && desc="$TARGET (过滤: $FILTER)"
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
