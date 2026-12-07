#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-02
# Desc:   子系统休眠统计采集与对比，由 power_diff.bat 经 stdin 调用
#         start  重置 batterystats、挂载 debugfs、打开 resume irq 与 clk debug_suspend 调试开关后采集
#         stop   复用 start 的 tag 采集第二份快照（不重置 batterystats）
#         simple  在设备上直接对比最近一对同 tag 的快照，打印休眠统计表（不 pull 文件）
#         cmd    打印对应的手动 adb 命令
#         快照文件为 /data/qcom_stats_1_<tag>.txt 与 /data/qcom_stats_2_<tag>.txt，
#         tag 为 start 时的月日-时分秒，start 与 stop 使用同一个 tag
# Usage:  adb shell "sh -s <start|stop|simple|cmd>" < power_qcom_stats.sh
# ============================================================

ACTION="$1"
TAG=""

DEBUGFS_DIR="/sys/kernel/debug"
QCOM_STATS_DIR="${DEBUGFS_DIR}/qcom_stats"
RESUME_IRQ_MASK="/sys/module/msm_show_resume_irq/parameters/debug_mask"
CLK_DEBUG_SUSPEND="${DEBUGFS_DIR}/clk/debug_suspend"
KEEP_DEBUGFS_PROP="persist.dbg.keep_debugfs_mounted"
DEFAULT_TICK=19200000
# 明确忽略的节点：ddr_stats 是 LPM/频率明细；island_stats 与 adsp_island 数据重复
SKIP_NODES="ddr_stats island_stats"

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
    echo "用法: adb shell \"sh -s <start|stop|simple|cmd>\" < power_qcom_stats.sh"
    echo ""
    echo "  start  重置 batterystats、挂载 debugfs、打开调试开关后采集到 /data/qcom_stats_1_<tag>.txt"
    echo "  stop   复用 start 的 tag，采集到 /data/qcom_stats_2_<tag>.txt（不重置 batterystats）"
    echo "  simple  对比最近一对同 tag 的快照，直接打印休眠统计表"
    echo "  cmd    打印对应的手动 adb 命令"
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

# 采集前准备：重置 batterystats -> 挂载 debugfs -> 打开 resume irq / clk 调试开关
# （仅 start 执行，stop 不重置 batterystats 以免清掉 start 以来的统计）
# 注意：clk/debug_suspend 位于 debugfs 下，必须在挂载 debugfs 之后写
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

# do_snapshot <序号>：把 qcom_stats 下所有节点 dump 到 /data/qcom_stats_<序号>_<tag>.txt
# start 自动生成 tag（月日-时分秒）；stop 取最新一份第一份快照的 tag，保证两份快照同 tag
do_snapshot() {
    local idx="$1"
    local out_file
    local latest

    [ -d "$QCOM_STATS_DIR" ] || die "节点目录不存在: $QCOM_STATS_DIR，请先执行 power diff stats start"
    if [ "$idx" -eq 1 ]; then
        TAG="$(date +%m%d-%H%M%S)"
    else
        latest=$(ls -t /data/qcom_stats_1_*.txt 2>/dev/null | head -n 1)
        [ -n "$latest" ] || die "未找到第一份快照，请先执行 power diff stats start"
        TAG="${latest##*/}"
        TAG="${TAG#qcom_stats_1_}"
        TAG="${TAG%.txt}"
    fi

    out_file="/data/qcom_stats_${idx}_${TAG}.txt"
    grep "" "$QCOM_STATS_DIR"/* > "$out_file" 2>/dev/null
    [ -s "$out_file" ] || die "采集 qcom_stats 失败或结果为空: $out_file"
    log "已生成 $out_file"
}

# ---------- 快照对比 ----------

# find_pair：按时间从新到旧查找最近一对同 tag 的快照，结果存入 PAIR1 / PAIR2
find_pair() {
    PAIR1=""
    PAIR2=""
    local f
    local tag

    for f in $(ls -t /data/qcom_stats_2_*.txt 2>/dev/null); do
        tag="${f##*/}"
        tag="${tag#qcom_stats_2_}"
        tag="${tag%.txt}"
        if [ -f "/data/qcom_stats_1_${tag}.txt" ]; then
            PAIR1="/data/qcom_stats_1_${tag}.txt"
            PAIR2="$f"
            return 0
        fi
    done
    return 1
}

# do_diff <before> <after>：解析两份快照，输出窗口长度与按占窗口降序的文本统计表
#
# 输入文件每行格式（节点集合不固定，按文件内容识别；没有四个字段的节点自动忽略）：
#   /sys/kernel/debug/qcom_stats/ddr:Count: 2400
#   /sys/kernel/debug/qcom_stats/ddr:Last Entered At: 15986961941
#   /sys/kernel/debug/qcom_stats/ddr:Last Exited At: 15990487865
#   /sys/kernel/debug/qcom_stats/ddr:Accumulated Duration: 13772019158
#
# 计算规则（tick频率默认 19200000，高通平台 arch timer 计数频率）：
#   1. 以节点分组，取 Count / Last Entered At / Last Exited At / Accumulated Duration 四个字段
#   2. 窗口长度(s)  = (after 中所有节点 Last Entered/Exited At 最大值 - before 中同样最大值) / tick频率
#   3. 次数增量     = after.Count - before.Count
#   4. 休眠时长(s)  = (after.Accumulated Duration - before.Accumulated Duration) / tick频率，保留 2 位小数
#   5. 占窗口       = 休眠时长 / 窗口长度 * 100%，保留 1 位小数
#   6. 当前状态     = after 的 Last Entered At > Last Exited At 记为"休眠中"，否则"醒着"
#   7. 平均每次(s)  = 休眠时长 / 次数增量，次数增量为 0 时显示 "-"
#
# 输出按终端显示宽度对齐（中文占 2 列），节点、当前状态左对齐，数值列右对齐。
# 行格式 <路径>:<字段>: <值>，以 ":" 为分隔符；-v 传入的变量只含数字和节点名，无转义问题
do_diff() {
    command -v awk >/dev/null 2>&1 || die "未找到 awk 命令"
    awk -v tick="$DEFAULT_TICK" -v skip="$SKIP_NODES" '
# 节点四字段是否齐全（i=1 before，i=2 after）
function is_complete(node, i) {
    return ((node, i) in cnt && (node, i) in ent && (node, i) in ext && (node, i) in dur)
}

# 输出到 stderr（兼容没有 /dev/stderr 的环境）
function warn(msg) {
    print msg | "cat >&2"
    close("cat >&2")
}

# 把 arr[1..n] 用 sep 拼成一行
function join_list(arr, n, sep,    i, msg) {
    msg = ""
    for (i = 1; i <= n; i++)
        msg = msg (i > 1 ? sep : "") arr[i]
    return msg
}

# 终端显示宽度：ASCII 占 1 列，中文占 2 列
# 只用 substr / index 逐个单元判断，不依赖正则是否支持多字节：
# 按字节处理的 awk 中一个中文是 3 个非 ASCII 单元，按字符处理的 awk 中是 1 个
function disp_width(s,    i, u, ascii, wide) {
    ascii = 0
    wide = 0
    for (i = 1; i <= length(s); i++) {
        u = substr(s, i, 1)
        if (index(ASCII, u))
            ascii++
        else
            wide++
    }
    return ascii + wide * 2 / (char_mode ? 1 : 3)
}

# 生成 n 个 ch 组成的字符串
function fill(ch, n,    s) {
    s = ""
    while (length(s) < n)
        s = s ch
    return s
}

# 解析一行 "<路径>:<字段>: <值>"，按文件序号（1=before，2=after）存入对应数组
function parse_line(    fidx, node, field, val) {
    if (NF < 3)
        return
    fidx = (FILENAME == ARGV[1]) ? 1 : 2
    node = $1
    sub(/^.*\//, "", node)
    field = $2
    val = $3
    sub(/^[ \t]+/, "", val)
    if (val !~ /^[0-9]+$/)
        return
    if (!(node in nodes)) {
        nodes[node] = 1
        order[++nnodes] = node
    }
    if (field == "Count")
        cnt[node, fidx] = val + 0
    else if (field == "Last Entered At") {
        ent[node, fidx] = val + 0
        if (val + 0 > maxts[fidx])
            maxts[fidx] = val + 0
    } else if (field == "Last Exited At") {
        ext[node, fidx] = val + 0
        if (val + 0 > maxts[fidx])
            maxts[fidx] = val + 0
    } else if (field == "Accumulated Duration")
        dur[node, fidx] = val + 0
}

# 为节点生成一行表格数据（6 列存入 cell），占窗口比作为排序 key；
# 不满足条件的节点跳过并记录到提示列表
function add_row(node,    has1, has2, dcount, sleep_s, ratio, c) {
    has1 = is_complete(node, 1)
    has2 = is_complete(node, 2)
    # 两个文件里都没有完整四字段（如 ddr_stats）的节点直接忽略
    if (!has1 && !has2)
        return
    # 只出现在其中一个文件的节点跳过，末尾提示
    if (!has1 || !has2) {
        only[++nonly] = node (has1 ? "(仅 before)" : "(仅 after)")
        return
    }
    nrows++
    rnode[nrows] = node
    # after 任一计数小于 before（设备重启或计数器回绕）记为 N/A，排在最后
    if (cnt[node, 2] < cnt[node, 1] || ent[node, 2] < ent[node, 1] ||
        ext[node, 2] < ext[node, 1] || dur[node, 2] < dur[node, 1]) {
        rkey[nrows] = -1
        cell[nrows, 1] = node
        for (c = 2; c <= NCOL; c++)
            cell[nrows, c] = "N/A"
        regress[++nregress] = node
        return
    }
    # 全部用浮点运算和 %.0f / %.2f 输出，避免大数溢出
    dcount = cnt[node, 2] - cnt[node, 1]
    sleep_s = (dur[node, 2] - dur[node, 1]) / tick
    ratio = sleep_s / window * 100
    rkey[nrows] = ratio
    cell[nrows, 1] = node
    cell[nrows, 2] = sprintf("%s%.0f", (dcount > 0 ? "+" : ""), dcount)
    cell[nrows, 3] = sprintf("%.2f", sleep_s)
    cell[nrows, 4] = sprintf("%.1f%%", ratio)
    cell[nrows, 5] = (dcount > 0 ? sprintf("%.2f", sleep_s / dcount) : "-")
    cell[nrows, 6] = (ent[node, 2] > ext[node, 2] ? "休眠中" : "醒着")
}

# 按占窗口从高到低插入排序，得到行号排列 sorted[1..nrows]；
# 相同时按节点名，N/A 行 key 为 -1 自然排在最后
function sort_rows(    i, j, cur) {
    for (i = 1; i <= nrows; i++) {
        cur = i
        for (j = i - 1; j >= 1 && (rkey[sorted[j]] < rkey[cur] ||
             (rkey[sorted[j]] == rkey[cur] && rnode[sorted[j]] > rnode[cur])); j--)
            sorted[j + 1] = sorted[j]
        sorted[j + 1] = cur
    }
}

# 按列宽对齐输出表格：列宽取表头与各行中的最大显示宽度，
# 表头下画分隔线，节点、当前状态左对齐，数值列右对齐
function print_table(    r, c, text, line, total, dw, pad) {
    total = 0
    for (c = 1; c <= NCOL; c++) {
        w[c] = disp_width(title[c])
        for (r = 1; r <= nrows; r++) {
            dw = disp_width(cell[sorted[r], c])
            if (dw > w[c])
                w[c] = dw
        }
        total += w[c]
    }
    total += GAP * (NCOL - 1)

    for (r = 0; r <= nrows; r++) {
        line = ""
        for (c = 1; c <= NCOL; c++) {
            text = (r == 0 ? title[c] : cell[sorted[r], c])
            dw = disp_width(text)
            # 最后一列右侧没有内容，不补空格，避免行尾多余空白
            pad = (c == NCOL) ? "" : fill(" ", w[c] - dw)
            line = line (c > 1 ? fill(" ", GAP) : "") \
                (lalign[c] ? text pad : pad text)
        }
        print line
        if (r == 0)
            print fill("-", total)
    }
}

BEGIN {
    FS = ":"
    maxts[1] = 0
    maxts[2] = 0
    n = split(skip, a, " ")
    for (i = 1; i <= n; i++)
        skipset[a[i]] = 1

    NCOL = 6
    GAP = 2
    title[1] = "节点"
    title[2] = "次数增量"
    title[3] = "休眠时长(s)"
    title[4] = "占窗口"
    title[5] = "平均每次(s)"
    title[6] = "当前状态"
    lalign[1] = 1
    lalign[NCOL] = 1
    # 按字符处理的 awk 能用 substr 取到整个汉字，按字节处理的 awk 只能取到首字节
    char_mode = (substr("中", 1, 1) == "中")
    # 可打印 ASCII 字符集（空格到 ~），用于区分窄字符和宽字符
    for (i = 32; i <= 126; i++)
        ASCII = ASCII sprintf("%c", i)
}
{
    sub(/\r$/, "")
    parse_line()
}
END {
    if (tick <= 0) {
        warn("[ERROR] tick频率必须为正整数: " tick)
        exit 1
    }
    # 窗口长度 = 两份快照中所有节点 Last Entered/Exited At 最大值之差
    window = (maxts[2] - maxts[1]) / tick
    printf "窗口长度（秒）：%.2f\n", window
    if (window <= 0) {
        warn("[ERROR] 窗口长度为 0 或负数，请确认两份快照的先后顺序，且两次快照之间设备未重启")
        exit 1
    }

    print ""
    for (k = 1; k <= nnodes; k++)
        if (!(order[k] in skipset))
            add_row(order[k])
    sort_rows()
    print_table()

    if (nonly) {
        print ""
        print "[WARN] 以下节点只出现在其中一个文件中，已跳过: " join_list(only, nonly, "、")
    }
    if (nregress) {
        print ""
        print "[WARN] 以下节点在 after 中的计数小于 before（设备重启或计数器回绕），已标记为 N/A: " join_list(regress, nregress, "、")
    }
}
' "$1" "$2"
}

# do_simple：对比最近一对同 tag 的快照，统计表直接打印到屏幕
do_simple() {
    find_pair || die "未找到同 tag 的两份快照，请依次执行 power diff stats start 和 power diff stats stop 后重试"
    log "对比 $PAIR1 与 $PAIR2"
    do_diff "$PAIR1" "$PAIR2"
}

# do_cmd：打印手动执行时对应的 adb 命令
do_cmd() {
    cat <<'EOF'
Step 1 - reset stats, enable debug, snapshot before test
adb root
adb shell dumpsys batterystats --reset
adb shell "mount -t debugfs none /sys/kernel/debug"
adb shell setprop persist.dbg.keep_debugfs_mounted true
adb shell "echo 1 > /sys/module/msm_show_resume_irq/parameters/debug_mask"
adb shell "echo 1 > /sys/kernel/debug/clk/debug_suspend"
adb shell "grep '' /sys/kernel/debug/qcom_stats/* > /data/qcom_stats_1.txt"

Step 2 - run USB test, then snapshot after test
adb shell "grep '' /sys/kernel/debug/qcom_stats/* > /data/qcom_stats_2.txt"

Step 3 - pull the four files to local
adb pull /data/qcom_stats_1.txt
adb pull /data/qcom_stats_2.txt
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
