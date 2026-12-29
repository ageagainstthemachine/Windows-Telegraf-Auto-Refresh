@echo off
rem Double-click this to uninstall. It asks for administrator rights, and runs the PowerShell script of the same name.
setlocal
set "POWERSHELL=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if "%~1"=="elevated" goto RUN
rem Passed on in a variable and with doubled quotes, so that spaces, brackets and ampersands in the path do no harm
set "LAUNCHER=%~f0"
"%POWERSHELL%" -NoProfile -Command "Start-Process -FilePath ($env:SystemRoot + '\System32\cmd.exe') -Verb RunAs -WorkingDirectory $env:SystemRoot -ArgumentList ('/d /c {1}{1}{0}{1} elevated{1}' -f $env:LAUNCHER, [char]34)"
if errorlevel 1 pause
exit /b

:RUN
rem One line, because Windows reads a batch file line by line, and the uninstaller may delete this one
"%POWERSHELL%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Uninstall-TelegrafAutoRefresh.ps1" & pause & exit
