#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-07
# Desc:   GPIO 状态采集与对比，由 power_diff.bat 的 "gpio start|stop|simple|cmd" 经 stdin 调用
#         start  挂载 debugfs 后把 GPIO 状态 dump 到 /data/gpio_1_<tag>.txt
#         stop   复用 start 的 tag，dump 到 /data/gpio_2_<tag>.txt
#         simple  在设备上直接对比最近一对同 tag 的快照，打印状态发生变化的 GPIO
#         cmd    打印对应的手动 adb 命令
#         tag 为 start 时的月日-时分秒，start 与 stop 使用同一个 tag
# Usage:  adb shell "sh -s <start|stop|simple|cmd>" < power_gpio_stats.sh
# ============================================================

ACTION="$1"
TAG=""

DEBUGFS_DIR="/sys/kernel/debug"
GPIO_NODE="${DEBUGFS_DIR}/gpio"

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
    echo "用法: adb shell \"sh -s <start|stop|simple|cmd>\" < power_gpio_stats.sh"
    echo ""
    echo "  start  挂载 debugfs 后采集 GPIO 状态到 /data/gpio_1_<tag>.txt"
    echo "  stop   复用 start 的 tag，采集到 /data/gpio_2_<tag>.txt"
    echo "  simple  对比最近一对同 tag 的快照，直接打印状态发生变化的 GPIO"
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

# 采集前准备：挂载 debugfs（GPIO 状态位于 debugfs 下）
do_prepare() {
    if [ ! -r "$GPIO_NODE" ]; then
        mount -t debugfs none "$DEBUGFS_DIR" 2>/dev/null
    fi
    [ -r "$GPIO_NODE" ] || die "节点不可读: $GPIO_NODE（需 root 且 debugfs 已挂载）"
}

# do_snapshot <序号>：把 GPIO 状态 dump 到 /data/gpio_<序号>_<tag>.txt
# start 自动生成 tag（月日-时分秒）；stop 取最新一份第一份快照的 tag，保证两份快照同 tag
# 内容与 power_cat.sh 的 do_gpio 一致：debugfs gpio 为主，libgpiod 工具存在时追加 gpioinfo
do_snapshot() {
    local idx="$1"
    local out_file
    local latest

    [ -r "$GPIO_NODE" ] || die "节点不可读: $GPIO_NODE，请先执行 power diff gpio start"
    if [ "$idx" -eq 1 ]; then
        TAG="$(date +%m%d-%H%M%S)"
    else
        latest=$(ls -t /data/gpio_1_*.txt 2>/dev/null | head -n 1)
        [ -n "$latest" ] || die "未找到第一份快照，请先执行 power diff gpio start"
        TAG="${latest##*/}"
        TAG="${TAG#gpio_1_}"
        TAG="${TAG%.txt}"
    fi

    out_file="/data/gpio_${idx}_${TAG}.txt"
    {
        echo "--- /sys/kernel/debug/gpio ---"
        cat "$GPIO_NODE"
        if command -v gpiodetect >/dev/null 2>&1; then
            echo "--- gpiodetect ---"
            gpiodetect
            echo "--- gpioinfo ---"
            gpioinfo
        fi
    } > "$out_file" 2>/dev/null
    [ -s "$out_file" ] || die "采集 GPIO 状态失败或结果为空: $out_file"
    log "已生成 $out_file"
}

# ---------- 快照对比 ----------

# find_pair：按时间从新到旧查找最近一对同 tag 的快照，结果存入 PAIR1 / PAIR2
find_pair() {
    PAIR1=""
    PAIR2=""
    local f
    local tag

    for f in $(ls -t /data/gpio_2_*.txt 2>/dev/null); do
        tag="${f##*/}"
        tag="${tag#gpio_2_}"
        tag="${tag%.txt}"
        if [ -f "/data/gpio_1_${tag}.txt" ]; then
            PAIR1="/data/gpio_1_${tag}.txt"
            PAIR2="$f"
            return 0
        fi
    done
    return 1
}

# do_diff <before> <after>：对比两份快照，打印状态发生变化的 GPIO 列表
#
# 只解析 /sys/kernel/debug/gpio 中的引脚行（其它行忽略）：
#    gpio-5   (vph_pwr             ) out hi
#    gpio-6   (                    |pm8550_resin_in     ) in  hi active-high
# 括号内为 "<使用者>|<标签>"（旧内核只有 "<标签>"），括号后依次为方向、电平、附加标志。
# debugfs 只列出已被申请的引脚，因此：
#   只在 before 中出现 -> 已释放；只在 after 中出现 -> 新申请；
#   两边都有但方向 / 电平 / 标志 / 标签 / 使用者不同 -> 逐项列出变化
# 按 GPIO 编号升序输出；除最后一列"变化"外表头均为 ASCII，避免中文对齐问题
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

# 解析一行引脚记录，fidx=1 before，2=after
function store(line, fidx,    lp, rp, num, inner, bar, n, a, i) {
    if (line !~ /gpio-[0-9]+[ \t]*\(/)
        return
    sub(/^[ \t]+/, "", line)
    lp = index(line, "(")
    rp = index(line, ")")
    if (!lp || rp < lp)
        return
    num = line
    sub(/[ \t].*/, "", num)
    sub(/^gpio-/, "", num)
    inner = trim(substr(line, lp + 1, rp - lp - 1))
    bar = index(inner, "|")
    if (bar) {
        dsc[num, fidx] = trim(substr(inner, 1, bar - 1))
        lab[num, fidx] = trim(substr(inner, bar + 1))
    } else {
        dsc[num, fidx] = ""
        lab[num, fidx] = inner
    }
    n = split(substr(line, rp + 1), a, /[ \t]+/)
    for (i = 1; i <= n; i++) {
        if (a[i] == "")
            continue
        if (dir[num, fidx] == "")
            dir[num, fidx] = a[i]
        else if (lvl[num, fidx] == "")
            lvl[num, fidx] = a[i]
        else
            flg[num, fidx] = flg[num, fidx] (flg[num, fidx] == "" ? "" : " ") a[i]
    }
    has[num, fidx] = 1
    if (!(num in seen)) {
        seen[num] = 1
        order[++nkeys] = num
    }
}

# 引脚在某一侧的 "方向 电平"，该侧没有记录时为 "-"
function state_of(num, fidx) {
    if (!has[num, fidx])
        return "-"
    return dir[num, fidx] " " lvl[num, fidx]
}

# 生成引脚的变更说明；无变化返回空串
function change_of(num,    m, b, a) {
    if (!has[num, 1])
        return "新申请"
    if (!has[num, 2])
        return "已释放"
    m = ""
    if (lab[num, 1] != lab[num, 2])
        m = add(m, "标签 " (lab[num, 1] == "" ? "-" : lab[num, 1]) "->" (lab[num, 2] == "" ? "-" : lab[num, 2]))
    if (dsc[num, 1] != dsc[num, 2])
        m = add(m, "使用者 " (dsc[num, 1] == "" ? "-" : dsc[num, 1]) "->" (dsc[num, 2] == "" ? "-" : dsc[num, 2]))
    if (dir[num, 1] != dir[num, 2])
        m = add(m, "方向 " dir[num, 1] "->" dir[num, 2])
    if (lvl[num, 1] != lvl[num, 2])
        m = add(m, "电平 " lvl[num, 1] "->" lvl[num, 2])
    if (flg[num, 1] != flg[num, 2]) {
        b = (flg[num, 1] == "" ? "-" : flg[num, 1])
        a = (flg[num, 2] == "" ? "-" : flg[num, 2])
        m = add(m, "标志 " b "->" a)
    }
    return m
}

{
    sub(/\r$/, "")
    store($0, (FILENAME == ARGV[1]) ? 1 : 2)
}
END {
    for (i = 1; i <= nkeys; i++) {
        k = order[i]
        if (has[k, 1])
            nb++
        if (has[k, 2])
            na++
        msg = change_of(k)
        if (msg == "")
            continue
        chg[++nchg] = k
        cmsg[nchg] = msg
    }
    printf "GPIO 数量：前 %d 个，后 %d 个；未变化 %d 个，变化 %d 个\n\n", nb, na, nkeys - nchg, nchg
    if (!nchg) {
        print "测试窗口内 GPIO 状态无变化"
        exit 0
    }

    wg = length("GPIO")
    wl = length("LABEL")
    wb = length("BEFORE")
    wa = length("AFTER")
    for (i = 1; i <= nchg; i++) {
        k = chg[i]
        cb[i] = state_of(k, 1)
        ca[i] = state_of(k, 2)
        cl[i] = (lab[k, 2] != "" ? lab[k, 2] : lab[k, 1])
        if (cl[i] == "")
            cl[i] = "-"
        if (length(k) > wg)
            wg = length(k)
        if (length(cl[i]) > wl)
            wl = length(cl[i])
        if (length(cb[i]) > wb)
            wb = length(cb[i])
        if (length(ca[i]) > wa)
            wa = length(ca[i])
    }

    # 列间空 2 格；最后一列"变化"左侧不再补空格
    print "GPIO" fill(" ", wg - 4) "  " "LABEL" fill(" ", wl - 5) "  " \
        "BEFORE" fill(" ", wb - 6) "  " "AFTER" fill(" ", wa - 5) "  " "变化"
    print fill("-", wg + wl + wb + wa + 4 + 12)
    for (i = 1; i <= nchg; i++)
        print chg[i] fill(" ", wg - length(chg[i])) "  " \
            cl[i] fill(" ", wl - length(cl[i])) "  " \
            cb[i] fill(" ", wb - length(cb[i])) "  " \
            ca[i] fill(" ", wa - length(ca[i])) "  " cmsg[i]
}
' "$1" "$2"
}

# do_simple：对比最近一对同 tag 的快照，变化列表直接打印到屏幕
do_simple() {
    find_pair || die "未找到同 tag 的两份快照，请依次执行 power diff gpio start 和 power diff gpio stop 后重试"
    log "对比 $PAIR1 与 $PAIR2"
    do_diff "$PAIR1" "$PAIR2"
}

# do_cmd：打印手动执行时对应的 adb 命令
do_cmd() {
    cat <<'EOF'
Step 1 - snapshot GPIO status before test
adb root
adb shell "mount -t debugfs none /sys/kernel/debug"
adb shell "cat /sys/kernel/debug/gpio > /data/gpio_1.txt"

Step 2 - run USB test, then snapshot GPIO status after test
adb shell "cat /sys/kernel/debug/gpio > /data/gpio_2.txt"

Step 3 - pull the four files to local
adb pull /data/gpio_1.txt
adb pull /data/gpio_2.txt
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
