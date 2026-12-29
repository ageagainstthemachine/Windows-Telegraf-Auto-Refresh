@echo off
rem Telegraf Dynamic Config Windows Uninstaller
rem Rev 20261229
rem https://julianmcconnell.com

rem This uninstallation command file is used to remove the Windows Telegraf installation located in C:\Program Files\Telegraf\
rem It only deletes the files the installer put there, wherever it is started from.

rem Credit for auto-elevation goes to: https://gist.github.com/Flayed/cafed37bbdc4fb82081d98d87721fd1b#file-launchasadmin-cmd

setlocal
set "TELEGRAF_DIR=C:\Program Files\Telegraf"

rem This section attempts to elevate if not elevated already
:-------------------------------------
REM  --> Check for permissions
    IF "%PROCESSOR_ARCHITECTURE%" EQU "amd64" (
>nul 2>&1 "%SYSTEMROOT%\SysWOW64\cacls.exe" "%SYSTEMROOT%\SysWOW64\config\system"
) ELSE (
>nul 2>&1 "%SYSTEMROOT%\system32\cacls.exe" "%SYSTEMROOT%\system32\config\system"
)

REM --> If error flag set, we do not have admin
if '%errorlevel%' NEQ '0' (
    echo Requesting administrative privileges...
    goto UACPrompt
) else ( goto gotAdmin )

:UACPrompt
    echo Set UAC = CreateObject^("Shell.Application"^) > "%temp%\getadmin.vbs"
    rem The extra quotes keep a path with spaces, ampersands or parentheses in one piece
    echo UAC.ShellExecute "cmd.exe", "/c """"%~s0""""", "", "runas", 1 >> "%temp%\getadmin.vbs"

    "%temp%\getadmin.vbs"
    del "%temp%\getadmin.vbs"
    exit /B

:gotAdmin
:--------------------------------------
rem Continue after we have admin privileges...
set "FAILED="

rem Never touch a Telegraf that was installed in another way. Ours runs from our folder, and only our installer
rem puts restart_telegraf.cmd there.
sc query telegraf >nul 2>&1
if errorlevel 1 goto CHECKFILES
reg query "HKLM\SYSTEM\CurrentControlSet\Services\telegraf" /v ImagePath 2>nul | findstr /I /L /C:"%TELEGRAF_DIR%\telegraf.exe" >nul
if errorlevel 1 goto FOREIGN
if not exist "%TELEGRAF_DIR%\restart_telegraf.cmd" goto FOREIGN
:CHECKFILES
if exist "%TELEGRAF_DIR%\telegraf.exe" if not exist "%TELEGRAF_DIR%\restart_telegraf.cmd" goto FOREIGN

rem The token variable may belong to another program if there is no trace of our installation
set "INSTALLED="
if exist "%TELEGRAF_DIR%\restart_telegraf.cmd" set "INSTALLED=1"
schtasks /QUERY /TN "Misc\Restart_Telegraf" >nul 2>&1 && set "INSTALLED=1"

rem The task goes first, so that it can't start the service again while it is being removed
echo Deleting the scheduled task...
schtasks /QUERY /TN "Misc\Restart_Telegraf" >nul 2>&1 && (
    schtasks /END /TN "Misc\Restart_Telegraf" >nul 2>&1
    schtasks /DELETE /F /TN "Misc\Restart_Telegraf" >nul || set "FAILED=1"
)

echo Stopping and uninstalling the Telegraf Windows service...
sc query telegraf >nul 2>&1
if errorlevel 1 goto NOSERVICE
net stop telegraf
if exist "%TELEGRAF_DIR%\telegraf.exe" "%TELEGRAF_DIR%\telegraf.exe" --service uninstall
rem telegraf.exe may be missing or may have failed, so remove what is left directly
sc query telegraf >nul 2>&1 && sc delete telegraf
sc query telegraf >nul 2>&1 && set "FAILED=1"
:NOSERVICE

if not defined INSTALLED goto NOTOKEN
echo Removing the Token environment variable...
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" /V INFLUX_TOKEN >nul 2>&1 && (
    reg delete "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" /F /V INFLUX_TOKEN >nul || set "FAILED=1"
)
:NOTOKEN

echo Removing the installed files...
rem telegraf.exe can stay locked for a moment after the service stops
set TRIES=0
:DELETEBINARY
if exist "%TELEGRAF_DIR%\telegraf.exe" del /F /Q "%TELEGRAF_DIR%\telegraf.exe" >nul 2>&1
if not exist "%TELEGRAF_DIR%\telegraf.exe" goto BINARYGONE
set /A TRIES+=1
if %TRIES% GEQ 30 goto FAIL
ping -n 2 127.0.0.1 >nul
goto DELETEBINARY
:BINARYGONE
if exist "%TELEGRAF_DIR%\restart_telegraf.cmd" del /F /Q "%TELEGRAF_DIR%\restart_telegraf.cmd"
if exist "%TELEGRAF_DIR%\restart_telegraf.cmd" set "FAILED=1"
rem On failure the installed uninstaller is kept, so that it can be run again
if defined FAILED goto FAIL

rem This may be the file that is running. "(goto) 2>nul" ends the batch file, and the rest of this block,
rem which is already in memory, still runs. That keeps the exit code correct after the file is gone.
rem rd without /S only removes a folder that is empty.
(goto) 2>nul & (
    cd /D "%SystemRoot%"
    if exist "%TELEGRAF_DIR%\uninstall_telegraf.cmd" del /F /Q "%TELEGRAF_DIR%\uninstall_telegraf.cmd"
    rd "%TELEGRAF_DIR%" >nul 2>&1
    if exist "%TELEGRAF_DIR%\" echo Note: %TELEGRAF_DIR% was kept because it still contains other files, or is open somewhere.
    echo Complete!
    pause
    cmd /c exit 0
)

:FOREIGN
echo ERROR: This computer has a Telegraf that these scripts did not install. Nothing was changed.
pause
exit /b 1

:FAIL
echo ERROR: Telegraf was not completely removed. Restart the computer and run the uninstaller again.
pause
exit /b 1
