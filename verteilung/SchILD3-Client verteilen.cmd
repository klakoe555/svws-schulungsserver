@echo off
title SchILD3-Client verteilen
rem Laeuft auf dem LEHRER-PC. Kopiert die auf dem Schulungsserver zur Installation ausgewaehlte
rem SchILD3-Version (Admin-Oberflaeche, Reiter Server) in den gemeinsamen SchILD3-Ordner,
rem aus dem alle Teilnehmer-PCs SchILD3 starten. Der alte Stand wird vorher daneben gesichert.
rem Voraussetzung: Schreibrechte auf ZIELORDNER, SchILD3 ist auf allen PCs geschlossen.
rem
rem Weitere Aufrufe (in einer Eingabeaufforderung in diesem Ordner):
rem   "SchILD3-Client verteilen.cmd" -NurPruefen     nur Versionen anzeigen, nichts kopieren
rem   "SchILD3-Client verteilen.cmd" -Erzwingen      auch bei gleicher Version neu kopieren
rem
rem Adresse des Schulungsservers:
set SCHULUNGSSERVER=10.30.2.2
rem Gemeinsamer SchILD3-Ordner der Teilnehmer-PCs:
set ZIELORDNER=G:\SchILD-Schulung\SchILD-NRW3
rem
rem Andere Variante: SchILD3 lokal auf jedem PC (Kopie ueber \\PC\C$, Adminrechte noetig).
rem Dazu ZIELORDNER leer lassen (set ZIELORDNER=) und die PCs hier eintragen:
set TEILNEHMER_PCS=10.10.207.2-16
set ORDNER=Program Files (x86)\SchILD-NRW3

rem (keine Klammer-Bloecke: ORDNER enthaelt "(x86)")
if "%ZIELORDNER%"=="" goto lokal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0schild3-client-verteilen.ps1" -Server %SCHULUNGSSERVER% -Zielordner "%ZIELORDNER%" %*
set RC=%ERRORLEVEL%
goto ende
:lokal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0schild3-client-verteilen.ps1" -Server %SCHULUNGSSERVER% -PCs "%TEILNEHMER_PCS%" -Ordner "%ORDNER%" %*
set RC=%ERRORLEVEL%
:ende
pause
exit /b %RC%
