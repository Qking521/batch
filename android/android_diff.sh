#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-12-09
# Desc:   Android 状态快照对比：测试前后各抓一份快照并对比
# Usage:  adb shell "sh -s <start|stop|simple|cmd> <setting|prop|audio>" < android_diff.sh
#         快照文件：/data/<action>_1|2_<tag>.txt，tag = MMDD-HHMMSS，start 与 stop 使用同一个 tag
# ============================================================

SUBCMD="$1"
ACTION="$2"

OUT_DIR="/data"
ACTION_LIST="setting prop audio"

usage() {
    echo "用法: ad diff [setting|prop|audio|all] [start/stop/simple/compare/cmd]"
    echo ""
    echo "参数说明:"
    echo "  setting  : Settings 三库 (global / system / secure)，快照文件 setting_1|2_<tag>.txt"
    echo "  prop     : 系统属性 (getprop)，快照文件 prop_1|2_<tag>.txt"
    echo "  audio    : 各音频流音量与静音状态 (dumpsys audio)，快照文件 audio_1|2_<tag>.txt"
    echo "  all      : 以上三项全部执行"
    echo "  start    : 测试前抓取快照"
    echo "  stop     : 测试后抓取快照，与最近一次 start 使用同一个 tag"
    echo "  simple   : 在设备端直接对比最近一对同 tag 快照并打印，不 pull"
    echo "  compare  : pull 最近一对同 tag 快照到本地，打印对比结果并打开 Beyond Compare"
    echo "  cmd      : 打印对应的手动 adb 命令"
}

# ===================== 快照采集 =====================
# 将当前状态输出到 stdout，文件内容不带时间戳等易变信息，保证两次快照可以直接对比
do_capture() {
    case "$ACTION" in
        setting)
            for db in global system secure; do
                settings list "$db" 2>/dev/null | sed "s/^/[$db] /"
            done
            ;;
        prop)
            getprop 2>/dev/null
            ;;
        audio)
            dumpsys audio 2>/dev/null | awk '
                /- STREAM_/ {
                    stream=$2
                    gsub(/:/, "", stream)
                }
                /streamVolume:/ {
                    sub(/^[ \t]+/, "")
                    if (stream != "") print "[audio] " stream " " $0
                }
                /Muted: (true|false)/ {
                    sub(/^[ \t]+/, "")
                    if (stream != "") print "[audio] " stream " " $0
                }
            '
            ;;
    esac
}

# ===================== start / stop =====================
# $1 = 1|2，$2 = 可选的 tag（all start 时传入，保证各项使用同一个 tag）
do_snapshot() {
    IDX="$1"
    TAG="$2"

    if [ "$IDX" = "1" ]; then
        if [ -z "$TAG" ]; then
            TAG=$(date +%m%d-%H%M%S 2>/dev/null)
        fi
        if [ -z "$TAG" ]; then
            echo "[ERROR] 获取时间失败，无法生成 tag"
            return 1
        fi
    else
        # stop 复用最近一份第一快照的 tag，保证两份快照配成一对
        LAST=$(ls -t "$OUT_DIR/$ACTION"_1_*.txt 2>/dev/null | head -n 1)
        if [ -z "$LAST" ]; then
            echo "[ERROR] 未找到第一份快照 (${OUT_DIR}/${ACTION}_1_*.txt)，请先执行 ad diff $ACTION start"
            return 1
        fi
        TAG="${LAST##*_1_}"
        TAG="${TAG%.txt}"
    fi

    SNAP="$OUT_DIR/${ACTION}_${IDX}_${TAG}.txt"
    do_capture > "$SNAP" 2>/dev/null

    if [ ! -s "$SNAP" ]; then
        echo "[WARN] 快照内容为空: $SNAP (节点不可读或无权限)"
        echo "[WARN] 已删除空文件"
        rm -f "$SNAP"
        return 1
    fi

    echo "[OK] 快照已保存: $SNAP"
}

# ===================== simple =====================
# 按条目的 key 配对比较：setting 以 "=" 前的部分为 key，prop 以 ":" 前的部分为 key，
# audio 以 "[audio] <流名> <字段名>:" 为 key；只打印值变化、新增、移除的条目
diff_snapshot() {
    ACTION="$ACTION" awk '
        function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
        function key_of(s,   i) {
            if (ACTION == "audio") return $1 " " $2 " " $3
            i = index(s, (ACTION == "prop") ? ":" : "=")
            return (i > 0) ? substr(s, 1, i - 1) : s
        }
        function val_of(s,   k, v) {
            k = key_of(s)
            v = trim(substr(s, length(k) + 1))
            sub(/^[=:]/, "", v)
            return trim(v)
        }
        NR == FNR {
            line = $0; sub(/\r$/, "", line)
            if (trim(line) == "") next
            k = key_of(line)
            before[k] = val_of(line)
            order[++n] = k
            next
        }
        {
            line = $0; sub(/\r$/, "", line)
            if (trim(line) == "") next
            k = key_of(line)
            v = val_of(line)
            seen[k] = 1
            if (!(k in before)) {
                added[++a] = k " = " v
            } else if (before[k] != v) {
                changed[++c] = k " : " before[k] " -> " v
            }
        }
        END {
            # 没有任何差异时只提示一行
            if (c + a + r == 0) {
                print "  两份快照无差异"
                exit
            }
            # 只显示有内容的类别，计数用 +0 保证未初始化时按 0 输出
            if (c > 0) {
                print "  [值变化] " c + 0
                for (i = 1; i <= c; i++) print "    " changed[i]
            }
            if (a > 0) {
                print "  [新增]   " a + 0
                for (i = 1; i <= a; i++) print "    " added[i]
            }
            for (i = 1; i <= n; i++) if (!(order[i] in seen)) removed[++r] = order[i] " = " before[order[i]]
            if (r > 0) {
                print "  [移除]   " r + 0
                for (i = 1; i <= r; i++) print "    " removed[i]
            }
        }
    ' "$1" "$2"
}

do_simple() {
    # 取最近的一对同 tag 快照：最新的 _2_ 文件且对应的第一份快照也存在
    PAIR_TAG=""
    for f in $(ls -t "$OUT_DIR/$ACTION"_2_*.txt 2>/dev/null); do
        TAG="${f##*_2_}"
        TAG="${TAG%.txt}"
        if [ -f "$OUT_DIR/${ACTION}_1_${TAG}.txt" ]; then
            PAIR_TAG="$TAG"
            break
        fi
    done
    if [ -z "$PAIR_TAG" ]; then
        echo "[ERROR] 设备上没有成对的 $ACTION 快照，请先执行 ad diff $ACTION start 和 stop"
        return 1
    fi

    echo "===== [ad diff $ACTION] tag: $PAIR_TAG ====="
    echo "  对比: ${ACTION}_1_$PAIR_TAG.txt -> ${ACTION}_2_$PAIR_TAG.txt"
    diff_snapshot "$OUT_DIR/${ACTION}_1_${PAIR_TAG}.txt" "$OUT_DIR/${ACTION}_2_${PAIR_TAG}.txt"
}

# ===================== cmd =====================
do_cmd() {
    case "$ACTION" in
        setting) CMD='settings list global; settings list system; settings list secure' ;;
        prop)    CMD='getprop' ;;
        audio)   CMD='dumpsys audio' ;;
    esac
    cat <<EOF
===== [ad diff $ACTION 手动命令] =====

Step 1: 测试前抓取快照
  adb shell "$CMD" > ${ACTION}_1.txt

Step 2: 测试后抓取快照
  adb shell "$CMD" > ${ACTION}_2.txt

Step 3: 对比两份快照
  diff ${ACTION}_1.txt ${ACTION}_2.txt
EOF
    if [ "$ACTION" = "audio" ]; then
        echo ""
        echo "注意: dumpsys audio 原始输出含实时变化的字段，手动 diff 会有干扰，建议使用 ad diff audio simple"
    fi
}

# ===================== 入口 =====================
# 对当前 $ACTION 执行子命令，失败时返回 1（不退出，便于 all 继续执行其余项）
run_subcmd() {
    case "$SUBCMD" in
        start)  do_snapshot 1 "$ALL_TAG" ;;
        stop)   do_snapshot 2 ;;
        simple) do_simple ;;
        cmd)    do_cmd ;;
        *)      usage; return 1 ;;
    esac
}

if [ "$ACTION" = "all" ]; then
    # all start 时各项共用同一个 tag，方便把同一轮测试的快照对应起来
    ALL_TAG=""
    if [ "$SUBCMD" = "start" ]; then
        ALL_TAG=$(date +%m%d-%H%M%S 2>/dev/null)
        if [ -z "$ALL_TAG" ]; then
            echo "[ERROR] 获取时间失败，无法生成 tag"
            exit 1
        fi
    fi

    ANY_FAIL=0
    for ACTION in $ACTION_LIST; do
        run_subcmd || ANY_FAIL=1
    done
    exit "$ANY_FAIL"
fi

case "$ACTION" in
    setting|prop|audio) ;;
    *) usage; exit 1 ;;
esac

run_subcmd || exit 1
