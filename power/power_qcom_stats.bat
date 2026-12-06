@echo off
chcp 65001 >nul
:: ============================================================
:: Author: WangQiang
:: Date:   2026-12-02
:: Desc:   Subsystem sleep stats collector (qcom_stats)
:: Usage:  power ss [first|second|diff|qdiff|cmd]
::         first   Reset batterystats, mount debugfs, enable resume irq
::                 and clk debug_suspend, then dump qcom_stats to /data/qcom_stats_1_<time>.txt
::         second  Only dump qcom_stats to /data/qcom_stats_2_<time>.txt
::         diff    Pull latest qcom_stats_1/2_<time>.txt, dmesg, logcat to OUT dir,
::                 print sleep summary table (power_qcom_stats_diff.sh), then compare the
::                 two snapshots with Beyond Compare (BCompare.exe)
::         qdiff   Same as diff but do not open Beyond Compare
::         cmd     Print the equivalent manual adb commands (no device access)
:: ============================================================
:: NOTE: Keep this file pure ASCII. Multibyte UTF-8 chars crossing
::       cmd.exe's 512-byte read boundary cause "... is not recognized".
setlocal

set "action=%~2"

:: 1. Help check (-h starts with '-' and would be swallowed by sh, handle it here)
if /i "%action%"=="-h"     goto :usage
if /i "%action%"=="--help" goto :usage
if /i "%action%"=="help"   goto :usage
if "%action%"==""          goto :usage

:: 2. Dispatch
if /i "%action%"=="first"  goto :snapshot
if /i "%action%"=="second" goto :snapshot
if /i "%action%"=="diff"   goto :diff
if /i "%action%"=="qdiff"  goto :diff
if /i "%action%"=="cmd"    goto :manual

echo [ERROR] Unknown argument: %action%
goto :usage

:usage
    echo.
    echo Usage: power ss [first^|second^|diff^|qdiff^|cmd]
    echo.
    echo Arguments:
    echo   first   Reset batterystats, mount debugfs, enable debug switches, dump to /data/qcom_stats_1_^<time^>.txt
    echo   second  Only dump qcom_stats to /data/qcom_stats_2_^<time^>.txt (batterystats kept)
    echo   diff    Pull latest qcom_stats_1/2_*.txt, dmesg, logcat to power OUT dir, print sleep summary, compare with Beyond Compare
    echo   qdiff   Quick diff: same as diff but do not open Beyond Compare
    echo   cmd     Print the equivalent manual adb commands (no device access)
    echo   help / -h  Show this help
    echo.
    echo Examples:
    echo   power ss first
    echo   power ss second
    echo   power ss diff
    echo   power ss qdiff
    echo   power ss cmd
    echo.
    exit /b 0

:manual
    echo.
    echo Step 1 - reset stats, enable debug, snapshot before test
    echo adb root
    echo adb shell dumpsys batterystats --reset
    echo adb shell "mount -t debugfs none /sys/kernel/debug"
    echo adb shell setprop persist.dbg.keep_debugfs_mounted true
    echo adb shell "echo 1 > /sys/module/msm_show_resume_irq/parameters/debug_mask"
    echo adb shell "echo 1 > /sys/kernel/debug/clk/debug_suspend"
    echo adb shell "grep '' /sys/kernel/debug/qcom_stats/* > /data/qcom_stats_1.txt"
    echo.
    echo Step 2 - run USB test, then snapshot after test
    echo adb shell "grep '' /sys/kernel/debug/qcom_stats/* > /data/qcom_stats_2.txt"
    echo.
    echo Step 3 - pull the four files to local
    echo adb pull /data/qcom_stats_1.txt
    echo adb pull /data/qcom_stats_2.txt
    echo adb shell dmesg ^> dmesg.txt
    echo adb shell logcat -d ^> logcat.txt
    echo.
    exit /b 0

:snapshot
    set "SH_SCRIPT=%SCRIPT_DIR%power_qcom_stats.sh"
    if not exist "%SH_SCRIPT%" (
        echo [ERROR] Shell script not found: %SH_SCRIPT%
        exit /b 1
    )

    set "IDX=2"
    if /i "%action%"=="first" set "IDX=1"
    echo [INFO] Collecting subsystem sleep stats to /data/qcom_stats_%IDX%_^<time^>.txt ...
    adb shell "sh -s %action%" < "%SH_SCRIPT%"
    if %ERRORLEVEL% neq 0 (
        echo [ERROR] Device-side collection failed. Make sure 'adb root' is done and it is a Qualcomm platform.
        exit /b 1
    )
    exit /b 0

:diff
    adb root
    adb wait-for-device

    :: Locate the latest time-stamped snapshot of each round (ls -t = newest first)
    set "R1="
    for /f "delims=" %%f in ('adb shell "ls -t /data/qcom_stats_1_*.txt 2>/dev/null"') do if not defined R1 set "R1=%%f"
    if not defined R1 (
        echo [ERROR] No qcom_stats_1_*.txt on device. Run 'power ss first' first.
        exit /b 1
    )
    set "R2="
    for /f "delims=" %%f in ('adb shell "ls -t /data/qcom_stats_2_*.txt 2>/dev/null"') do if not defined R2 set "R2=%%f"
    if not defined R2 (
        echo [ERROR] No qcom_stats_2_*.txt on device. Run 'power ss second' first.
        exit /b 1
    )

    echo [INFO] Pulling sleep stats and logs to: %MODULE_OUT_DIR%

    :: File names already carry the snapshot time, pull as-is
    adb pull "%R1%" "%MODULE_OUT_DIR%"
    if %ERRORLEVEL% neq 0 (
        echo [ERROR] Failed to pull %R1%.
        exit /b 1
    )
    adb pull "%R2%" "%MODULE_OUT_DIR%"
    if %ERRORLEVEL% neq 0 (
        echo [ERROR] Failed to pull %R2%.
        exit /b 1
    )

    set "STATS1=%MODULE_OUT_DIR%\%R1:/data/=%"
    set "STATS2=%MODULE_OUT_DIR%\%R2:/data/=%"

    adb shell dmesg > "%MODULE_OUT_DIR%\dmesg_%FORMAT_TIME%.txt"
    adb shell logcat -d > "%MODULE_OUT_DIR%\logcat_%FORMAT_TIME%.txt"

    echo [OK] Saved to %MODULE_OUT_DIR%:
    echo        %R1:/data/=%
    echo        %R2:/data/=%
    echo        dmesg_%FORMAT_TIME%.txt
    echo        logcat_%FORMAT_TIME%.txt
    goto :summary

:summary
    :: Sleep summary of the two snapshots (power_qcom_stats_diff.sh runs on device via stdin, needs awk)
    set "DIFF_SH=%SCRIPT_DIR%power_qcom_stats_diff.sh"
    echo.
    echo [INFO] Sleep stats summary:
    if exist "%DIFF_SH%" (
        adb shell "sh -s %R1% %R2%" < "%DIFF_SH%"
        if errorlevel 1 echo [WARN] Sleep summary failed, see messages above.
    ) else (
        echo [WARN] Shell script not found: %DIFF_SH%, sleep summary skipped.
    )
    if /i "%action%"=="qdiff" exit /b 0

    :: 4. Compare the two snapshots with Beyond Compare (BCompare.exe must be in PATH)
    set "BC="
    for /f "delims=" %%b in ('where BCompare.exe 2^>nul') do if not defined BC set "BC=%%b"
    echo %BC%
    if not defined BC (
        echo [WARN] BCompare.exe not found in PATH, compare skipped. Add its install dir to PATH.
        exit /b 1
    )
    echo [INFO] Opening Beyond Compare ...
    start "" "%BC%" "%STATS1%" "%STATS2%"
    start "" %MODULE_OUT_DIR%
    exit /b 0
