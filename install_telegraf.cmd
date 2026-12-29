@echo off
rem Telegraf Dynamic Config Windows Installer Command File by Julian McConnell
rem Rev 20261229
rem https://julianmcconnell.com

rem This Telegraf installation command file uses the configuration stored in InfluxDB with API endpoint and Token

rem IMPORTANT: TELEGRAF BINARY (TELEGRAF.EXE), VERSION 1.27.x OR OLDER, IS REQUIRED! PLACE IT IN THE SAME DIRECTORY AS THE REST OF THESE FILES!

rem Please note this file must be run from a local drive, not a UNC path or network drive.

rem Credit for auto-elevation goes to: https://gist.github.com/Flayed/cafed37bbdc4fb82081d98d87721fd1b#file-launchasadmin-cmd
rem Credit for checking if the script is being run from a UNC path or network drive goes to: https://stackoverflow.com/questions/57703876/windows-10-how-can-i-determine-whether-a-batch-file-is-being-run-from-network-m

setlocal

rem ============ SET THESE TWO VALUES BEFORE RUNNING. NOTHING ELSE NEEDS EDITING. ============
set "INFLUX_TOKEN=TOKEN_VALUE_HERE_BETWEEN_DOUBLE_QUOTES"
set "CONFIG_URL=http://endpoint-fqdn-or-ip-address-here:8086/api/v2/telegrafs/012345678abcdef"
rem ===========================================================================================

set "TELEGRAF_DIR=C:\Program Files\Telegraf"

rem First, check if this is running from a UNC path (network share) or mapped network drive
if "%~d0" == "\\" (
    echo Batch file was started from a UNC path - "%~dp0". Please move to a local directory! This script will now exit.
    goto STOPPED
)
%SystemRoot%\System32\net.exe use | %SystemRoot%\System32\findstr.exe /I /L /C:" %~d0 " >nul
if not errorlevel 1 (
    echo Batch file was started from network drive %~d0. Please move to a local directory! This script will now exit.
    goto STOPPED
)
echo Running batch file from local drive %~d0. Continuing...

rem Refuse the example values before anything on the computer changes.
rem Only parts of the examples are compared, so that "replace all" in an editor can't defeat this.
if not defined INFLUX_TOKEN goto NOTOKEN
if "%INFLUX_TOKEN:~0,16%"=="TOKEN_VALUE_HERE" goto NOTOKEN
if not defined CONFIG_URL goto NOURL
if not "%CONFIG_URL:endpoint-fqdn-or-ip-address-here=%"=="%CONFIG_URL%" goto NOURL
if not "%CONFIG_URL:012345678abcdef=%"=="%CONFIG_URL%" goto NOURL

rem The scheduled task's command can be at most 261 characters, which leaves this much for the URL
if not "%CONFIG_URL:~210,1%"=="" goto LONGURL

rem Here we make sure the files are present (this only checks the names, not a hash or anything more definitive)
if not exist "%~dp0telegraf.exe" goto NOBINARY
if not exist "%~dp0restart_telegraf.cmd" goto NOFILES
if not exist "%~dp0uninstall_telegraf.cmd" goto NOFILES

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
    pushd "%CD%"
    CD /D "%~dp0"
:--------------------------------------
rem Continue after we have admin privileges...

rem An existing service would make the install fail halfway, so check before changing anything
sc query telegraf >nul 2>&1
if not errorlevel 1 goto EXISTS
rem Only this installer puts restart_telegraf.cmd there, so without it, telegraf.exe belongs to someone else
if exist "%TELEGRAF_DIR%\telegraf.exe" if not exist "%TELEGRAF_DIR%\restart_telegraf.cmd" goto FOREIGN

rem A wrong URL or token would otherwise only show up later, as a service that sends nothing.
rem --test collects once and sends nothing. --console stops older Telegraf from acting as a service here.
rem An input that fails to collect doesn't matter: the config was still loaded. Lines that start with ">" are
rem collected metrics, and prove the same when the config sends Telegraf's messages to a log file.
echo Checking that Telegraf can download and load the configuration...
set "CHECK_LOG=%TEMP%\telegraf_install_check_%RANDOM%.log"
"%~dp0telegraf.exe" --console --config "%CONFIG_URL%" --test >"%CHECK_LOG%" 2>&1 && goto CONFIGOK
findstr /R /C:"input plugins recorded" /C:"^> " "%CHECK_LOG%" >nul
if not errorlevel 1 goto CONFIGOK
findstr /C:"E!" "%CHECK_LOG%"
del "%CHECK_LOG%"
goto BADCONFIG
:CONFIGOK
del "%CHECK_LOG%"

rem Now we create the directory C:\Program Files\Telegraf\
echo Creating Telegraf Program Files Directory...
set "STEP=creating the Telegraf directory"
if not exist "%TELEGRAF_DIR%\" md "%TELEGRAF_DIR%"
if not exist "%TELEGRAF_DIR%\" goto FAIL

rem Next we copy files to directory
echo Copying Files To Telegraf Program Files Directory...
set "STEP=copying files"
rem restart_telegraf.cmd goes first, because the uninstaller recognizes this installation by it
copy /Y "%~dp0restart_telegraf.cmd" "%TELEGRAF_DIR%\restart_telegraf.cmd" >nul || goto FAIL
copy /Y "%~dp0telegraf.exe" "%TELEGRAF_DIR%\telegraf.exe" >nul || goto FAIL
copy /Y "%~dp0uninstall_telegraf.cmd" "%TELEGRAF_DIR%\uninstall_telegraf.cmd" >nul || goto FAIL

rem Now comes the part where we setup the environment variable for token storage
echo Setting InfluxDB Token Environment Variable...
set "STEP=saving the token"
setx /M INFLUX_TOKEN "%INFLUX_TOKEN%" >nul || goto FAIL

rem installs service with config set to InfluxDB config URL
echo Installing the Telegraf Windows service...
set "STEP=installing the service"
"%TELEGRAF_DIR%\telegraf.exe" --service install --config "%CONFIG_URL%" || goto FAIL

rem start the telegraf service
echo Starting the Telegraf Windows service...
set "STEP=starting the service"
net start telegraf || goto FAIL
rem Look again after 5 seconds, to catch a crash. A config problem doesn't show here: the service then still says it is running.
ping -n 6 127.0.0.1 >nul
sc query telegraf | findstr /C:"RUNNING" >nul || goto FAIL

rem setup hourly scheduled task for restarting the Telegraf service
echo Setting up hourly scheduled task for regular Telegraf Windows service restarts (configuration retrieval refreshes)
set "STEP=creating the scheduled task"
rem Delayed expansion, so that an ampersand or other special character in the URL can't break the command
setlocal EnableDelayedExpansion
SCHTASKS /CREATE /F /SC HOURLY /TN "Misc\Restart_Telegraf" /TR "\"%TELEGRAF_DIR%\restart_telegraf.cmd\" \"!CONFIG_URL!\"" /RL HIGHEST /RU SYSTEM /ST 00:00 || goto FAIL
endlocal

rem All finished (note: comment out the pause if the desire is for this script to be fully automated)
echo Complete!
pause
exit /b 0

:NOTOKEN
echo ERROR: Set your InfluxDB token at the top of %~nx0 first. Nothing was changed.
goto STOPPED

:NOURL
echo ERROR: Set your InfluxDB Telegraf config URL at the top of %~nx0 first. Nothing was changed.
goto STOPPED

:LONGURL
echo ERROR: The config URL is longer than 210 characters, which is too long for the scheduled task. Nothing was changed.
goto STOPPED

:NOBINARY
rem The file is not present, so let the user know that
echo ERROR: Telegraf binary is not present! Please add telegraf.exe (1.27.x or older) to the source folder. Nothing was changed.
goto STOPPED

:NOFILES
echo ERROR: restart_telegraf.cmd and uninstall_telegraf.cmd must be in the same folder as this file. Nothing was changed.
goto STOPPED

:EXISTS
echo ERROR: A Telegraf service is already installed. Nothing was changed.
echo If it was installed with these scripts, run uninstall_telegraf.cmd first.
echo If it was installed in another way, these scripts can't be used next to it.
goto STOPPED

:FOREIGN
echo ERROR: %TELEGRAF_DIR% already has a telegraf.exe that these scripts did not install. Nothing was changed.
goto STOPPED

:BADCONFIG
echo ERROR: Telegraf could not download or load the configuration. Check the URL, the token,
echo and that the server can be reached from this computer. Nothing was changed.
goto STOPPED

:FAIL
echo ERROR: Installation failed while %STEP%.
echo Run uninstall_telegraf.cmd to remove what was installed, fix the problem, then try again.

:STOPPED
pause
exit /b 1
