@echo off
rem Closes QPx Studio and any qscan or cdvdcontrol it started, so it can be relaunched.
powershell -NoProfile -Command "Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*QPxStudio.ps1*' -or $_.Name -in 'qscan.exe','qscand.exe','cdvdcontrol.exe' } | ForEach-Object { Write-Host ('Closing ' + $_.Name + ' (PID ' + $_.ProcessId + ')'); Stop-Process -Id $_.ProcessId -Force }"
timeout /t 2 >nul
