@echo off
title SchILD3-Client verteilen
rem Laeuft auf dem LEHRER-PC. Kopiert die auf dem Schulungsserver bereitgestellte SchILD3-Version
rem (Admin-Oberflaeche, Reiter Server) ueber \PC\C$ auf alle Teilnehmer-PCs.
rem Voraussetzung: Das angemeldete Konto ist auf den Teilnehmer-PCs Administrator, SchILD3 ist dort geschlossen.
rem
rem Weitere Aufrufe (in einer Eingabeaufforderung):
rem   "SchILD3-Client verteilen.cmd" -NurPruefen            nur Versionen anzeigen, nichts kopieren
rem   "SchILD3-Client verteilen.cmd" -PCs 10.10.207.5       nur einen PC (z. B. zum Nachholen)
rem   "SchILD3-Client verteilen.cmd" -Erzwingen             auch PCs mit gleicher Version neu kopieren
rem   "SchILD3-Client verteilen.cmd" -Benutzer PC\Admin     anderes Konto fuer die Freigabe C$
rem
rem Adresse des Schulungsservers:
set SCHULUNGSSERVER=10.30.2.2
rem Teilnehmer-PCs (Bereich nur im letzten Teil, mehrere mit Komma):
set TEILNEHMER_PCS=10.10.207.2-16
rem Programmordner auf den PCs (relativ zu C:\):
set ORDNER=Program Files (x86)\SchILD-NRW3

set PCS_ARG=-PCs "%TEILNEHMER_PCS%"
echo %* | find /i "-PCs" >nul && set PCS_ARG=
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0schild3-client-verteilen.ps1" -Server %SCHULUNGSSERVER% -Ordner "%ORDNER%" %PCS_ARG% %*
set RC=%ERRORLEVEL%
pause
exit /b %RC%
