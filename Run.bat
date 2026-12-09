@echo off
setlocal DisableDelayedExpansion
set "WHINSET_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if defined PROCESSOR_ARCHITEW6432 set "WHINSET_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%WHINSET_PS%" (
  echo Windows PowerShell 5.1 was not found. Finish Windows setup and retry on the desktop.
  set "WHINSET_EXIT=5"
  goto finish
)
if not exist "%~dp0scripts\Start-Whinset.ps1" (
  echo Whinset files are incomplete. Extract the complete ZIP before running Run.bat.
  set "WHINSET_EXIT=2"
  goto finish
)
"%WHINSET_PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Start-Whinset.ps1" %*
set "WHINSET_EXIT=%ERRORLEVEL%"
:finish
echo(
echo Whinset finished with exit code %WHINSET_EXIT%.
pause
endlocal & exit /b %WHINSET_EXIT%
