@echo off
rem Telegraf Restart Script by Julian McConnell
rem Rev 20261229
rem https://julianmcconnell.com

rem This short script is used in conjuntion with the scheduled task hourly restarts of the Telegraf Windows service to trigger new dynamic config pulls from a central InfluxDB server
rem The one argument is the config URL.

setlocal
if "%~1"=="" goto NOURL
set "CONFIG_URL=%~1"

rem Read the token from the registry, because this process may not have been given a new or changed variable yet
for /f "tokens=1,2,*" %%A in ('reg query "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" /v INFLUX_TOKEN 2^>nul') do if /I "%%A"=="INFLUX_TOKEN" set "INFLUX_TOKEN=%%C"

rem Only touch the service if Telegraf can download and load the config, so that it keeps running otherwise.
rem --test collects once and sends nothing. --console stops older Telegraf from acting as a service here.
rem An input that fails to collect doesn't matter: the config was still loaded. Lines that start with ">" are
rem collected metrics, and prove the same when the config sends Telegraf's messages to a log file.
("%~dp0telegraf.exe" --console --config "%CONFIG_URL%" --test 2>&1 && echo CONFIG_OK) | findstr /R /C:"CONFIG_OK" /C:"input plugins recorded" /C:"^> " >nul
if errorlevel 1 goto BADCONFIG

sc query telegraf >nul 2>&1
if errorlevel 1 goto NOSERVICE

rem stop telegraf (this reports an error if it wasn't running, which doesn't matter)
net stop "telegraf"

rem "net stop" can give up while Telegraf is still sending its last metrics, and starting would then fail.
rem So wait up to about a minute for it to stop.
set TRIES=0
:WAITFORSTOP
sc query telegraf | findstr /C:"STOPPED" >nul
if not errorlevel 1 goto START
set /A TRIES+=1
if %TRIES% GEQ 60 goto START
ping -n 2 127.0.0.1 >nul
goto WAITFORSTOP

:START
rem start telegraf
net start "telegraf"
if errorlevel 1 goto NOSTART
rem Look again after 5 seconds, to catch a crash. A config problem doesn't show here: the service then still says it is running.
ping -n 6 127.0.0.1 >nul
sc query telegraf | findstr /C:"RUNNING" >nul
if errorlevel 1 goto NOSTART
exit /b 0

:NOURL
echo Usage: restart_telegraf.cmd "config URL"
exit /b 1

:BADCONFIG
echo ERROR: Telegraf could not download or load the configuration, so it was not restarted.
exit /b 1

:NOSERVICE
echo ERROR: The Telegraf service is not installed.
exit /b 1

:NOSTART
echo ERROR: The Telegraf service did not start.
exit /b 1
