# verbindungsdateien-holen.ps1
# Laeuft auf dem Teilnehmer-PC (normale Benutzerrechte genuegen).
# Holt vom Schulungsserver http://<Server>/verbindungsdateien.zip. Der Server erkennt den PC an seiner
# IP-Adresse (pc-zuordnung.conf / Admin-Oberflaeche, Reiter Startseiten) und liefert nur dessen eigene
# SchILD3-Verbindungsdateien. Sie landen in H:\SVWS-Arbeitsverzeichnis\Connection-Files.
#
# Aufruf normalerweise ueber "Verbindungsdateien holen.cmd" (dort steht die Server-Adresse).
#   -Server <IP[:Port]>  Schulungsserver (Pflicht)
#   -Ziel <Ordner>       anderer Zielordner (zum Testen)
#   -Probelauf           nur anzeigen, nichts kopieren oder loeschen
#   -AltServer <IP>      .con-Dateien, die noch auf diesen frueheren Server zeigen, entfernen (Standard 10.100.1.1, leer = keine)
#   -OhneVerknuepfung    keine Desktop-Verknuepfungen "Svws-Server-Web-Client" und "Startseite" anlegen
#   -OhneZertifikat      SVWS-Schulung.cer nicht installieren
#   -Still               fuer Autostart/Anmeldeskript (wertet nur die .cmd aus: Fenster bleibt nur bei Fehler offen)
#   -Knopf               Aufruf ueber den Knopf "Verbindungsdateien holen" der persoenlichen Startseite
#                        (wertet nur die .cmd aus: Fenster schliesst sich nach Erfolg nach 5 Sekunden)
#
# Knopf auf der Startseite: Jeder Lauf meldet fuer den angemeldeten Windows-Benutzer die Adresse "svws-holen:"
# an (HKCU\Software\Classes\svws-holen, keine Adminrechte noetig). Sie startet "Verbindungsdateien holen.cmd -Knopf"
# aus dem Ordner, in dem dieses Skript liegt.

param(
    [Parameter(Mandatory = $true)][string]$Server,
    [string]$Ziel = 'H:\SVWS-Arbeitsverzeichnis\Connection-Files',
    [string]$AltServer = '10.100.1.1',   # .con-Dateien, die noch auf diesen alten Server zeigen, werden entfernt (leer = nichts entfernen)
    [switch]$Probelauf,
    [switch]$OhneVerknuepfung,
    [switch]$OhneZertifikat,
    [switch]$Still,
    [switch]$Knopf
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression

function Abbruch([string]$text) {
    Write-Host ''
    Write-Host "FEHLER: $text" -ForegroundColor Red
    exit 1
}

function Set-KnopfAdresse {
    $cmd = Join-Path $PSScriptRoot 'Verbindungsdateien holen.cmd'
    if (-not (Test-Path $cmd)) { return }
    $schluessel = 'HKCU:\Software\Classes\svws-holen'
    $befehl = '"' + $cmd + '" -Knopf'
    try {
        $alt = (Get-ItemProperty -LiteralPath "$schluessel\shell\open\command" -ErrorAction SilentlyContinue).'(default)'
        if ($alt -eq $befehl) { return }
        New-Item -Path "$schluessel\shell\open\command" -Force | Out-Null
        Set-ItemProperty -LiteralPath $schluessel -Name '(default)' -Value 'URL:SVWS Verbindungsdateien holen'
        New-ItemProperty -LiteralPath $schluessel -Name 'URL Protocol' -Value '' -PropertyType String -Force | Out-Null
        Set-ItemProperty -LiteralPath "$schluessel\shell\open\command" -Name '(default)' -Value $befehl
        Write-Host 'Knopf "Verbindungsdateien holen" auf der Startseite eingerichtet.'
    } catch {
        Write-Host "Hinweis: Knopf auf der Startseite konnte nicht eingerichtet werden ($($_.Exception.Message))." -ForegroundColor Yellow
    }
}

if (-not $Probelauf) { Set-KnopfAdresse }

# 1. Beim Server abholen (ohne Proxy: der Server muss die echte PC-Adresse sehen)
$url = "http://$Server/verbindungsdateien.zip"
Write-Host "Hole $url"
$wc = New-Object System.Net.WebClient
$wc.Proxy = $null
try {
    $daten = $wc.DownloadData($url)
} catch {
    $e = $_.Exception
    while ($e -and -not ($e -is [System.Net.WebException])) { $e = $e.InnerException }
    $code = 0
    if ($e -and $e.Response) { $code = [int]$e.Response.StatusCode }
    switch ($code) {
        403     { Abbruch "Der Server kennt diesen PC nicht. Die Moderation muss ihn in der PC-Zuordnung eintragen." }
        404     { Abbruch "Auf dem Server sind noch keine Verbindungsdateien erstellt (Admin-Oberflaeche: 'Verbindungsdateien neu erstellen')." }
        0       { $grund = if ($e -and $e.Message) { $e.Message } else { "$_" }; Abbruch "Server $Server nicht erreichbar: $grund" }
        default { Abbruch "Server antwortet mit HTTP $code." }
    }
}
$tlnKopf = $wc.ResponseHeaders['X-SchILD3-Teilnehmer']

# 2. ZIP pruefen: nur .con-Dateien eines einzigen Teilnehmers, keine Unterordner
$zip = New-Object System.IO.Compression.ZipArchive((New-Object System.IO.MemoryStream(, $daten)), [System.IO.Compression.ZipArchiveMode]::Read)
$eintraege = @($zip.Entries | Where-Object { $_.Name -ne '' })
if ($eintraege.Count -eq 0) { Abbruch "Die Antwort des Servers enthaelt keine Dateien." }
$nummern = @()
foreach ($e in $eintraege) {
    if ($e.FullName -ne $e.Name -or $e.Name -notmatch '^[A-Za-z0-9_]+_Tln_(\d{2})\.con$' -or $e.Length -gt 65536) {
        Abbruch "Unerwartete Datei in der Antwort des Servers: $($e.FullName)"
    }
    $nummern += $Matches[1]
}
$nummern = @($nummern | Sort-Object -Unique)
if ($nummern.Count -ne 1) { Abbruch ("Dateien mehrerer Teilnehmer erhalten: " + ($nummern -join ', ')) }
$nn = $nummern[0]
if ($tlnKopf -and ('{0:D2}' -f [int]$tlnKopf) -ne $nn) { Abbruch "Server meldet Teilnehmer $tlnKopf, Dateien sind fuer $nn." }
Write-Host "Dieser PC ist Teilnehmer $([int]$nn)"

# 3. Zielordner anlegen
if (-not (Test-Path $Ziel)) {
    Write-Host "Lege $Ziel an"
    if (-not $Probelauf) { New-Item -ItemType Directory -Path $Ziel -Force | Out-Null }
}

# 4. Alte Schulungsdateien ANDERER Teilnehmer entfernen (nur *_Tln_nn.con; sonstige .con-Dateien bleiben)
if (Test-Path $Ziel) {
    Get-ChildItem $Ziel -Filter '*.con' -File |
        Where-Object { $_.Name -match '_Tln_(\d{2})\.con$' -and $Matches[1] -ne $nn } |
        ForEach-Object {
            Write-Host "Entferne fremde Datei $($_.Name)"
            if (-not $Probelauf) { Remove-Item $_.FullName -Force }
        }
}

# 4b. Alte Verbindungsdateien zum frueheren Schulungsserver entfernen (Server=$AltServer, z. B. svwsNN_S1_Schulung.con)
if ($AltServer -and (Test-Path $Ziel)) {
    $muster = '^\s*(Server=' + [regex]::Escape($AltServer) + '\s*$|SVWSServerURL=(https?://)?' + [regex]::Escape($AltServer) + ':)'
    Get-ChildItem $Ziel -Filter '*.con' -File |
        Where-Object { $_.Name -notmatch '_Tln_\d{2}\.con$' -and (Select-String -LiteralPath $_.FullName -Pattern $muster -Quiet) } |
        ForEach-Object {
            Write-Host "Entferne alte Datei $($_.Name) (zeigt auf $AltServer)"
            if (-not $Probelauf) { Remove-Item $_.FullName -Force }
        }
}

# 5. Eigene Dateien schreiben (gleichnamige werden ersetzt)
foreach ($e in $eintraege) {
    Write-Host "Schreibe $($e.Name)"
    if (-not $Probelauf) {
        $ein = $e.Open()
        $aus = [System.IO.File]::Create((Join-Path $Ziel $e.Name))
        try { $ein.CopyTo($aus) } finally { $aus.Dispose(); $ein.Dispose() }
    }
}

# 6. Desktop-Verknuepfungen: "Startseite" (Schulungsserver) und "Svws-Server-Web-Client" (eigener Container,
#    Adresse aus SVWSServerURL der .con-Datei). Vorhandene gleichnamige Verknuepfungen werden ersetzt.
function Set-DesktopVerknuepfung([string]$name, [string]$ziel) {
    $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) "$name.url"
    Write-Host "Desktop-Verknuepfung $name -> $ziel"
    if ($Probelauf) { return }
    try {
        Set-Content -LiteralPath $lnk -Encoding ASCII -Value @('[InternetShortcut]', "URL=$ziel")
    } catch {
        Write-Host "Hinweis: Verknuepfung $name konnte nicht angelegt werden ($($_.Exception.Message))." -ForegroundColor Yellow
    }
}
if (-not $OhneVerknuepfung) {
    Set-DesktopVerknuepfung 'Startseite' "http://$Server/"
    $svwsUrl = $null
    $leser = New-Object System.IO.StreamReader($eintraege[0].Open())
    try { $inhalt = $leser.ReadToEnd() } finally { $leser.Dispose() }
    if ($inhalt -match '(?m)^\s*SVWSServerURL=(?:https?://)?([A-Za-z0-9.\-]+(?::\d+)?)\s*$') { $svwsUrl = "https://$($Matches[1])/#/login" }
    if (-not $svwsUrl) {
        Write-Host 'Hinweis: SVWS-Adresse nicht in der Verbindungsdatei gefunden - keine Desktop-Verknuepfung.' -ForegroundColor Yellow
    } else {
        Set-DesktopVerknuepfung 'Svws-Server-Web-Client' $svwsUrl
    }
}

# 7. Schulungszertifikat SVWS-Schulung.cer vom Server als vertrauenswuerdig eintragen
#    (Benutzer-Speicher "Vertrauenswuerdige Stammzertifizierungsstellen", keine Adminrechte noetig;
#    Windows fragt beim ersten Mal einmal nach - mit "Ja" bestaetigen). Schon vorhanden: nichts zu tun.
if (-not $OhneZertifikat) {
    $cerUrl = "http://$Server/SVWS-Schulung.cer"
    try {
        $cerDaten = $wc.DownloadData($cerUrl)
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2(, $cerDaten)
        if ($cert.Subject -notmatch '(^|,\s*)O=SVWS-Schulung(,|$)') {
            Write-Host "Hinweis: $cerUrl ist kein Schulungszertifikat ($($cert.Subject)) - nicht installiert." -ForegroundColor Yellow
        } else {
            $vorhanden = @(Get-ChildItem Cert:\CurrentUser\Root, Cert:\LocalMachine\Root -ErrorAction SilentlyContinue |
                Where-Object { $_.Thumbprint -eq $cert.Thumbprint }).Count -gt 0
            if ($vorhanden) {
                Write-Host "Zertifikat $($cert.Subject) ist schon installiert."
            } else {
                Write-Host "Installiere Zertifikat $($cert.Subject) (gueltig bis $($cert.NotAfter.ToString('dd.MM.yyyy')))."
                Write-Host 'Windows fragt gleich nach, ob das Zertifikat installiert werden soll: mit "Ja" bestaetigen.' -ForegroundColor Cyan
                if (-not $Probelauf) {
                    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store('Root', 'CurrentUser')
                    $store.Open('ReadWrite')
                    try { $store.Add($cert) } finally { $store.Close() }
                }
            }
        }
    } catch {
        Write-Host "Hinweis: Zertifikat konnte nicht installiert werden ($($_.Exception.Message))." -ForegroundColor Yellow
    }
}

$zip.Dispose()

Write-Host ''
if ($Probelauf) {
    Write-Host "Probelauf: nichts veraendert." -ForegroundColor Yellow
} else {
    Write-Host "Fertig: $($eintraege.Count) Verbindungsdateien fuer Teilnehmer $([int]$nn) in $Ziel." -ForegroundColor Green
}
exit 0
