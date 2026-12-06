#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Power cat 的 PC 端解析器。

把设备端抓取的原始文本，按子命令解析为 xlsx 表格。

Usage:
    python power_cat_parse.py <subcommand> <input_txt> <output_xlsx>

子命令：
    irq        解析 /proc/interrupts
    regulator  解析 /sys/kernel/debug/regulator/regulator_summary
"""
import sys
import re

from openpyxl import Workbook
from openpyxl.styles import Font, PatternFill, Alignment
from openpyxl.utils import get_column_letter


def _write_xlsx(out_path, rows, widths, footer=None, auto_filter=True):
    """rows: 数据行（含表头）。footer: 末尾插入的说明文字（红色跨列）。

    auto_filter: 为 True 时对数据区启用 Excel 数据筛选（首行表头出现下拉箭头），
    所有表格默认开启。
    """
    wb = Workbook()
    ws = wb.active

    header = rows[0]
    for c, h in enumerate(header, 1):
        cell = ws.cell(row=1, column=c, value=h)
        cell.font = Font(bold=True)

    for r, row in enumerate(rows[1:], start=2):
        for c, v in enumerate(row, 1):
            ws.cell(row=r, column=c, value=v)

    # 启用数据筛选：范围只覆盖表头 + 数据区（排除下方 footer）
    if auto_filter:
        last_col = get_column_letter(len(header))
        ws.auto_filter.ref = 'A1:%s%d' % (last_col, len(rows))

    # 列宽自适应（限制上下限，保证每个单元格内容充分显示）
    for c, w in enumerate(widths, 1):
        ws.column_dimensions[get_column_letter(c)].width = w

    if footer:
        fr = len(rows) + 2  # 空一行
        last_col = len(header)
        ws.merge_cells(start_row=fr, start_column=1, end_row=fr, end_column=last_col)
        cell = ws.cell(row=fr, column=1, value=footer)
        cell.font = Font(color='FFFF0000')
        cell.alignment = Alignment(wrap_text=True, vertical='center')
        # 结构化 footer 按行显示，行高随行数拉开，保证完整可见
        nlines = str(footer).count('\n') + 1
        ws.row_dimensions[fr].height = 15 * nlines

    wb.save(out_path)


def _fill_sheet(ws, rows, widths):
    """向工作表写入表头 + 数据，开启筛选并设置列宽。"""
    header = rows[0]
    for c, h in enumerate(header, 1):
        cell = ws.cell(row=1, column=c, value=h)
        cell.font = Font(bold=True)

    for r, row in enumerate(rows[1:], start=2):
        for c, v in enumerate(row, 1):
            ws.cell(row=r, column=c, value=v)

    last_col = get_column_letter(len(header))
    ws.auto_filter.ref = 'A1:%s%d' % (last_col, len(rows))

    for c, w in enumerate(widths, 1):
        ws.column_dimensions[get_column_letter(c)].width = w


def _write_xlsx_multi_sheet(out_path, sheets):
    """sheets: [(sheet 标题, rows, widths), ...]，写入同一 xlsx 的不同 sheet。"""
    wb = Workbook()
    for i, (title, rows, widths) in enumerate(sheets):
        ws = wb.active if i == 0 else wb.create_sheet()
        ws.title = title
        _fill_sheet(ws, rows, widths)
    wb.save(out_path)


def parse_irq(in_path, out_path):
    """解析 /proc/interrupts 为 xlsx。"""
    header = ['IRQ号', 'CPU0', 'CPU1', 'CPU2', 'CPU3', 'CPU4', 'CPU5', 'CPU6', 'CPU7',
              '中断控制器', '硬件中断号', '触发类型', '设备名']
    rows = [header]
    with open(in_path, 'r', encoding='utf-8', errors='replace') as f:
        for raw in f:
            line = raw.strip()
            if not line:
                continue
            parts = line.split()
            if parts[0] == 'CPU0':
                continue
            irq = parts[0].rstrip(':')
            if irq == 'Err':
                continue
            cpus = parts[1:9]
            rest = parts[9:]
            if irq.startswith('IPI'):
                row = [irq] + cpus + ['', '', '', ' '.join(rest)]
            else:
                controller = rest[0] if len(rest) > 0 else ''
                hwirq = rest[1] if len(rest) > 1 else ''
                trig = rest[2] if len(rest) > 2 else ''
                device = ' '.join(rest[3:]) if len(rest) > 3 else ''
                row = [irq] + cpus + [controller, hwirq, trig, device]
            rows.append(row)

    widths = [8, 10, 10, 10, 10, 10, 10, 10, 10, 16, 10, 8, 30]
    footer = ('硬件中断号范围：\n'
              '0~15 → SGI（软件生成中断）\n'
              '16~31 → PPI（每个CPU私有外设中断）\n'
              '32~1019 → SPI（共享外设中断）')
    _write_xlsx(out_path, rows, widths, footer=footer)


def parse_clk(in_path, out_path):
    """解析 /sys/kernel/debug/clk/clk_summary 为 xlsx。

    原始格式为固定列宽文本，共 11 列：
      clock enable_count prepare_count protect_count rate accuracy phase duty_cycle hardware_enable consumer id
    clock/consumer/id 可能跨多行（续行只填 consumer/id），解析时合并到同一行。
    """
    header = ['时钟名', '启用计数', '准备计数', '保护计数', '频率', '精度',
              '相位', '占空比', '硬件使能', '消费者', '连接ID']
    rows = [header]

    with open(in_path, 'r', encoding='utf-8', errors='replace') as f:
        lines = [ln.rstrip('\n').rstrip('\r') for ln in f]

    # 跳到分隔线之后：主数据行有 11 个空白分隔字段，续行只有 2 个（consumer + id）
    start = 0
    for i, ln in enumerate(lines):
        if ln.strip() and set(ln.strip()) <= {'-'}:
            start = i + 1
            break

    data_rows = []
    for ln in lines[start:]:
        parts = ln.split()
        if not parts:
            continue
        if len(parts) == 11:
            # 单个 consumer/id 可能带下划线，保持不变
            data_rows.append(parts)
        elif len(parts) == 2 and data_rows:
            prev = data_rows[-1]
            if parts[0]:
                prev[9] = (prev[9] + '; ' + parts[0]).strip('; ')
            if parts[1]:
                prev[10] = (prev[10] + '; ' + parts[1]).strip('; ')

    rows.extend(data_rows)

    widths = [26, 10, 10, 10, 14, 10, 10, 10, 10, 34, 30]
    _write_xlsx(out_path, rows, widths)


def parse_gpio(in_path, out_path):
    """解析 GPIO 原始输出为 xlsx，debugfs 与 libgpiod 分属两个 sheet。

    来源（由 sh 的 do_gpio 输出，两者都可能出现）：
      1. debugfs ：/sys/kernel/debug/gpio 的 gpio-<N> (label) [in|out] [lo|hi] 行
      2. libgpiod：gpiodetect 列出 chip，gpioinfo 列出每根 line 的方向/值
    目标：两个节点各一张表，读原始内容不互相覆盖。
    """
    with open(in_path, 'r', encoding='utf-8', errors='replace') as f:
        lines = [ln.rstrip('\n').rstrip('\r') for ln in f]

    # debugfs 表：全局 GPIO 号 + 申请名 label + 方向 + 电平
    debugfs_header = ['GPIO', '名称(label)', '方向', '值', '附加']
    debugfs_rows = [debugfs_header]

    # libgpiod 表：chip + 局部 offset + 静态名称/消费者/方向/active
    lib_header = ['Chip', 'GPIO', '名称', '消费者', '方向', 'active', '附加']
    lib_rows = [lib_header]

    grp_detect_re = re.compile(r'^(gpiochip\d+)\s+\[(.*?)\]\s*\((\d+)\s+lines?\)')
    grp_head_re = re.compile(r'^(gpiochip\d+)\s*-\s*(\d+)\s+lines?:')
    grp_line_re = re.compile(r'^\s*line\s+(\d+):\s+(.*)$')
    dbg_line_re = re.compile(r'^\s*gpio-(\d+)\s*\(([^)]*)\)\s*(.*)$')

    cur_src = ''
    cur_chip = ''

    for line in lines:
        # ---- 节标记（切换来源）----
        if '--- /sys/kernel/debug/gpio ---' in line:
            cur_src = 'debugfs'
            continue
        if '--- gpiodetect ---' in line:
            cur_src = 'gpiodetect'
            continue
        if '--- gpioinfo ---' in line:
            cur_src = 'gpioinfo'
            continue

        # ---- libgpiod：----
        if cur_src in ('gpiodetect', 'gpioinfo'):
            # chip 列表（gpiodetect）
            m = grp_detect_re.match(line)
            if m:
                cur_chip = m.group(1)
                lib_rows.append([cur_chip, '', '', '', '', '',
                                 'label=%s lines=%s' % (m.group(2), m.group(3))])
                continue
            # chip 表头（gpioinfo）
            m = grp_head_re.match(line)
            if m:
                cur_chip = m.group(1)
                continue
            # 单根 line（gpioinfo）
            m = grp_line_re.match(line)
            if m:
                parts = m.group(2).split()
                name = parts[0].strip('"') if parts else ''
                consumer = parts[1] if len(parts) > 1 else ''
                direction = parts[2] if len(parts) > 2 else ''
                active = parts[3] if len(parts) > 3 else ''
                extra = ' '.join(parts[4:]) if len(parts) > 4 else ''
                lib_rows.append([cur_chip, m.group(1), name, consumer,
                                 direction, active, extra])
                continue

        # ---- debugfs：----
        if cur_src == 'debugfs':
            m = dbg_line_re.match(line)
            if m:
                rest = m.group(3).split()
                direction = rest[0] if len(rest) > 0 else ''
                value = rest[1] if len(rest) > 1 else ''
                extra = ' '.join(rest[2:]) if len(rest) > 2 else ''
                debugfs_rows.append([m.group(1), m.group(2).strip(),
                                     direction, value, extra])
                continue

        # 标题/空行等忽略

    sheets = [
        ('debugfs', debugfs_rows, [10, 24, 8, 8, 12]),
        ('libgpiod', lib_rows, [14, 8, 16, 14, 10, 12, 30]),
    ]
    _write_xlsx_multi_sheet(out_path, sheets)


def parse_regulator(in_path, out_path):
    """解析 /sys/kernel/debug/regulator/regulator_summary 为 xlsx。

    原始格式为固定列宽文本，长名字会把后续列顶歪，因此按空白字段解析：
      1. regulator 行：name use open bypass opmode [volt curr min max]
      2. 其余非空行为 consumer，归属到上一个 regulator（CONSUMER 列）
    内核通过缩进表达父子关系（regulator 行 level*3+1 空格，consumer 行 level*3+4），
    这里按缩进还原层级，补充 LEVEL 与上级电源轨两列。
    不做过滤，保留原始发生的全部条目。
    """
    header = ['稳压器', 'LEVEL', '上级电源轨', 'USE', 'OPEN', 'BYPASS', 'OPMODE',
              'VOLTAGE', 'CURRENT', 'MIN', 'MAX', 'CONSUMER']
    rows = [header]

    with open(in_path, 'r', encoding='utf-8', errors='replace') as f:
        lines = [ln.rstrip('\n').rstrip('\r') for ln in f]

    parents = {}
    cur = ''
    for line in lines:
        parts = line.split()
        if not parts:
            continue
        # 表头 / 分隔线
        if len(parts) >= 2 and parts[1] == 'use':
            continue
        if len(parts) == 1 and set(parts[0]) == {'-'}:
            continue

        indent = len(line) - len(line.lstrip())
        # regulator 行：name use open bypass opmode ...
        if (len(parts) >= 5 and parts[1].isdigit() and parts[2].isdigit()
                and parts[3].isdigit() and parts[4].isalpha()):
            level = max((indent - 1) // 3, 0)
            parent = parents.get(level - 1, '') if level > 0 else ''
            cur = parts[0]
            parents[level] = cur
            for k in [k for k in parents if k > level]:
                del parents[k]
            parts += [''] * (9 - len(parts))
            rows.append([cur, level, parent, parts[1], parts[2], parts[3],
                         parts[4], parts[5], parts[6], parts[7], parts[8], ''])
            continue

        # consumer 行：缩进比所属 regulator 多 3 列
        level = max((indent - 4) // 3, 0)
        rows.append([parents.get(level, cur)] + [''] * 10 + [' '.join(parts)])

    widths = [42, 6, 26, 6, 6, 7, 10, 10, 9, 8, 8, 46]
    _write_xlsx(out_path, rows, widths)


PARSERS = {
    'irq': parse_irq,
    'clk': parse_clk,
    'gpio': parse_gpio,
    'regulator': parse_regulator,
}


def main():
    if len(sys.argv) != 4:
        print('Usage: power_cat_parse.py <subcommand> <input_txt> <output_xlsx>', file=sys.stderr)
        sys.exit(1)
    sub = sys.argv[1]
    parser = PARSERS.get(sub)
    if parser is None:
        print('[ERROR] 未知子命令: %s (可用: %s)' % (sub, ', '.join(PARSERS)), file=sys.stderr)
        sys.exit(1)
    parser(sys.argv[2], sys.argv[3])


if __name__ == '__main__':
    main()