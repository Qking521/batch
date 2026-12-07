#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-07
# Desc:   wakeup sources 采集与对比，由 power_diff.bat 的 "wakesources start|stop|simple|cmd" 经 stdin 调用
#         start  挂载 debugfs 后把 wakeup_sources dump 到 /data/wakeup_sources_1_<tag>.txt
#         stop   复用 start 的 tag，dump 到 /data/wakeup_sources_2_<tag>.txt
#         simple  在设备上直接对比最近一对同 tag 的快照，只打印有变化的 wakeup source
#         cmd    打印对应的手动 adb 命令
#         tag 为 start 时的月日-时分秒，start 与 stop 使用同一个 tag
# Usage:  adb shell "sh -s <start|stop|simple|cmd>" < power_wakesources_stats.sh
# ============================================================

ACTION="$1"
TAG=""

DEBUGFS_DIR="/sys/kernel/debug"
NODE="${DEBUGFS_DIR}/wakeup_sources"
OUT_PREFIX="wakeup_sources"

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
    echo "用法: adb shell \"sh -s <start|stop|simple|cmd>\" < power_wakesources_stats.sh"
    echo ""
    echo "  start  挂载 debugfs 后采集 wakeup sources 到 /data/wakeup_sources_1_<tag>.txt"
    echo "  stop   复用 start 的 tag，采集到 /data/wakeup_sources_2_<tag>.txt"
    echo "  simple  对比最近一对同 tag 的快照，直接打印有变化的 wakeup source"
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

# 采集前准备：挂载 debugfs（wakeup_sources 位于 debugfs 下）
do_prepare() {
    if [ ! -r "$NODE" ]; then
        mount -t debugfs none "$DEBUGFS_DIR" 2>/dev/null
    fi
    [ -r "$NODE" ] || die "节点不可读: $NODE（需 root 且 debugfs 已挂载）"
}

# do_snapshot <序号>：把 wakeup_sources dump 到 /data/wakeup_sources_<序号>_<tag>.txt
# start 自动生成 tag（月日-时分秒）；stop 取最新一份第一份快照的 tag，保证两份快照同 tag
do_snapshot() {
    local idx="$1"
    local out_file
    local latest

    [ -r "$NODE" ] || die "节点不可读: $NODE，请先执行 power diff wakesources start"
    if [ "$idx" -eq 1 ]; then
        TAG="$(date +%m%d-%H%M%S)"
    else
        latest=$(ls -t /data/${OUT_PREFIX}_1_*.txt 2>/dev/null | head -n 1)
        [ -n "$latest" ] || die "未找到第一份快照，请先执行 power diff wakesources start"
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

# do_diff <before> <after>：对比两份快照，只打印有变化的 wakeup source
#
# 列按表头名查找（不同内核列数不同），节点内容与 power_cat.sh 的 do_wakesource 一致：
#    name  active_count  event_count  wakeup_count  ...  total_time  ...
# 只列出 event_count / wakeup_count / active_count 有变化的 wakeup source，按事件增量降序；
# total_time 单位 ms；只在一份快照里出现的记为"新增 / 移除"
do_diff() {
    command -v awk >/dev/null 2>&1 || die "未找到 awk 命令"
    awk '
# 返回表头名为 c 的列的数值，列不存在时为 0
function val(c,    i) {
    i = col[c]
    return (i > 0 ? $i + 0 : 0)
}

# 生成 n 个 ch 组成的字符串
function fill(ch, n,    s) {
    s = ""
    while (length(s) < n)
        s = s ch
    return s
}

$1 == "name" {
    for (i = 1; i <= NF; i++)
        col[$i] = i
    next
}
NF < 2 { next }
{
    sub(/\r$/, "")
    f = (FILENAME == ARGV[1]) ? 1 : 2
    n = $1
    ev[n, f] = val("event_count")
    wk[n, f] = val("wakeup_count")
    ac[n, f] = val("active_count")
    tt[n, f] = val("total_time")
    has[n, f] = 1
    if (!(n in seen)) {
        seen[n] = 1
        order[++nkeys] = n
    }
}
END {
    for (i = 1; i <= nkeys; i++) {
        n = order[i]
        if (has[n, 1])
            nb++
        if (has[n, 2])
            na++
        dev = ev[n, 2] - ev[n, 1]
        dwk = wk[n, 2] - wk[n, 1]
        dtt = tt[n, 2] - tt[n, 1]
        if (!has[n, 1])
            note = "新增"
        else if (!has[n, 2])
            note = "移除"
        else
            note = ""
        if (!dev && !dwk && ac[n, 1] == ac[n, 2] && note == "")
            continue
        tev += dev
        nchg++
        cname[nchg] = n
        cdev[nchg] = dev
        cwak[nchg] = dwk
        ctt[nchg] = dtt
        cact[nchg] = ac[n, 1] " -> " ac[n, 2]
        cnote[nchg] = note
    }
    printf "wakeup source 数量：前 %d 个，后 %d 个；事件增量 %d，有变化的 %d 个\n\n", nb, na, tev, nchg
    if (!nchg) {
        print "测试窗口内 wakeup source 无变化"
        exit 0
    }

    # 按事件增量降序、名称升序插入排序
    for (i = 1; i <= nchg; i++) {
        cur = i
        for (j = i - 1; j >= 1 && (cdev[sorted[j]] < cdev[cur] ||
             (cdev[sorted[j]] == cdev[cur] && cname[sorted[j]] > cname[cur])); j--)
            sorted[j + 1] = sorted[j]
        sorted[j + 1] = cur
    }

    wn = length("NAME")
    for (i = 1; i <= nchg; i++)
        if (length(cname[i]) > wn)
            wn = length(cname[i])
    print "NAME" fill(" ", wn - 4) "  EVENTS  WAKEUPS  TIME(ms)  ACTIVE    备注"
    print fill("-", wn + 44)
    for (i = 1; i <= nchg; i++) {
        r = sorted[i]
        printf "%s  %-6s  %-7s  %-8s  %-8s  %s\n", cname[r] fill(" ", wn - length(cname[r])),
            (cdev[r] > 0 ? "+" : "") cdev[r], (cwak[r] > 0 ? "+" : "") cwak[r], ctt[r], cact[r], cnote[r]
    }
}
' "$1" "$2"
}

# do_simple：对比最近一对同 tag 的快照，变化列表直接打印到屏幕
do_simple() {
    find_pair || die "未找到同 tag 的两份快照，请依次执行 power diff wakesources start 和 power diff wakesources stop 后重试"
    log "对比 $PAIR1 与 $PAIR2"
    do_diff "$PAIR1" "$PAIR2"
}

# do_cmd：打印手动执行时对应的 adb 命令
do_cmd() {
    cat <<'EOF'
Step 1 - snapshot wakeup sources before test
adb root
adb shell "mount -t debugfs none /sys/kernel/debug"
adb shell "cat /sys/kernel/debug/wakeup_sources > /data/wakeup_sources_1.txt"

Step 2 - run USB test, then snapshot wakeup sources after test
adb shell "cat /sys/kernel/debug/wakeup_sources > /data/wakeup_sources_2.txt"

Step 3 - pull the four files to local
adb pull /data/wakeup_sources_1.txt
adb pull /data/wakeup_sources_2.txt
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
