#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-07
# Desc:   clock summary 采集与对比，由 power_diff.bat 的 "clock start|stop|simple|cmd" 经 stdin 调用
#         start  挂载 debugfs 后把 clk_summary dump 到 /data/clk_summary_1_<tag>.txt
#         stop   复用 start 的 tag，dump 到 /data/clk_summary_2_<tag>.txt
#         simple  在设备上直接对比最近一对同 tag 的快照，只打印有变化的 clock
#         cmd    打印对应的手动 adb 命令
#         tag 为 start 时的月日-时分秒，start 与 stop 使用同一个 tag
# Usage:  adb shell "sh -s <start|stop|simple|cmd>" < power_clock_stats.sh
# ============================================================

ACTION="$1"
TAG=""

DEBUGFS_DIR="/sys/kernel/debug"
NODE="${DEBUGFS_DIR}/clk/clk_summary"
OUT_PREFIX="clk_summary"

log() {
    echo "[INFO] $*"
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
    echo "用法: adb shell \"sh -s <start|stop|simple|cmd>\" < power_clock_stats.sh"
    echo ""
    echo "  start  挂载 debugfs 后采集 clock summary 到 /data/clk_summary_1_<tag>.txt"
    echo "  stop   复用 start 的 tag，采集到 /data/clk_summary_2_<tag>.txt"
    echo "  simple  对比最近一对同 tag 的快照，直接打印有变化的 clock"
    echo "  cmd    打印对应的手动 adb 命令"
    echo ""
    exit 1
}

# ---------- 前置校验 ----------

parse_args() {
    case "$ACTION" in
        -h|--help|help|usage|"") usage ;;
        start|stop|simple|cmd) ;;
        *) die "未知参数: $ACTION" ;;
    esac
}

check_root() {
    if [ "$(id -u)" -ne 0 ]; then
        die "此操作需要 root 权限，请在执行前运行 'adb root'"
    fi
}

# ---------- 快照采集 ----------

# 采集前准备：挂载 debugfs（clk_summary 位于 debugfs 下）
do_prepare() {
    if [ ! -r "$NODE" ]; then
        mount -t debugfs none "$DEBUGFS_DIR" 2>/dev/null
    fi
    [ -r "$NODE" ] || die "节点不可读: $NODE（需 root 且 debugfs 已挂载）"
}

# do_snapshot <序号>：把 clk_summary dump 到 /data/clk_summary_<序号>_<tag>.txt
# start 自动生成 tag（月日-时分秒）；stop 取最新一份第一份快照的 tag，保证两份快照同 tag
do_snapshot() {
    local idx="$1"
    local out_file
    local latest

    [ -r "$NODE" ] || die "节点不可读: $NODE，请先执行 power diff clock start"
    if [ "$idx" -eq 1 ]; then
        TAG="$(date +%m%d-%H%M%S)"
    else
        latest=$(ls -t /data/${OUT_PREFIX}_1_*.txt 2>/dev/null | head -n 1)
        [ -n "$latest" ] || die "未找到第一份快照，请先执行 power diff clock start"
        TAG="${latest##*/}"
        TAG="${TAG#${OUT_PREFIX}_1_}"
        TAG="${TAG%.txt}"
    fi

    out_file="/data/${OUT_PREFIX}_${idx}_${TAG}.txt"
    cat "$NODE" > "$out_file" 2>/dev/null
    [ -s "$out_file" ] || die "采集 $NODE 失败或结果为空: $out_file"
    log "已生成 $out_file"
}

# ---------- 快照对比 ----------

# find_pair：按时间从新到旧查找最近一对同 tag 的快照，结果存入 PAIR1 / PAIR2
find_pair() {
    PAIR1=""
    PAIR2=""
    local f
    local tag

    for f in $(ls -t /data/${OUT_PREFIX}_2_*.txt 2>/dev/null); do
        tag="${f##*/}"
        tag="${tag#${OUT_PREFIX}_2_}"
        tag="${tag%.txt}"
        if [ -f "/data/${OUT_PREFIX}_1_${tag}.txt" ]; then
            PAIR1="/data/${OUT_PREFIX}_1_${tag}.txt"
            PAIR2="$f"
            return 0
        fi
    done
    return 1
}

# do_diff <before> <after>：对比两份快照，只打印有变化的 clock
#
# 节点内容与 power_cat.sh 的 do_clk 一致（固定列宽文本），例如 11 列的格式：
#    clock  enable_count  prepare_count  protect_count  rate  accuracy  phase  duty_cycle  hardware_enable  consumer  id
#       consumer  id（缩进的续行，挂在最近的 clock 下）
# 时钟行：$2 $3（enable / prepare）为数字且字段数 >= 6；缩进且只有 1~2 个字段的行按 consumer 处理。
# rate 的列随内核版本不同：新内核列为 en/prepare/protect/rate（$5），旧内核列为 en/prepare/rate（$4）
# 只列出 enable / prepare / rate 有变化，或 consumer 列表有变化的 clock
do_diff() {
    command -v awk >/dev/null 2>&1 || die "未找到 awk 命令"
    awk '
function trim(s) {
    gsub(/^[ \t]+|[ \t]+$/, "", s)
    return s
}

# 生成 n 个 ch 组成的字符串
function fill(ch, n,    s) {
    s = ""
    while (length(s) < n)
        s = s ch
    return s
}

# 把 s 追加到变更说明 m 后，多项之间用顿号分隔
function add(m, s) {
    return (m == "" ? s : m "、" s)
}

# 判断 consumer c 是否在 clock n 的第 fidx 侧列表里
function has_cons(n, fidx, c,    i) {
    for (i = 1; i <= nc[n, fidx]; i++)
        if (cons[n, fidx, i] == c)
            return 1
    return 0
}

FNR == 1 { cur = "" }
{
    sub(/\r$/, "")
    if ($0 ~ /^[ \t]*$/)
        next
    f = (FILENAME == ARGV[1]) ? 1 : 2
    # 时钟行
    if (NF >= 6 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/) {
        n = $1
        cur = n
        en[n, f] = $2
        pr[n, f] = $3
        rate[n, f] = ($4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/) ? $5 : $4
        has[n, f] = 1
        nc[n, f] = 0
        if (!(n in seen)) {
            seen[n] = 1
            order[++nkeys] = n
        }
        next
    }
    # consumer 行：归属到最近一个 clock
    if (cur != "" && NF <= 2 && $0 ~ /^[ \t]/) {
        nc[cur, f]++
        cons[cur, f, nc[cur, f]] = trim($0)
    }
}
END {
    for (i = 1; i <= nkeys; i++) {
        n = order[i]
        if (has[n, 1]) {
            nb++
            if (en[n, 1] > 0)
                eb++
        }
        if (has[n, 2]) {
            na++
            if (en[n, 2] > 0)
                ea++
        }
        m = ""
        if (!has[n, 1])
            m = "新增 clock"
        else if (!has[n, 2])
            m = "移除 clock"
        else {
            if (en[n, 1] != en[n, 2])
                m = add(m, "ENABLE " en[n, 1] "->" en[n, 2])
            if (pr[n, 1] != pr[n, 2])
                m = add(m, "PREPARE " pr[n, 1] "->" pr[n, 2])
            if (rate[n, 1] != rate[n, 2])
                m = add(m, "RATE " rate[n, 1] "->" rate[n, 2])
            newc = ""
            for (j = 1; j <= nc[n, 2]; j++)
                if (!has_cons(n, 1, cons[n, 2, j]))
                    newc = add(newc, cons[n, 2, j])
            gonec = ""
            for (j = 1; j <= nc[n, 1]; j++)
                if (!has_cons(n, 2, cons[n, 1, j]))
                    gonec = add(gonec, cons[n, 1, j])
            if (newc != "")
                m = add(m, "新增 consumer: " newc)
            if (gonec != "")
                m = add(m, "移除 consumer: " gonec)
        }
        if (m == "")
            continue
        nchg++
        cname[nchg] = n
        cmsg[nchg] = m
    }
    printf "clock 数量：前 %d 个（enable %d 个），后 %d 个（enable %d 个）；有变化的 %d 个\n\n", nb, eb, na, ea, nchg
    if (!nchg) {
        print "测试窗口内 clock 无变化"
        exit 0
    }

    wn = length("NAME")
    for (i = 1; i <= nchg; i++)
        if (length(cname[i]) > wn)
            wn = length(cname[i])
    # 列间空 2 格；最后一列"变化"左侧不再补空格
    print "NAME" fill(" ", wn - 4) "  变化"
    print fill("-", wn + 12)
    for (i = 1; i <= nchg; i++)
        print cname[i] fill(" ", wn - length(cname[i])) "  " cmsg[i]
}
' "$1" "$2"
}

# do_simple：对比最近一对同 tag 的快照，变化列表直接打印到屏幕
do_simple() {
    find_pair || die "未找到同 tag 的两份快照，请依次执行 power diff clock start 和 power diff clock stop 后重试"
    log "对比 $PAIR1 与 $PAIR2"
    do_diff "$PAIR1" "$PAIR2"
}

# do_cmd：打印手动执行时对应的 adb 命令
do_cmd() {
    cat <<'EOF'
Step 1 - snapshot clock summary before test
adb root
adb shell "mount -t debugfs none /sys/kernel/debug"
adb shell "cat /sys/kernel/debug/clk/clk_summary > /data/clk_summary_1.txt"

Step 2 - run USB test, then snapshot clock summary after test
adb shell "cat /sys/kernel/debug/clk/clk_summary > /data/clk_summary_2.txt"

Step 3 - pull the four files to local
adb pull /data/clk_summary_1.txt
adb pull /data/clk_summary_2.txt
adb shell dmesg > dmesg.txt
adb shell logcat -d > logcat.txt
EOF
}

# ---------- 主流程 ----------

main() {
    # 1. 参数解析与校验
    parse_args "$@"

    # 2. cmd 只打印命令，不访问设备节点
    case "$ACTION" in
        cmd) do_cmd; exit 0 ;;
    esac

    # 3. 前置检查（root）
    check_root

    # 4. 命令路由分发
    case "$ACTION" in
        start) do_prepare; do_snapshot 1 ;;
        stop)  do_snapshot 2 ;;
        simple) do_simple ;;
    esac

    exit 0
}

main "$@"
