#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-04
# Desc:   对比两份 qcom_stats 快照，统计各子系统在测试窗口内的休眠时长与占比
# Usage:  adb shell "sh -s <before> <after> [tick频率]" < power_qcom_stats_diff.sh
#         本地 Linux / Git Bash 也可执行: sh power_qcom_stats_diff.sh before.txt after.txt [tick频率]
#         tick频率默认 19200000（高通平台 arch timer 计数频率，Hz）
#
# 输入文件每行格式（节点集合不固定，按文件内容识别；没有四个字段的节点自动忽略）：
#   /sys/kernel/debug/qcom_stats/ddr:Count: 2400
#   /sys/kernel/debug/qcom_stats/ddr:Last Entered At: 15986961941
#   /sys/kernel/debug/qcom_stats/ddr:Last Exited At: 15990487865
#   /sys/kernel/debug/qcom_stats/ddr:Accumulated Duration: 13772019158
#
# 计算规则：
#   1. 以节点分组，取 Count / Last Entered At / Last Exited At / Accumulated Duration 四个字段
#   2. 窗口长度(s)  = (after 中所有节点 Last Entered/Exited At 最大值 - before 中同样最大值) / tick频率
#   3. 次数增量     = after.Count - before.Count
#   4. 休眠时长(s)  = (after.Accumulated Duration - before.Accumulated Duration) / tick频率，保留 2 位小数
#   5. 占窗口       = 休眠时长 / 窗口长度 * 100%，保留 1 位小数
#   6. 当前状态     = after 的 Last Entered At > Last Exited At 记为"休眠中"，否则"醒着"
#   7. 平均每次(s)  = 休眠时长 / 次数增量，次数增量为 0 时显示 "-"
#
# 输出：窗口长度 + 按占窗口降序的文本表格，按终端显示宽度对齐（中文占 2 列），
#       节点、当前状态左对齐，数值列右对齐
#
# 预期输出（示例数据 sleep_stats_1_1128-1428.txt 与 sleep_stats_2_1128-1430.txt，即快照改名为
# qcom_stats_N_<时间>.txt 之前采集的两份文件，tick=19200000）：
#   窗口长度（秒）：128.87
#
#   节点         次数增量  休眠时长(s)  占窗口  平均每次(s)  当前状态
#   -----------------------------------------------------------------
#   cdsp                0       128.91  100.0%            -  休眠中
#   modem             +22       128.70   99.9%         5.85  休眠中
#   adsp              +10       121.25   94.1%        12.13  休眠中
#   apss             +558       108.00   83.8%         0.19  醒着
#   ddr                +8        72.96   56.6%         9.12  醒着
#   cxsd               +8        72.96   56.6%         9.12  醒着
#   aosd             +123        72.92   56.6%         0.59  醒着
#   adsp_island         0         0.00    0.0%            -  醒着
# ============================================================

# ---------- 全局变量 ----------
DEFAULT_TICK=19200000
BEFORE=""
AFTER=""
TICK=""
# 明确忽略的节点：ddr_stats 是 LPM/频率明细；island_stats 与 adsp_island 数据重复
SKIP_NODES="ddr_stats island_stats"

# ---------- 通用可复用函数 ----------

err() {
    echo "[ERROR] $*" >&2
}

die() {
    err "$*"
    exit 1
}

usage() {
    echo ""
    echo "用法: sh power_qcom_stats_diff.sh <before.txt> <after.txt> [tick频率，默认${DEFAULT_TICK}]"
    echo "      adb shell \"sh -s <before> <after> [tick频率]\" < power_qcom_stats_diff.sh"
    echo ""
    echo "  before.txt / after.txt  power_qcom_stats.sh 生成的两份快照，顺序不能颠倒"
    echo "  tick频率                 qcom_stats 计数器时钟频率(Hz)，高通平台 arch timer 默认 19200000"
    echo ""
    echo "示例:"
    echo "  sh power_qcom_stats_diff.sh before.txt after.txt"
    echo "  sh power_qcom_stats_diff.sh before.txt after.txt 19200000"
    echo ""
    exit 1
}

# ---------- 参数解析与前置校验 ----------

# parse_args <before> <after> [tick频率]
parse_args() {
    case "$1" in
        -h|--help|help|usage|"") usage ;;
    esac

    if [ $# -lt 2 ] || [ $# -gt 3 ]; then
        err "参数个数错误，需要 2 到 3 个参数"
        usage
    fi
    BEFORE="$1"
    AFTER="$2"
    TICK="${3:-$DEFAULT_TICK}"

    [ -r "$BEFORE" ] || die "文件不存在或不可读: $BEFORE"
    [ -r "$AFTER" ] || die "文件不存在或不可读: $AFTER"
    case "$TICK" in
        ''|*[!0-9]*|0) die "tick频率必须为正整数: $TICK" ;;
    esac
    command -v awk >/dev/null 2>&1 || die "未找到 awk 命令"
}

# ---------- 业务函数 ----------

# do_diff：解析两份快照，输出窗口长度与对齐的文本统计表
# 行格式 <路径>:<字段>: <值>，以 ":" 为分隔符；-v 传入的变量只含数字和节点名，无转义问题
do_diff() {
    awk -v tick="$TICK" -v skip="$SKIP_NODES" '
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
        warn("[ERROR] 窗口长度为 0 或负数，请确认参数顺序为 <before> <after>，且两次快照之间设备未重启")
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
' "$BEFORE" "$AFTER"
}

# ---------- 主流程 ----------
main() {
    # 1. 参数解析与校验
    parse_args "$@"

    # 2. 对比两份快照并输出休眠统计表
    do_diff || exit 1
    exit 0
}

main "$@"
