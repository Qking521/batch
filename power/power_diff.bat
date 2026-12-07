@echo off
chcp 65001 >nul
:: ============================================================
:: Author: WangQiang
:: Date:   2026-12-02
:: Desc:   Power diff dispatcher: snapshot a node before / after a test and compare them
:: Usage:  power diff stats start    Reset batterystats, mount debugfs, enable resume irq
::                 and clk debug_suspend, then dump qcom_stats to /data/qcom_stats_1_<tag>.txt
::         power diff stats stop     Dump qcom_stats to /data/qcom_stats_2_<tag>.txt with the same tag,
::                 pull the pair and dmesg, logcat to OUT dir, print sleep summary table,
::                 then compare the two snapshots with Beyond Compare (BCompare.exe)
::         power diff gpio ...       Same flow for /sys/kernel/debug/gpio, dumped to /data/gpio_1|2_<tag>.txt;
::                 simple prints the GPIOs whose direction / level / label changed
::         power diff all ...        Run the same sub-command on every action (ACTION_LIST)
::
:: Sub-commands (shared by every action):
::   start    Snapshot before the test: /data/<prefix>_1_<tag>.txt, tag = MMDD-HHMMSS
::   stop     Snapshot after the test: /data/<prefix>_2_<tag>.txt with the same tag
::   simple   Print the diff of the latest same-tag pair on the device, no pull
::   compare  Pull the latest same-tag pair and dmesg, logcat to OUT dir, print the diff,
::            then compare the two snapshots with Beyond Compare (BCompare.exe)
::   cmd      Print the equivalent manual adb commands
:: ============================================================
:: NOTE: Keep this file pure ASCII. Multibyte UTF-8 chars crossing
::       cmd.exe's 512-byte read boundary cause "... is not recognized".
::       A new action only needs: its name in ACTION_LIST, two "set" lines in run_action
::       (device-side script and snapshot file prefix), and a device-side script supporting
::       start|stop|simple|compare|cmd. run_subcmd / pull_pair / match_pair are shared.
setlocal

:: power_all passes "diff stats start", a direct call passes "stats start"
set "action=%~1"
set "subcmd=%~2"
if /i "%action%"=="diff" (
    set "action=%~2"
    set "subcmd=%~3"
)

:: 1. Help check (-h starts with '-' and would be swallowed by sh, handle it here)
if /i "%action%"=="-h"     goto :usage
if /i "%action%"=="--help" goto :usage
if /i "%action%"=="help"   goto :usage
if "%action%"==""          goto :usage

:: 2. Dispatch: run one action, or "all" = every action in ACTION_LIST
set "ACTION_LIST=stats gpio"
set "SUBCMD_LIST=start stop simple compare cmd"
echo %ACTION_LIST% | find /i " %action% " >nul
if errorlevel 1 (
    echo [ERROR] Unknown argument: %action%
    goto :usage
)
if /i "%action%"=="all" goto :all

call :run_action "%action%"
exit /b %ERRORLEVEL%

:all
    set "ANY_FAIL="
    for %%a in (%ACTION_LIST%) do (
        call :run_action %%a
        if errorlevel 1 set "ANY_FAIL=1"
    )
    if defined ANY_FAIL exit /b 1
    exit /b 0

:run_action
    :: Map an action to its device-side script and snapshot file prefix, then run the sub-command
    if /i "%~1"=="stats" set "SH_SCRIPT=%SCRIPT_DIR%power_qcom_stats.sh"
    if /i "%~1"=="stats" set "PAIR_PREFIX=qcom_stats"
    if /i "%~1"=="gpio"  set "SH_SCRIPT=%SCRIPT_DIR%power_gpio_stats.sh"
    if /i "%~1"=="gpio"  set "PAIR_PREFIX=gpio"
    set "action=%~1"
    goto :run_subcmd

:usage
    echo.
    echo Usage: power diff [stats^|gpio^|all] [start^|stop^|simple^|compare^|cmd^]
    echo.
    echo Actions:
    echo   stats        Subsystem sleep stats (/sys/kernel/debug/qcom_stats, files qcom_stats_1^|2_^<tag^>.txt)
    echo                start also resets batterystats and enables the resume irq / clk debug switches
    echo   gpio         GPIO status (/sys/kernel/debug/gpio, files gpio_1^|2_^<tag^>.txt)
    echo   all          Run the same sub-command on every action above
    echo.
    echo Sub-commands:
    echo   start        Snapshot before the test: /data/^<prefix^>_1_^<tag^>.txt (tag = MMDD-HHMMSS)
    echo   stop         Snapshot after the test: /data/^<prefix^>_2_^<tag^>.txt with the same tag
    echo   simple       Print the diff of the latest same-tag pair on screen, no pull
    echo   compare      Pull the latest same-tag pair and dmesg, logcat to OUT dir, print the diff,
    echo                then open the pair in Beyond Compare
    echo   cmd          Print the equivalent manual adb commands
    echo   help / -h    Show this help
    echo.
    echo Examples:
    echo   power diff stats start/stop/simple/compare/cmd
    echo   power diff gpio start/stop/simple/compare/cmd
    echo   power diff all start/stop/simple/compare/cmd
    echo.
    exit /b 0

:run_subcmd
    :: Shared runner for "<action> start|stop|simple|compare|cmd"; run_action sets SH_SCRIPT and PAIR_PREFIX
    if not exist "%SH_SCRIPT%" (
        echo [ERROR] Shell script not found: %SH_SCRIPT%
        exit /b 1
    )

    echo %SUBCMD_LIST% | find /i " %subcmd% " >nul
    if errorlevel 1 (
        echo [ERROR] diff %action% expects %SUBCMD_LIST%, got: %subcmd%
        exit /b 1
    )

    if /i "%subcmd%"=="start" (
        echo [INFO] Collecting %action% snapshot to /data/%PAIR_PREFIX%_1_^<tag^>.txt ...
        adb shell "sh -s start" < "%SH_SCRIPT%"
        if errorlevel 1 (
            echo [ERROR] Device-side collection failed. Make sure 'adb root' is done and the device supports this node.
            exit /b 1
        )
    )

    if /i "%subcmd%"=="stop" (
        echo [INFO] Collecting %action% snapshot to /data/%PAIR_PREFIX%_2_^<tag^>.txt ...
        adb shell "sh -s stop" < "%SH_SCRIPT%"
        if errorlevel 1 (
            echo [ERROR] Device-side collection failed. Make sure 'adb root' is done and the device supports this node.
            exit /b 1
        )
    )

    if /i "%subcmd%"=="simple"  adb shell "sh -s simple" < "%SH_SCRIPT%"
    if /i "%subcmd%"=="compare" call :pull_pair
    if /i "%subcmd%"=="cmd"     adb shell "sh -s cmd"    < "%SH_SCRIPT%"
    exit /b %ERRORLEVEL%

:pull_pair
    :: Pull the latest same-tag pair of /data/<PAIR_PREFIX>_1|2_<tag>.txt: pick the newest
    :: <PAIR_PREFIX>_2_<tag>.txt whose matching <PAIR_PREFIX>_1_<tag>.txt also exists,
    :: then print the diff summary (device-side "simple") and open Beyond Compare
    :: SNAP_BEFORE / SNAP_AFTER       device paths of the pair (/data/<PAIR_PREFIX>_1|2_<tag>.txt)
    :: SNAP_BEFORE_LOCAL / *_LOCAL    same files after pull, under MODULE_OUT_DIR
    adb root
    adb wait-for-device

    set "SNAP_BEFORE="
    set "SNAP_AFTER="
    set "PAIR_TAG="
    for /f "delims=" %%f in ('adb shell "ls -t /data/%PAIR_PREFIX%_2_*.txt 2>/dev/null"') do (
        if not defined SNAP_AFTER call :match_pair "%%f"
    )
    if not defined SNAP_AFTER (
        echo [ERROR] No %PAIR_PREFIX% pair with the same tag on device.
        echo         Run 'power diff %action% start' first, then 'power diff %action% stop'.
        exit /b 1
    )

    echo [INFO] Pair tag: %PAIR_TAG%
    echo [INFO] Pulling %PAIR_PREFIX% snapshots and logs to: %MODULE_OUT_DIR%

    adb pull "%SNAP_BEFORE%" "%MODULE_OUT_DIR%"
    if %ERRORLEVEL% neq 0 (
        echo [ERROR] Failed to pull %SNAP_BEFORE%.
        exit /b 1
    )
    adb pull "%SNAP_AFTER%" "%MODULE_OUT_DIR%"
    if %ERRORLEVEL% neq 0 (
        echo [ERROR] Failed to pull %SNAP_AFTER%.
        exit /b 1
    )

    set "SNAP_BEFORE_LOCAL=%MODULE_OUT_DIR%\%SNAP_BEFORE:/data/=%"
    set "SNAP_AFTER_LOCAL=%MODULE_OUT_DIR%\%SNAP_AFTER:/data/=%"

    adb shell dmesg > "%MODULE_OUT_DIR%\dmesg_%FORMAT_TIME%.txt"
    adb shell logcat -d > "%MODULE_OUT_DIR%\logcat_%FORMAT_TIME%.txt"

    echo [OK] Saved to %MODULE_OUT_DIR%:
    echo        %SNAP_BEFORE:/data/=%
    echo        %SNAP_AFTER:/data/=%
    echo        dmesg_%FORMAT_TIME%.txt
    echo        logcat_%FORMAT_TIME%.txt

    :: Diff summary of the latest same-tag pair, printed by the device-side script
    echo.
    echo [INFO] %action% diff summary:
    adb shell "sh -s simple" < "%SH_SCRIPT%"
    if errorlevel 1 echo [WARN] Diff summary failed, see messages above.

    :: Compare the two snapshots with Beyond Compare (BCompare.exe must be in PATH)
    set "BC="
    for /f "delims=" %%b in ('where BCompare.exe 2^>nul') do if not defined BC set "BC=%%b"
    if not defined BC (
        echo [WARN] BCompare.exe not found in PATH, compare skipped. Add its install dir to PATH.
        exit /b 1
    )
    echo [INFO] Opening Beyond Compare ...
    start "" "%BC%" "%SNAP_BEFORE_LOCAL%" "%SNAP_AFTER_LOCAL%"
    start "" %MODULE_OUT_DIR%
    exit /b 0

:match_pair
    :: %~n1 = <PAIR_PREFIX>_2_<tag> -> drop everything up to and including "_2_" to get the tag
    set "CAND_TAG=%~n1"
    set "CAND_TAG=%CAND_TAG:*_2_=%"
    if not defined CAND_TAG exit /b 1
    adb shell "test -f /data/%PAIR_PREFIX%_1_%CAND_TAG%.txt" >nul 2>&1
    if errorlevel 1 exit /b 1
    set "PAIR_TAG=%CAND_TAG%"
    set "SNAP_AFTER=%~1"
    set "SNAP_BEFORE=/data/%PAIR_PREFIX%_1_%CAND_TAG%.txt"
    exit /b 0
