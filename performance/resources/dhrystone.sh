#!/system/bin/sh
# ============================================================
# Author: WangQiang
# Date:   2026-11-20
# Desc:   Dhrystone 循环压力脚本 (单进程/多进程 worker 共用)
#         nohup ./dhrystone.sh [idx] 后台常驻, 进程名含 dhrystone 可 grep 可 kill
# Usage:  nohup /data/dhrystone.sh [worker_idx]
#         无参数 = 单进程模式(结果写 dhrystone_results.txt)
#         带参数 = 多进程 worker(结果写 dhrystone_results_<idx>.txt)
# ============================================================

DHRY_ELF="/data/dhrystone.elf"
ITERATIONS=300000000
RESULT_PREFIX="/data/dhrystone_results"

while true
do
    if [ -n "$1" ]; then
        echo "$ITERATIONS" | "$DHRY_ELF" >> "${RESULT_PREFIX}_$1.txt"
    else
        echo "$ITERATIONS" | "$DHRY_ELF" >> "${RESULT_PREFIX}.txt"
    fi
done
