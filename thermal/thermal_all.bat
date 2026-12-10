@echo off
:: ============================================================
:: Author: WangQiang
:: Date:   2026-08-25
:: Desc:   Thermal management command dispatcher
:: Usage:  therm <command> [options]
:: ============================================================
chcp 65001 >nul
setlocal

set "cmd=%~1"
set "param1=%~2"
set "param2=%~3"
set "param3=%~4"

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
if /i "%cmd%"=="watch"  goto :thermal_watch
if /i "%cmd%"=="tz"     goto :thermal_zone
if /i "%cmd%"=="cat"    goto :thermal_cat
if /i "%cmd%"=="fake"   goto :thermal_fake
if /i "%cmd%"=="wt"     goto :whats_temp
if /i "%cmd%"=="config" goto :thermal_config

echo [ERROR] Unknown command: %cmd%
goto :usage

:usage
echo.
echo Usage: therm [command] [options]
echo.
echo Available commands:
echo   watch [tz/cd/hm/all] [filter] [sec] - Monitor thermal info in loop (default 5s)
echo   tz [watch/dis/en/cat] - Query / Watch / Disable / Restore Thermal Zones
echo   cat [tz/cd/hm/all]   - Show thermal info (read-only)
echo   fake [zone] [temp_c] - Write emul_temp to simulate thermal zone temperature (max 100 C)
echo   fake [cdev] [state] - Write cur_state to simulate cooling device state (max max_state)
echo   fake shell [temp_c] - Write emul_temp to the preset thermal zones
echo   fake status [0-6/reset] - Set / reset Thermal Service override status
echo   wt [start/stop/pull] - WhatsTemp detection, recording and config
echo   config [push/pull]   - Thermal config operations
echo   -h / help            - Show help info
echo.
echo Examples:
echo   therm watch tz ddr 2    (target + filter + interval_sec, last 2 optional)
echo   therm tz
echo   therm tz watch
echo   therm tz dis
echo   therm tz en
echo   therm tz cat
echo   therm cat cd
echo   therm cat all
echo   therm fake ap_ntc 30
echo   therm fake status 3
echo   therm fake status reset
echo   therm wt
echo.
exit /b 0

:thermal_watch
set "SH_SCRIPT=%SCRIPT_DIR%thermal_watch.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Shell script not found: %SH_SCRIPT%
    exit /b 1
)
:: 去掉第一个参数(watch)，其后的目标 / 过滤关键字(可多个) / 刷新周期全部透传给 sh
for /f "tokens=1,*" %%a in ("%*") do set "WATCH_ARGS=%%b"
adb shell "sh -s %WATCH_ARGS%" < "%SH_SCRIPT%"
exit /b %ERRORLEVEL%

:thermal_zone
set "SH_SCRIPT=%SCRIPT_DIR%thermal_zone.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Shell script not found: %SH_SCRIPT%
    exit /b 1
)
adb shell "sh -s %param1% %param2% %param3%" < "%SH_SCRIPT%"
exit /b %ERRORLEVEL%

:thermal_cat
set "SH_SCRIPT=%SCRIPT_DIR%thermal_cat.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Shell script not found: %SH_SCRIPT%
    exit /b 1
)
adb shell "sh -s %param1%" < "%SH_SCRIPT%"
exit /b %ERRORLEVEL%

:thermal_fake
set "SH_SCRIPT=%SCRIPT_DIR%thermal_fake.sh"
if not exist "%SH_SCRIPT%" (
    echo [ERROR] Shell script not found: %SH_SCRIPT%
    exit /b 1
)
adb shell "sh -s %param1% %param2% %param3%" < "%SH_SCRIPT%"
exit /b %ERRORLEVEL%

:thermal_config
call "%SCRIPT_DIR%thermal_config.bat" %*
exit /b %ERRORLEVEL%

:whats_temp
call "%SCRIPT_DIR%thermal_whats_temp.bat" %param1%
exit /b %ERRORLEVEL%
