@echo off
title Verbindungsdateien holen
rem Holt die eigenen SchILD3-Verbindungsdateien vom Schulungsserver nach H:\SVWS-Arbeitsverzeichnis\Connection-Files.
rem Doppelklick: Fenster bleibt offen. Richtet dabei auch den Knopf "Verbindungsdateien holen" der Startseite ein.
rem Autostart/Anmeldeskript: mit -Still aufrufen (Fenster bleibt nur bei Fehler offen).
rem Knopf der Startseite ruft -Knopf auf (Fenster schliesst sich nach Erfolg nach 5 Sekunden).
rem Adresse des Schulungsservers hier eintragen:
set SCHULUNGSSERVER=10.30.2.2
rem Zielordner fuer die .con-Dateien (SVWS-Arbeitsverzeichnis von SchILD3):
set ZIELORDNER=H:\SVWS-Arbeitsverzeichnis\Connection-Files
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0verbindungsdateien-holen.ps1" -Server %SCHULUNGSSERVER% -Ziel "%ZIELORDNER%" %*
set RC=%ERRORLEVEL%
if /i "%~1"=="-Knopf" (
  if "%RC%"=="0" (timeout /t 5) else (pause)
) else if "%~1"=="" (
  pause
) else if not "%RC%"=="0" (
  pause
)
exit /b %RC%
