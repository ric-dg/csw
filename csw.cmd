@echo off
:: csw for cmd.exe: runs csw.ps1 with PowerShell 7 (pwsh), or Windows PowerShell if pwsh is missing.
:: One logical line, so replacing this file while it runs (an update) is safe. The exit code is the last
:: command's errorlevel (a bare exit /b would return 0).
where pwsh >nul 2>nul & if errorlevel 1 (powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0csw.ps1" %*) else (pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0csw.ps1" %*)
