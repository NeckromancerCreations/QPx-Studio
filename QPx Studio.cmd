@echo off
rem QPx Studio launcher. Asks for administrator rights, which QPxTool needs to talk to the drive.
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0QPxStudio.ps1"
if errorlevel 1 pause
