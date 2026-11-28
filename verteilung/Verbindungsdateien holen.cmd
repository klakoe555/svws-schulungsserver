@echo off
rem Holt die eigenen SchILD3-Verbindungsdateien vom Schulungsserver nach C:\SVWS-Arbeitsverzeichnis\Connection-Files.
rem Doppelklick: Fenster bleibt offen.  Autostart/Anmeldeskript: mit -Still aufrufen (Fenster bleibt nur bei Fehler offen).
rem Adresse des Schulungsservers hier eintragen:
set SCHULUNGSSERVER=10.30.2.2
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0verbindungsdateien-holen.ps1" -Server %SCHULUNGSSERVER% %*
set RC=%ERRORLEVEL%
if "%~1"=="" (pause) else if not "%RC%"=="0" pause
exit /b %RC%
