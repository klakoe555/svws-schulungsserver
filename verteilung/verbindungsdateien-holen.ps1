# verbindungsdateien-holen.ps1
# Laeuft auf dem Teilnehmer-PC (normale Benutzerrechte genuegen).
# Holt vom Schulungsserver http://<Server>/verbindungsdateien.zip. Der Server erkennt den PC an seiner
# IP-Adresse (pc-zuordnung.conf / Admin-Oberflaeche, Reiter Startseiten) und liefert nur dessen eigene
# SchILD3-Verbindungsdateien. Sie landen in C:\SVWS-Arbeitsverzeichnis\Connection-Files.
#
# Aufruf normalerweise ueber "Verbindungsdateien holen.cmd" (dort steht die Server-Adresse).
#   -Server <IP[:Port]>  Schulungsserver (Pflicht)
#   -Ziel <Ordner>       anderer Zielordner (zum Testen)
#   -Probelauf           nur anzeigen, nichts kopieren oder loeschen
#   -Still               fuer Autostart/Anmeldeskript (wertet nur die .cmd aus: Fenster bleibt nur bei Fehler offen)

param(
    [Parameter(Mandatory = $true)][string]$Server,
    [string]$Ziel = 'C:\SVWS-Arbeitsverzeichnis\Connection-Files',
    [switch]$Probelauf,
    [switch]$Still
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression

function Abbruch([string]$text) {
    Write-Host ''
    Write-Host "FEHLER: $text" -ForegroundColor Red
    exit 1
}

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

# 5. Eigene Dateien schreiben (gleichnamige werden ersetzt)
foreach ($e in $eintraege) {
    Write-Host "Schreibe $($e.Name)"
    if (-not $Probelauf) {
        $ein = $e.Open()
        $aus = [System.IO.File]::Create((Join-Path $Ziel $e.Name))
        try { $ein.CopyTo($aus) } finally { $aus.Dispose(); $ein.Dispose() }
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
