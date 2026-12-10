@echo off
chcp 65001 >nul
:: ============================================================
:: Author: WangQiang
:: Date:   2026-12-09
:: Desc:   Android diff dispatcher: snapshot a state source before / after a test and compare them
:: Usage:  ad diff <action> <sub-command>. Each action snapshots to /data/<action>_1|2_<tag>.txt:
::           setting   Settings tables (global / system / secure)
::           prop      System properties (getprop)
::           audio     Stream volume / mute state (dumpsys audio)
::         ad diff all ...   Run the same sub-command on every action (ACTION_LIST)
::
:: Sub-commands (shared by every action):
::   start    Snapshot before the test: /data/<action>_1_<tag>.txt, tag = MMDD-HHMMSS
::   stop     Snapshot after the test: /data/<action>_2_<tag>.txt with the same tag
::   simple   Print the diff of the latest same-tag pair on the device, no pull
::   compare  Pull the latest same-tag pair to OUT dir, print the diff,
::            then compare the two snapshots with Beyond Compare (BCompare.exe)
::   cmd      Print the equivalent manual adb commands
:: ============================================================
:: NOTE: Keep this file pure ASCII. Multibyte UTF-8 chars crossing
::       cmd.exe's 512-byte read boundary cause "... is not recognized".
setlocal

:: ad passes "diff setting start", a direct call passes "setting start"
set "action=%~1"
set "subcmd=%~2"
if /i "%action%"=="diff" (
    set "action=%~2"
    set "subcmd=%~3"
)

:: 1. Help check
if /i "%action%"=="-h"     goto :usage
if /i "%action%"=="--help" goto :usage
if /i "%action%"=="help"   goto :usage
if "%action%"==""          goto :usage

:: 2. Dispatch: run one action, or "all" = every action in ACTION_LIST
set "ACTION_LIST=setting prop audio"
set "SUBCMD_LIST=start stop simple compare cmd"
:: Match the action name word by word. "all" is passed through to android_diff.sh, which runs
:: every action of its ACTION_LIST with one shared tag on start
set "ACTION_OK="
for %%a in (%ACTION_LIST% all) do if /i "%action%"=="%%a" set "ACTION_OK=1"
if not defined ACTION_OK (
    echo [ERROR] Unknown argument: [%action%]
    goto :usage
)

call :run_subcmd
exit /b %ERRORLEVEL%

:usage
    echo.
    echo Usage: ad diff [setting^|prop^|audio^|all] [start^|stop^|simple^|compare^|cmd^]
    echo.
    echo Actions:
    echo   setting    Settings tables (global / system / secure, files setting_1^|2_^<tag^>.txt)
    echo   prop       System properties (getprop, files prop_1^|2_^<tag^>.txt)
    echo   audio      Stream volume / mute state (dumpsys audio, files audio_1^|2_^<tag^>.txt)
    echo   all        Run the same sub-command on every action above
    echo.
    echo Sub-commands:
    echo   start      Snapshot before the test: /data/^<action^>_1_^<tag^>.txt (tag = MMDD-HHMMSS)
    echo   stop       Snapshot after the test: /data/^<action^>_2_^<tag^>.txt with the same tag
    echo   simple     Print the diff of the latest same-tag pair on screen, no pull
    echo   compare    Pull the latest same-tag pair to OUT dir, print the diff,
    echo              then open the pair in Beyond Compare
    echo   cmd        Print the equivalent manual adb commands
    echo   help / -h  Show this help
    echo.
    echo Examples:
    echo   ad diff setting start/stop/simple/compare/cmd
    echo   ad diff prop start/stop/simple/compare/cmd
    echo   ad diff audio start/stop/simple/compare/cmd
    echo   ad diff all start/stop/simple/compare/cmd
    echo.
    exit /b 0

:run_subcmd
    :: "<action> <subcmd>", run with action = setting|prop|audio|all (the device-side script handles "all")
    if not "%~1"=="" set "action=%~1"
    set "SH_SCRIPT=%SCRIPT_DIR%android_diff.sh"
    if not exist "%SH_SCRIPT%" (
        echo [ERROR] Shell script not found: %SH_SCRIPT%
        exit /b 1
    )

    :: Match the sub-command word by word. Brackets around the value make invisible characters visible.
    set "SUBCMD_OK="
    for %%s in (%SUBCMD_LIST%) do if /i "%subcmd%"=="%%s" set "SUBCMD_OK=1"
    if not defined SUBCMD_OK (
        echo [ERROR] diff %action% expects one of: %SUBCMD_LIST%, got: [%subcmd%]
        exit /b 1
    )

    if /i "%subcmd%"=="start" (
        echo [INFO] Collecting %action% snapshot to /data/%action%_1_^<tag^>.txt ...
        adb shell "sh -s start %action%" < "%SH_SCRIPT%"
        if errorlevel 1 (
            echo [ERROR] Device-side collection failed.
            exit /b 1
        )
        exit /b 0
    )

    if /i "%subcmd%"=="stop" (
        echo [INFO] Collecting %action% snapshot to /data/%action%_2_^<tag^>.txt ...
        adb shell "sh -s stop %action%" < "%SH_SCRIPT%"
        if errorlevel 1 (
            echo [ERROR] Device-side collection failed.
            exit /b 1
        )
        exit /b 0
    )

    if /i "%subcmd%"=="simple" adb shell "sh -s simple %action%" < "%SH_SCRIPT%"
    if /i "%subcmd%"=="compare" call :pull_pair
    if /i "%subcmd%"=="cmd"     adb shell "sh -s cmd %action%"    < "%SH_SCRIPT%"
    exit /b %ERRORLEVEL%

:pull_pair
    :: Pull the latest same-tag pair of /data/<action>_1|2_<tag>.txt: pick the newest
    :: <action>_2_<tag>.txt whose matching <action>_1_<tag>.txt also exists,
    :: then print the diff summary (device-side "simple") and open Beyond Compare
    :: SNAP_BEFORE / SNAP_AFTER       device paths of the pair
    :: SNAP_BEFORE_LOCAL / *_LOCAL    same files after pull, under MODULE_OUT_DIR
    set "SNAP_BEFORE="
    set "SNAP_AFTER="
    set "PAIR_TAG="
    for /f "delims=" %%f in ('adb shell "ls -t /data/%action%_2_*.txt 2>/dev/null"') do (
        if not defined SNAP_AFTER call :match_pair "%%f"
    )
    if not defined SNAP_AFTER (
        echo [ERROR] No %action% pair with the same tag on device.
        echo         Run 'ad diff %action% start' first, then 'ad diff %action% stop'.
        exit /b 1
    )

    echo [INFO] Pair tag: %PAIR_TAG%
    echo [INFO] Pulling %action% snapshots to: %MODULE_OUT_DIR%

    adb pull "%SNAP_BEFORE%" "%MODULE_OUT_DIR%"
    if errorlevel 1 (
        echo [ERROR] Failed to pull %SNAP_BEFORE%.
        exit /b 1
    )
    adb pull "%SNAP_AFTER%" "%MODULE_OUT_DIR%"
    if errorlevel 1 (
        echo [ERROR] Failed to pull %SNAP_AFTER%.
        exit /b 1
    )

    echo [OK] Saved to %MODULE_OUT_DIR%:
    echo        %SNAP_BEFORE:/data/=%
    echo        %SNAP_AFTER:/data/=%

    :: Diff summary of the latest same-tag pair, printed by the device-side script
    echo.
    echo [INFO] %action% diff summary:
    adb shell "sh -s simple %action%" < "%SH_SCRIPT%"
    if errorlevel 1 echo [WARN] Diff summary failed, see messages above.

    :: Compare the two snapshots with Beyond Compare (BCompare.exe must be in PATH)
    set "BC="
    for /f "delims=" %%b in ('where BCompare.exe 2^>nul') do if not defined BC set "BC=%%b"
    if not defined BC (
        echo [WARN] BCompare.exe not found in PATH, compare skipped. Add its install dir to PATH.
        exit /b 1
    )
    echo [INFO] Opening Beyond Compare ...
    start "" "%BC%" "%MODULE_OUT_DIR%\%SNAP_BEFORE:/data/=%" "%MODULE_OUT_DIR%\%SNAP_AFTER:/data/=%"
    start "" %MODULE_OUT_DIR%
    exit /b 0

:match_pair
    :: %~n1 = <action>_2_<tag> -> drop everything up to and including "_2_" to get the tag
    set "CAND_TAG=%~n1"
    set "CAND_TAG=%CAND_TAG:*_2_=%"
    if not defined CAND_TAG exit /b 1
    adb shell "test -f /data/%action%_1_%CAND_TAG%.txt" >nul 2>&1
    if errorlevel 1 exit /b 1
    set "PAIR_TAG=%CAND_TAG%"
    set "SNAP_AFTER=%~1"
    set "SNAP_BEFORE=/data/%action%_1_%CAND_TAG%.txt"
    exit /b 0
