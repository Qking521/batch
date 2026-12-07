@echo off
:: ============================================================
:: Author: WangQiang
:: Date:   2026-08-25
:: Desc:   Power management command dispatcher
:: Usage:  power <command> [args...]
:: ============================================================
chcp 65001 >nul
setlocal

set "cmd=%~1"
set "param1=%~2"
set "param2=%~3"

:: 1. Priority help check
if "%cmd%"==""        goto :usage
if /i "%cmd%"=="-h"   goto :usage
if /i "%cmd%"=="help" goto :usage

:: 2. Initialize environment
call %INIT_BAT% %~dp0

:: 3. Check ADB connection (whitelist skipped automatically)
call "%ADB_CHECK_BAT%" "%cmd%"
if %ERRORLEVEL% neq 0 (
    echo [ERROR] ADB check failed.
    exit /b %ERRORLEVEL%
)

:: 4. Ensure OUT directory exists
if not exist "%MODULE_OUT_DIR%" mkdir "%MODULE_OUT_DIR%"

:: 5. Command dispatcher
if /i "%cmd%"=="standby"   goto :standby
if /i "%cmd%"=="wp"        goto :wallpaper
if /i "%cmd%"=="profile"   goto :power_profile
if /i "%cmd%"=="reset"     goto :reset
if /i "%cmd%"=="wl"        goto :wakelock
if /i "%cmd%"=="cat"       goto :cat
if /i "%cmd%"=="watch"     goto :power_watch
if /i "%cmd%"=="info"      goto :power_info
if /i "%cmd%"=="eet"       goto :eet_test
if /i "%cmd%"=="eet-gen"   goto :eet_gen
if /i "%cmd%"=="spm"       goto :spm
if /i "%cmd%"=="trace"     goto :trace
if /i "%cmd%"=="sql"       goto :sql
if /i "%cmd%"=="push"      goto :power_push
if /i "%cmd%"=="pm2bh"     goto :pm2bh
if /i "%cmd%"=="diff"      goto :power_diff

echo [ERROR] Unknown command: %cmd%
goto :usage

:usage
echo.
echo Usage: power [command] [args...]
echo.
echo Available commands:
echo   standby [apply/restore/archive/cmd] - Power base current settings
echo   wallpaper [color] [action]   - Create / Set / Preview wallpaper
echo   profile                      - Display power profile data
echo   reset                        - Reset battery stats and clear logs
echo   wl [set/unset/dump]    - Manage kernel/framework wake locks
echo   cat [wl/gpio/ws/ps/regu/regulator/clk/irq] - Show wake locks / GPIO / wakeup sources / power supply / regulator / regulator summary / clock / interrupts
echo   watch [bl/all] [sec]         - Monitor power info in loop (default 5s)
echo   info                         - Display device info related to power
echo   eet [policy] [freq]          - EET CPU fixed frequency test
echo   eet-gen                      - Generate manual EET CPU frequency test scripts
echo   spm [data_file]              - Parse MediaTek SPM state data
echo   trace [ui/uix/sh]     - Perfetto trace collection and analysis
echo   sql [tag/statement] [zip]    - Query power info via SQL from bugreport
echo   push [res/scp]               - Push media resources / flash scp image
echo   pm2bh [csv_file]             - Convert PowerMonitor CSV to Battery Historian format
echo   diff stats [start/stop/simple/compare/cmd] - Snapshot and compare subsystem sleep stats (qcom_stats)
echo   diff gpio  [start/stop/simple/compare/cmd] - Snapshot and compare GPIO status (debugfs gpio)
echo   diff wakesources [start/stop/simple/compare/cmd] - Snapshot and compare kernel wakeup sources
echo   diff regulator   [start/stop/simple/compare/cmd] - Snapshot and compare regulator summary
echo   diff clock       [start/stop/simple/compare/cmd] - Snapshot and compare clock tree (clk_summary)
echo   diff all   [start/stop/simple/compare/cmd] - Run the same sub-command on every diff action
echo   -h / help                    - Show help info
echo.
echo Examples:
echo   power standby
echo   power info
echo   power watch bl
echo   power wallpaper black set
echo   power push res
echo   power pm2bh 2025-01-09-19-31-28.csv
echo.
exit /b 0

:standby
    call "%SCRIPT_DIR%power_standby.bat" %param1%
    exit /b %ERRORLEVEL%

:power_info
set "SH_SCRIPT=%SCRIPT_DIR%power_info.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Script not found: %SH_SCRIPT%
    exit /b 1
)
adb shell "sh -s" < "%SH_SCRIPT%"
exit /b %ERRORLEVEL%

:wallpaper
call "%SCRIPT_DIR%power_wallpaper.bat" %param1% %param2%
exit /b %ERRORLEVEL%

:power_profile
adb shell dumpsys batterystats --power-profile
exit /b %ERRORLEVEL%

:reset
adb root
adb shell "logcat -b all -c; dmesg -C"
adb shell dumpsys batterystats --reset
adb shell dumpsys batterystats --enable full-wake-history
adb shell dumpsys alarm --reset >nul
adb shell dumpsys alarm log on >nul
adb shell "dumpsys usagestats --reset" >nul
adb shell "rm -f /data/anr/*" >nul
adb shell "rm -rf /data/tombstones/*" >nul
adb shell "rm -rf /data/system/dropbox/*" >nul
echo [OK] Battery stats reset and logs cleared.
exit /b 0

:wakelock
set "SH_SCRIPT=%SCRIPT_DIR%power_wakelock.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Script not found: %SH_SCRIPT%
    exit /b 1
)
adb shell "sh -s %param1%" < "%SH_SCRIPT%"
exit /b %ERRORLEVEL%

:cat
set "SH_SCRIPT=%SCRIPT_DIR%power_cat.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Script not found: %SH_SCRIPT%
    exit /b 1
)
:: 规范化 help 参数：-h/--help 以 - 开头会被 sh 当作自身选项吞掉，统一映射为 help
set "CAT_ACTION=%param1%"
if /i "%CAT_ACTION%"=="-h"     set "CAT_ACTION=help"
if /i "%CAT_ACTION%"=="--help" set "CAT_ACTION=help"

:: ws / clk 落盘为 CSV，irq 解析为 xlsx 到 out 目录并自动打开，其余直显
if /i "%CAT_ACTION%"=="ws" (
    adb shell "sh -s ws" < "%SH_SCRIPT%" > "%MODULE_OUT_DIR%\wakeup_sources_%FORMAT_TIME%.csv"
    echo [OK] wakeup sources saved: %MODULE_OUT_DIR%\wakeup_sources_%FORMAT_TIME%.csv
    start "" "%MODULE_OUT_DIR%\wakeup_sources_%FORMAT_TIME%.csv"
) else if /i "%CAT_ACTION%"=="clk" (
    adb shell "sh -s clk" < "%SH_SCRIPT%" > "%MODULE_OUT_DIR%\clk_summary_%FORMAT_TIME%.txt"
    python "%SCRIPT_DIR%power_cat_parse.py" clk "%MODULE_OUT_DIR%\clk_summary_%FORMAT_TIME%.txt" "%MODULE_OUT_DIR%\clk_summary_%FORMAT_TIME%.xlsx"
    echo [OK] clock summary saved: %MODULE_OUT_DIR%\clk_summary_%FORMAT_TIME%.xlsx
    start "" "%MODULE_OUT_DIR%\clk_summary_%FORMAT_TIME%.xlsx"
) else if /i "%CAT_ACTION%"=="irq" (
    adb shell cat /proc/interrupts > "%MODULE_OUT_DIR%\interrupts_%FORMAT_TIME%.txt"
    python "%SCRIPT_DIR%power_cat_parse.py" irq "%MODULE_OUT_DIR%\interrupts_%FORMAT_TIME%.txt" "%MODULE_OUT_DIR%\interrupts_%FORMAT_TIME%.xlsx"
    echo [OK] interrupts saved: %MODULE_OUT_DIR%\interrupts_%FORMAT_TIME%.xlsx
    start "" "%MODULE_OUT_DIR%\interrupts_%FORMAT_TIME%.xlsx"
) else if /i "%CAT_ACTION%"=="gpio" (
    adb shell "sh -s gpio" < "%SH_SCRIPT%" > "%MODULE_OUT_DIR%\gpio_%FORMAT_TIME%.txt"
    python "%SCRIPT_DIR%power_cat_parse.py" gpio "%MODULE_OUT_DIR%\gpio_%FORMAT_TIME%.txt" "%MODULE_OUT_DIR%\gpio_%FORMAT_TIME%.xlsx"
    echo [OK] gpio saved: %MODULE_OUT_DIR%\gpio_%FORMAT_TIME%.xlsx
    start "" "%MODULE_OUT_DIR%\gpio_%FORMAT_TIME%.xlsx"
) else if /i "%CAT_ACTION%"=="regulator" (
    adb shell "sh -s regulator" < "%SH_SCRIPT%"
    adb shell "mount -t debugfs debugfs /sys/kernel/debug" >nul 2>&1
    adb shell cat /sys/kernel/debug/regulator/regulator_summary > "%MODULE_OUT_DIR%\regulator_summary_%FORMAT_TIME%.txt"
    python "%SCRIPT_DIR%power_cat_parse.py" regulator "%MODULE_OUT_DIR%\regulator_summary_%FORMAT_TIME%.txt" "%MODULE_OUT_DIR%\regulator_summary_%FORMAT_TIME%.xlsx"
    echo [OK] regulator summary saved: %MODULE_OUT_DIR%\regulator_summary_%FORMAT_TIME%.xlsx
    start "" "%MODULE_OUT_DIR%\regulator_summary_%FORMAT_TIME%.xlsx"
) else (
    adb shell "sh -s %CAT_ACTION%" < "%SH_SCRIPT%"
)
exit /b %ERRORLEVEL%


:power_watch
set "SH_SCRIPT=%SCRIPT_DIR%power_watch.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Script not found: %SH_SCRIPT%
    exit /b 1
)
adb shell "sh -s %param1% %param2%" < "%SH_SCRIPT%"
exit /b %ERRORLEVEL%

:eet_test
set "SH_SCRIPT=%SCRIPT_DIR%power_eet.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Script not found: %SH_SCRIPT%
    exit /b 1
)
::param1传policy的值，param2传policy的频点值
adb shell "sh -s %param1% %param2%" < "%SH_SCRIPT%"
exit /b %ERRORLEVEL%

:eet_gen
python "%SCRIPT_DIR%power_eet_gen.py"
exit /b %ERRORLEVEL%

:spm
for /f "delims= " %%a in ('adb shell getprop ro.product.board 2^>nul') do set "model=%%a"
set "SPM_CONFIG=%SCRIPT_DIR%power_spm_config\%model%_spm_config.xlsx"
if not exist "%SPM_CONFIG%" (
    echo [ERROR] SPM config file not found: %SPM_CONFIG%
    exit /b 1
)
if "%param1%"=="" (
    echo [ERROR] Please specify data file path.
    exit /b 1
)
python "%SCRIPT_DIR%power_spm.py" "%SPM_CONFIG%" "%param1%" "%model%"
exit /b %ERRORLEVEL%

:trace
for /f "tokens=1* delims= " %%a in ("%*") do (
    call "%SCRIPT_DIR%power_traces.bat" %%b
)
exit /b %ERRORLEVEL%

:sql
call "%SCRIPT_DIR%power_sql.bat" %*
exit /b %ERRORLEVEL%

:power_push
    call "%SCRIPT_DIR%power_push.bat" %*
    exit /b %ERRORLEVEL%

:pm2bh
    call "%SCRIPT_DIR%power_pm2bh.bat" %*
    exit /b %ERRORLEVEL%

:power_diff
    call "%SCRIPT_DIR%power_diff.bat" %*
    exit /b %ERRORLEVEL%

