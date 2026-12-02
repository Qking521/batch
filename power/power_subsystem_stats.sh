#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-02
# Desc:   子系统休眠统计采集：first 重置 batterystats、挂载 debugfs、打开 resume irq
#         与 clk debug_suspend 调试开关后采集；second 仅采集。结果 dump 到 /data/sleep_stats_N_<MMDD-HHMM>.txt
# Usage:  adb shell "sh -s <first|second>" < power_subsystem_stats.sh
# ============================================================

ACTION="$1"

DEBUGFS_DIR="/sys/kernel/debug"
QCOM_STATS_DIR="${DEBUGFS_DIR}/qcom_stats"
RESUME_IRQ_MASK="/sys/module/msm_show_resume_irq/parameters/debug_mask"
CLK_DEBUG_SUSPEND="${DEBUGFS_DIR}/clk/debug_suspend"
KEEP_DEBUGFS_PROP="persist.dbg.keep_debugfs_mounted"

log() {
    echo "[INFO] $*"
}

warn() {
    echo "[WARN] $*"
}

err() {
    echo "[ERROR] $*" >&2
}

die() {
    err "$*"
    exit 1
}

usage() {
    echo ""
    echo "用法: adb shell \"sh -s <first|second>\" < power_subsystem_stats.sh"
    echo ""
    echo "  first   重置 batterystats、挂载 debugfs、打开调试开关后采集 qcom_stats 到 /data/sleep_stats_1_<时间>.txt"
    echo "  second  仅采集 qcom_stats 到 /data/sleep_stats_2_<时间>.txt（不重置 batterystats）"
    echo ""
    exit 1
}

# ---------- 通用可复用函数 ----------

# write_sysfs <path> <value> <desc>
write_sysfs() {
    local path="$1"
    local value="$2"
    local desc="$3"

    if [ ! -e "$path" ]; then
        warn "节点不存在，跳过写入: $path ($desc)"
        return 1
    fi
    if ! echo "$value" > "$path" 2>/dev/null; then
        err "写入节点失败: $path <- $value ($desc)"
        return 1
    fi
    log "$desc 成功 -> $value ($path)"
    return 0
}

# ---------- 前置校验 ----------

parse_args() {
    case "$ACTION" in
        -h|--help|help|usage|"") usage ;;
        first|second) ;;
        *) die "未知参数: $ACTION" ;;
    esac
}

check_root() {
    if [ "$(id -u)" -ne 0 ]; then
        die "此操作需要 root 权限，请在执行前运行 'adb root'"
    fi
}

# ---------- 主流程 ----------
# 采集前准备：重置 batterystats -> 挂载 debugfs -> 打开 resume irq / clk 调试开关
# （仅 first 执行，second 不重置 batterystats 以免清掉 first 以来的统计）
# 注意：clk/debug_suspend 位于 debugfs 下，必须在 do_mount_debugfs 之后写
do_prepare() {
    # 重置 batterystats（失败不阻断采集，仅告警）
    if dumpsys batterystats --reset; then
        log "batterystats 已重置"
    else
        warn "dumpsys batterystats --reset 执行失败，继续采集"
    fi
    # 挂载 debugfs，并设置重启后保持挂载,qcom_stats 已存在说明 debugfs 已挂载，无需重复 mount
    if [ ! -d "$QCOM_STATS_DIR" ]; then
        mount -t debugfs none "$DEBUGFS_DIR" 2>/dev/null
    fi

    setprop "$KEEP_DEBUGFS_PROP" true || warn "setprop $KEEP_DEBUGFS_PROP true 失败"
    [ -d "$QCOM_STATS_DIR" ] || die "节点目录不存在: $QCOM_STATS_DIR（需 Qualcomm 平台且 debugfs 已挂载）"

    write_sysfs "$RESUME_IRQ_MASK" "1" "使能 resume irq 调试开关"
    write_sysfs "$CLK_DEBUG_SUSPEND" "1" "使能 clk debug_suspend 调试开关"
}

# do_snapshot <序号>：把 qcom_stats 下所有节点 dump 到 /data/sleep_stats_<序号>_<MMDD-HHMM>.txt
# 文件名在生成时就带上设备时间，diff 时直接 pull，PC 侧不再追加时间戳
do_snapshot() {
    local out_file="/data/sleep_stats_$1_$(date +%m%d-%H%M).txt"

    [ -d "$QCOM_STATS_DIR" ] || die "节点目录不存在: $QCOM_STATS_DIR，请先执行 power ss first"
    grep "" "$QCOM_STATS_DIR"/* > "$out_file" 2>/dev/null
    [ -s "$out_file" ] || die "采集 qcom_stats 失败或结果为空: $out_file"
    log "已生成 $out_file"
}

main() {
    # 1. 参数解析与校验
    parse_args "$@"

    # 2. 前置检查（root）
    check_root

    # 3. 命令路由分发
    case "$ACTION" in
        first)  do_prepare; do_snapshot 1 ;;
        second) do_snapshot 2 ;;
    esac

    exit 0
}

main "$@"
