#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-11-16
# Desc:   Thermal 模拟温度 / 档位 / 过热状态注入工具 (自动识别 Thermal Zone 与 Cooling Device)
# Usage:  adb shell "sh -s <type> <value>" < thermal_fake.sh
#
# Commands:
#   fake <zone_type> <temp_c>   - type 属于 Thermal Zone 时写入模拟温度 (emul_temp)，温度不能超过 100 C
#   fake <cdev_type> <state>    - type 属于 Cooling Device 时写入档位 (cur_state)，档位不能超过 max_state
#   fake shell <temp_c>         - 对 SHELL_ZONE_TYPES 中列出的所有 Thermal Zone 设置同一个温度
#   fake status <0-6|reset>     - 设置 / 重置 Thermal Service 过热等级 (override-status)
# ============================================================

THERMAL_MAX_TEMP_C=100

# ---- "fake shell <temp_c>" 要批量设置温度的 Thermal Zone 的 type 名称列表，用空格分隔 ----
# 待填写：请把需要批量设置的 type 名称加入下方列表，例如 "shell_front shell_back"
SHELL_ZONE_TYPES="shell_front shell_back shell_frame"

# ---- 将 type 名称转小写 ----
to_lower() {
    echo "$1" | tr '[:upper:]' '[:lower:]'
}

# ---- 判断是否为整数 ----
is_int() {
    [ -n "$1" ] && [ "$1" -eq "$1" ] 2>/dev/null
}

# ---- 按 type 名称查找对应 thermal zone 目录 ----
find_zone_by_type() {
    local target_lower
    target_lower=$(to_lower "$1")
    for d in $(ls -d /sys/class/thermal/thermal_zone* 2>/dev/null | sort -V); do
        type=$(cat "$d/type" 2>/dev/null)
        type_lower=$(to_lower "$type")
        if [ "$type_lower" = "$target_lower" ]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

# ---- 按 type 名称查找对应 cooling device 目录 ----
find_cdev_by_type() {
    local target_lower
    target_lower=$(to_lower "$1")
    for d in $(ls -d /sys/class/thermal/cooling_device* 2>/dev/null | sort -V); do
        type=$(cat "$d/type" 2>/dev/null)
        type_lower=$(to_lower "$type")
        if [ "$type_lower" = "$target_lower" ]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

# ---- 节点安全写入 ----
# write_sysfs <path> <value> <desc>
write_sysfs() {
    local path="$1"
    local value="$2"
    local desc="$3"
    if [ ! -e "$path" ]; then
        echo "[WARN] 节点不存在，跳过写入: $path ($desc)" >&2
        return 1
    fi
    if ! echo "$value" > "$path" 2>/dev/null; then
        echo "[ERROR] 写入节点失败: $path <- $value ($desc)" >&2
        return 1
    fi
    echo "[OK] $desc = $value ($path)"
    return 0
}

# ---- 显示 fake 帮助信息 ----
usage() {
    cat <<EOF
Usage:
  therm fake <zone_type> <temp_c>   - 对指定 Thermal Zone 写入模拟温度 (emul_temp)，温度不能超过 ${THERMAL_MAX_TEMP_C} C
  therm fake <cdev_type> <state>    - 对指定 Cooling Device 写入档位 (cur_state)，档位范围 0~max_state
  therm fake shell <temp_c>         - 对预设的一组 Thermal Zone 批量写入同一个温度
  therm fake status <0-6>           - 设置 Thermal Service 过热等级
  therm fake status reset           - 重置 Thermal Service 过热状态

过热等级说明 (level 范围 0-6):
  0 = NONE       正常
  1 = LIGHT      轻微
  2 = MODERATE   中等
  3 = SEVERE     严重
  4 = CRITICAL   危急
  5 = EMERGENCY  紧急
  6 = SHUTDOWN   关机

说明:
  <type> 先在 Thermal Zone 中查找，找不到再到 Cooling Device 中查找，两处都没有则报错。
  shell 会逐个处理预设列表中的 Thermal Zone：找到的写入温度，找不到的提示并跳过。

示例:
  therm fake ap_ntc 30
  therm fake cd_cpu 5
  therm fake shell 45
  therm fake status 3
EOF
}

# ---- 过热等级数值转名称 ----
status_level_name() {
    case "$1" in
        0) echo "NONE" ;;
        1) echo "LIGHT" ;;
        2) echo "MODERATE" ;;
        3) echo "SEVERE" ;;
        4) echo "CRITICAL" ;;
        5) echo "EMERGENCY" ;;
        6) echo "SHUTDOWN" ;;
        *) echo "UNKNOWN" ;;
    esac
}

# ---- status 子命令: 设置 / 重置 Thermal Service 过热等级 ----
do_fake_status() {
    if [ "$1" = "reset" ]; then
        cmd thermalservice reset || return 1
        echo "[OK] thermalservice reset"
        return 0
    fi

    case "$1" in
        0|1|2|3|4|5|6)
            cmd thermalservice override-status "$1" || return 1
            echo "[OK] thermalservice override-status = $1 ($(status_level_name "$1"))"
            ;;
        *)
            echo "[ERROR] 无效的过热等级: '$1' (范围 0-6)" >&2
            return 1
            ;;
    esac
}

# ---- 校验温度值：必须是不超过 THERMAL_MAX_TEMP_C 的整数 ----
check_temp() {
    if ! is_int "$1"; then
        echo "[ERROR] 无效的温度值: '$1' (需为整数摄氏度)" >&2
        return 1
    fi
    if [ "$1" -gt "$THERMAL_MAX_TEMP_C" ]; then
        echo "[ERROR] 温度 '$1' 超过上限 ${THERMAL_MAX_TEMP_C} C" >&2
        return 1
    fi
}

# ---- 对指定 Thermal Zone 写入模拟温度 (emul_temp) ----
do_fake_zone() {
    local type="$1"
    local temp_c="$2"

    if ! check_temp "$temp_c"; then
        return 1
    fi

    local zone_dir
    zone_dir=$(find_zone_by_type "$type")
    if [ -z "$zone_dir" ]; then
        echo "[ERROR] 未找到 Thermal Zone: '$type'" >&2
        return 1
    fi

    local emul_path="$zone_dir/emul_temp"
    if [ ! -f "$emul_path" ]; then
        echo "[ERROR] 该 Zone 不支持 emul_temp: $emul_path" >&2
        return 1
    fi

    write_sysfs "$emul_path" "$(( temp_c * 1000 ))" "$type ($zone_dir) emul_temp ${temp_c}C"
}

# ---- 对指定 Cooling Device 写入档位 (cur_state)，不能超过 max_state ----
do_fake_cdev() {
    local type="$1"
    local state="$2"

    if ! is_int "$state"; then
        echo "[ERROR] 无效的档位值: '$state' (需为非负整数)" >&2
        return 1
    fi
    if [ "$state" -lt 0 ]; then
        echo "[ERROR] 档位 '$state' 不能为负数" >&2
        return 1
    fi

    local cdev_dir
    cdev_dir=$(find_cdev_by_type "$type")
    if [ -z "$cdev_dir" ]; then
        echo "[ERROR] 未找到 Cooling Device: '$type'" >&2
        return 1
    fi

    local max_state
    read -r max_state < "$cdev_dir/max_state" 2>/dev/null
    if ! is_int "$max_state"; then
        echo "[ERROR] 无法读取 max_state: $cdev_dir/max_state" >&2
        return 1
    fi
    if [ "$state" -gt "$max_state" ]; then
        echo "[ERROR] 档位 '$state' 超过 $type 的最大档位 max_state=$max_state" >&2
        return 1
    fi

    write_sysfs "$cdev_dir/cur_state" "$state" "$type ($cdev_dir) cur_state"
}

# ---- 对 SHELL_ZONE_TYPES 中的所有 Thermal Zone 批量设置温度 ----
do_fake_shell() {
    local temp_c="$1"

    if ! check_temp "$temp_c"; then
        return 1
    fi
    if [ -z "$SHELL_ZONE_TYPES" ]; then
        echo "[ERROR] SHELL_ZONE_TYPES 为空，请先在 thermal_fake.sh 中填写要批量设置的 Thermal Zone" >&2
        return 1
    fi

    # 列表中的 zone：找到就写入；找不到只提示并跳过，不算失败
    local any_fail=0
    local type
    for type in $SHELL_ZONE_TYPES; do
        if [ -n "$(find_zone_by_type "$type")" ]; then
            do_fake_zone "$type" "$temp_c" || any_fail=1
        else
            echo "[WARN] 未找到 Thermal Zone: '$type'，跳过"
        fi
    done
    return "$any_fail"
}

# ---- 参数解析与校验 ----
parse_args() {
    FAKE_TYPE="$1"
    FAKE_VAL="$2"

    case "$FAKE_TYPE" in
        -h|--help|help|usage|"") usage; exit 0 ;;
    esac

    # status 不带数值参数时直接显示用法
    if [ "$FAKE_TYPE" = "status" ] && [ -z "$FAKE_VAL" ]; then
        echo "[ERROR] 用法: therm fake status <0-6|reset>" >&2
        usage
        exit 1
    fi

    if [ -z "$FAKE_VAL" ]; then
        echo "[ERROR] 缺少数值参数，用法: therm fake <zone_type|cdev_type|shell> <value>" >&2
        usage
        exit 1
    fi
}

main() {
    # 1. 参数解析与校验（含 usage()/exit）
    parse_args "$@"

    # 2. 前置检查（root）
    if [ "$(id -u)" -ne 0 ]; then
        echo "[ERROR] 写入模拟温度 / 档位需要 root 权限，请先运行 'adb root'" >&2
        exit 1
    fi

    # 3. 命令路由分发：status / shell 是保留参数；其余 <type> 先按 Thermal Zone 处理，找不到再按 Cooling Device 处理
    case "$FAKE_TYPE" in
        status) do_fake_status "$FAKE_VAL" ;;
        shell)  do_fake_shell "$FAKE_VAL" ;;
        *)
            if [ -n "$(find_zone_by_type "$FAKE_TYPE")" ]; then
                do_fake_zone "$FAKE_TYPE" "$FAKE_VAL"
            elif [ -n "$(find_cdev_by_type "$FAKE_TYPE")" ]; then
                do_fake_cdev "$FAKE_TYPE" "$FAKE_VAL"
            else
                echo "[ERROR] Thermal Zone 和 Cooling Device 中都未找到: '$FAKE_TYPE'" >&2
                exit 1
            fi
            ;;
    esac
}

main "$@"
