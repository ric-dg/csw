@echo off
:: csw for cmd.exe: runs csw.ps1 with PowerShell 7 (pwsh), or Windows PowerShell if pwsh is missing.
where pwsh >nul 2>nul || goto :ps51
pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0csw.ps1" %*
exit /b %errorlevel%
:ps51
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0csw.ps1" %*
exit /b %errorlevel%
