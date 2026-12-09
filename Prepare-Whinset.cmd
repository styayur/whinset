@echo off
setlocal DisableDelayedExpansion
echo Whinset preparation.
set "WHINSET_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if defined PROCESSOR_ARCHITEW6432 set "WHINSET_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%WHINSET_PS%" (
  echo PowerShell is unavailable. No files were downloaded, executed or written.
  echo Finish official Windows setup, then run Start-Whinset.cmd from this package.
  exit /b 0
)
"%WHINSET_PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Prepare-Genesis.ps1" %*
set "WHINSET_EXIT=%ERRORLEVEL%"
echo Whinset preparation finished with exit code %WHINSET_EXIT%.
endlocal & exit /b %WHINSET_EXIT%
