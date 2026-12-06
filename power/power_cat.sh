#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-10-27
# Desc:   Power 直显工具集（结果直接打印到屏幕，不落盘）
# Usage:  adb shell "sh -s <wl|gpio|regu|regulator>" < power_cat.sh
# ============================================================

ACTION="$1"

usage() {
    echo "Usage:"
    echo "  power cat wl     Show wake locks"
    echo "  power cat gpio   Show GPIO status"
    echo "  power cat ws     Save wakeup sources to log"
    echo "  power cat ps     Show power supply info"
    echo "  power cat regu   Show regulator information"
    echo "  power cat regulator  Show regulators in use by consumers"
    echo "  power cat clk    Save clock summary to table"
    echo "  power cat cmd    Print adb raw commands of all subcommands"
}

# 查看 wakelock / wakeup 源
do_wakelock() {
    echo "===== [Kernel Wake Locks] ====="
    echo "wake_lock:   $(cat /sys/power/wake_lock 2>/dev/null)"
    echo "wake_unlock: $(cat /sys/power/wake_unlock 2>/dev/null)"
    echo ""
    echo "===== [Framework Wake Locks (dumpsys power)] ====="
    dumpsys power 2>/dev/null | grep -A 10 "Wake Locks:"
}

# 查看 wakeup sources（kernel debugfs），输出为标准 CSV，落盘由 PC 端重定向完成
do_wakesource() {
    # 尝试挂载 debugfs（需 root），失败不中断后续逻辑
    mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
    cat /sys/kernel/debug/wakeup_sources 2>/dev/null | awk '{printf "\""; for(i=1;i<=NF-9;i++){if(i>1)printf " ";printf "%s",$i}; printf "\""; for(i=NF-8;i<=NF;i++)printf ",%s",$i; printf "\n"}'
}

# 查看 GPIO 状态
do_gpio() {
    echo "===== [GPIO Status] ====="
    # 尝试挂载 debugfs（需 root），失败不中断后续逻辑
    mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null

    found=0
    # 1) 传统 debugfs gpio（优先，展示被申请引脚的全局号/方向/电平）
    if [ -r /sys/kernel/debug/gpio ]; then
        echo "--- /sys/kernel/debug/gpio ---"
        cat /sys/kernel/debug/gpio
        found=1
    fi

    # 2) libgpiod 工具链（展示全部 line 的静态配置）
    if command -v gpiodetect >/dev/null 2>&1; then
        echo "--- gpiodetect ---"
        gpiodetect
        echo "--- gpioinfo ---"
        gpioinfo
        found=1
    fi

    if [ "$found" -eq 0 ]; then
        echo "[WARN] 未找到可用的 GPIO 接口 (libgpiod / debugfs)"
    fi
}

# 查看电源供应信息
do_power_supply() {
    for d in /sys/class/power_supply/*; do
        [ -d "$d" ] || continue
        name=$(basename "$d")
        type=$(cat "$d/type" 2>/dev/null || echo 'unknown')
        printf '%-15s [ Type: %s ]\n' "$name" "$type"

        for f in "$d"/*; do
            [ -f "$f" ] || continue
            prop=$(basename "$f")

            # 过滤掉非数据节点
            case "$prop" in
                uevent|type|name|device|subsystem|power|wakeup|waiting_for_supplier) continue ;;
            esac

            val=$(cat "$f" 2>/dev/null)
            [ -z "$val" ] && continue

            d_val="$val"
            case "$prop" in
                voltage_*|current_*|charge_*|energy_*|capacity_now|capacity_full*)
                    # 处理微单位到毫单位的转换
                    if [ "$val" -ge 1000 ] || [ "$val" -le -1000 ] 2>/dev/null; then
                        d_val="$((val / 1000)) (m)"
                    fi
                    ;;
                temp*)
                    # 处理摄氏度转换 (毫度或 0.1 度)
                    [ "$val" -ge 1000 ] 2>/dev/null && d_val=$((val / 1000)) || { [ "$val" -ge 100 ] 2>/dev/null && d_val=$((val / 10)); }
                    ;;
            esac
            printf '  %-25s : %s\n' "$prop" "$d_val"
        done
    done
}

# 微伏转毫伏；空值或非数字返回 N/A
regu_to_mv() {
    case "$1" in
        ''|*[!0-9]*) echo 'N/A' ;;
        *)           echo $(( $1 / 1000 )) ;;
    esac
}

# 查看 regulator 供电单元信息（逐条读取即时打印，避免管道缓冲）
do_regulator() {
    echo "正在获取供电单元信息 (Regulators)..."
    printf '%-3s %-10s %-40s %-5s %-9s %-8s %-9s %-11s %-8s\n' \
        'ID' 'TYPE' 'NAME' 'USERS' 'STATE' 'STATUS' 'VOLT(mV)' 'MIN-MAX(mV)' 'MODE'
    echo "--------------------------------------------------------------------------------------------------------------"
    # 先对目录列表排序再逐条打印；不要对输出接 | sort，否则会缓冲到全部读完才显示
    for d in $(ls -d /sys/class/regulator/regulator.[0-9]* 2>/dev/null | sort -V); do
        id=${d##*regulator.}
        type='N/A';   read -r type   < "$d/type"   2>/dev/null
        name='N/A';   read -r name   < "$d/name"   2>/dev/null
        users='N/A';  read -r users  < "$d/num_users" 2>/dev/null
        state='N/A';  read -r state  < "$d/state"  2>/dev/null
        status='N/A'; read -r status < "$d/status" 2>/dev/null
        mode='N/A';   read -r mode   < "$d/mode"   2>/dev/null

        uv='';    read -r uv    < "$d/microvolts"     2>/dev/null
        uvmin=''; read -r uvmin < "$d/min_microvolts" 2>/dev/null
        uvmax=''; read -r uvmax < "$d/max_microvolts" 2>/dev/null

        volt=$(regu_to_mv "$uv")
        vmin=$(regu_to_mv "$uvmin")
        vmax=$(regu_to_mv "$uvmax")
        if [ "$vmin" = 'N/A' ] && [ "$vmax" = 'N/A' ]; then
            range='N/A'
        else
            range="$vmin~$vmax"
        fi

        printf '%-3s %-10s %-40s %-5s %-9s %-8s %-9s %-11s %-8s\n' \
            "$id" "$type" "$name" "$users" "$state" "$status" "$volt" "$range" "$mode"
    done
}

# 查看 regulator_summary（debugfs）：只保留 use>0 且 open>0（正在被具体设备使用）的 regulator
do_regulator_summary() {
    # 尝试挂载 debugfs（需 root），失败不中断后续逻辑
    mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
    REG_SUMMARY="/sys/kernel/debug/regulator/regulator_summary"
    if [ ! -r "$REG_SUMMARY" ]; then
        echo "[WARN] 节点不存在或不可读: $REG_SUMMARY (需 root / debugfs)"
        return 1
    fi

    echo "===== [Regulator Summary: regulators in use by consumers] ====="
    # 原始节点是内核固定列宽文本，长名字（>31 列）会把后续列顶歪；
    # 这里按字段重新对齐输出，只保留 use>0 且 open>0 的 regulator；
    # 按原始缩进还原层级（regulator 行 level*3+1 空格），子 regulator 用 2 空格/级缩进展示
    printf '%-40s %4s %5s %6s %-8s %8s %8s %8s %8s\n' \
        'NAME' 'USE' 'OPEN' 'BYPASS' 'OPMODE' 'VOLT' 'CURR' 'MIN' 'MAX'
    echo "-----------------------------------------------------------------------------------------------------------"
    awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function squash(s,    t) { t = trim(s); gsub(/[ \t]+/, " ", t); return t }
    function level_of(line,    i) {
        i = match(line, /[^ \t]/)
        if (i <= 1) return 0
        return int((i - 1) / 3)
    }
    {
        line = $0
        if (line ~ /^[ \t]*$/) next
        if ($2 == "use" && $3 == "open") next        # 表头
        if (trim(line) ~ /^-+$/) next                # 分隔线
        # regulator 行：name use open bypass opmode [volt curr min max]
        if ($2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ && $5 ~ /^[A-Za-z]/) {
            # $2=use, $3=open，两者都 >0 才算正在被设备使用
            show = ($2 + 0 > 0 && $3 + 0 > 0)
            reglevel = level_of(line)
            if (show) {
                name = sprintf("%" (reglevel * 2) "s%s", "", $1)
                printf "%-40s %4s %5s %6s %-8s %8s %8s %8s %8s\n", \
                       name, $2, $3, $4, $5, $6, $7, $8, $9
                shown = 1
            }
            next
        }
        if (show)                                    # 缩进行为 consumer，挂在所属 regulator 下
            print sprintf("%" (reglevel * 2 + 4) "s- %s", "", squash(line))
    }
    END { if (!shown) print "(no regulator is in use by a consumer)" }
    ' "$REG_SUMMARY"
}

# 查看时钟树摘要 (clk_summary)，原样输出，落盘由 PC 端重定向完成
do_clk() {
    # 尝试挂载 debugfs（需 root），失败不中断后续逻辑
    mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
    cat /sys/kernel/debug/clk/clk_summary 2>/dev/null
}

# 打印除 cmd 外其它子命令对应的 adb 原始命令
do_cmd() {
    cat <<'EOF'
===== [power cat 子命令对应的 adb 原始命令] =====

[wl] Show wake locks
adb shell cat /sys/power/wake_lock
adb shell cat /sys/power/wake_unlock
adb shell dumpsys power | grep -A 10 "Wake Locks:"

[gpio] Show GPIO status
adb shell mount -t debugfs debugfs /sys/kernel/debug
adb shell cat /sys/kernel/debug/gpio
adb shell gpiodetect
adb shell gpioinfo

[ws] Save wakeup sources to CSV
adb shell mount -t debugfs debugfs /sys/kernel/debug
adb shell cat /sys/kernel/debug/wakeup_sources

[ps] Show power supply info
adb shell "cat /sys/class/power_supply/*/uevent"

[regu] Show regulator information
adb shell "grep -H '' /sys/class/regulator/regulator.*/name /sys/class/regulator/regulator.*/type /sys/class/regulator/regulator.*/state /sys/class/regulator/regulator.*/status /sys/class/regulator/regulator.*/num_users /sys/class/regulator/regulator.*/microvolts /sys/class/regulator/regulator.*/min_microvolts /sys/class/regulator/regulator.*/max_microvolts /sys/class/regulator/regulator.*/mode"

[regulator] Show regulators in use by consumers
adb shell mount -t debugfs debugfs /sys/kernel/debug
adb shell cat /sys/kernel/debug/regulator/regulator_summary

[clk] Save clock summary to CSV
adb shell mount -t debugfs debugfs /sys/kernel/debug
adb shell cat /sys/kernel/debug/clk/clk_summary

[irq] Save interrupts to xlsx
adb shell cat /proc/interrupts > interrupts.txt
python power_cat_parse.py irq interrupts.txt interrupts.xlsx
EOF
}

case "$ACTION" in
    wl)   do_wakelock ;;
    gpio) do_gpio ;;
    ws)   do_wakesource ;;
    ps)   do_power_supply ;;
    regu) do_regulator ;;
    regulator) do_regulator_summary ;;
    clk)  do_clk ;;
    cmd)  do_cmd ;;
    -h|--help|help|usage|"")
        usage
        ;;
    *)
        echo "[ERROR] 未知参数: $ACTION" >&2
        usage
        exit 1
        ;;
esac