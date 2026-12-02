# schild3-client-verteilen.ps1
# Laeuft auf dem LEHRER-PC. Holt die auf dem Schulungsserver zur Installation ausgewaehlte SchILD3-Version
# (Admin-Oberflaeche, Reiter Server, "SchILD3-Client fuer die Teilnehmer-PCs") und kopiert sie
#   a) in EINEN gemeinsamen Ordner, aus dem alle Teilnehmer-PCs SchILD3 starten (-Zielordner, z. B.
#      G:\SchILD-Schulung\SchILD-NRW3; Schreibrechte dort genuegen). Der alte Stand wird vorher gesichert.
#   b) ueber die Admin-Freigabe \\PC\C$ in den Programmordner jedes Teilnehmer-PCs (-PCs, Adminrechte noetig).
# Es wird nichts gestartet; die bisherige Installation wird ueberschrieben.
#
# Aufruf normalerweise ueber "SchILD3-Client verteilen.cmd" (dort stehen Server und Ziel).
#   -Server <IP[:Port]>    Schulungsserver (Pflicht)
#   -Zielordner <Pfad>     gemeinsamer Programmordner (Variante a); dann wird -PCs nicht beachtet
#   -PCs <Liste>          z. B. "10.10.207.2-16" oder "10.10.207.2,10.10.207.5" (Bereich nur im letzten Teil)
#   -Ordner <Pfad>         Programmordner auf den PCs, relativ zu C:\ (Standard: Program Files (x86)\SchILD-NRW3)
#   -NurPruefen            nur die installierten Versionen anzeigen, nichts kopieren
#   -Erzwingen             auch PCs mit gleicher Version neu kopieren
#   -Benutzer <Name>       anderes Konto fuer \\PC\C$ (z. B. PC\Administrator); fragt einmal nach dem Kennwort
#   -ZielVorlage <Pfad>    nur zum Testen: Zielordner mit {IP} als Platzhalter statt \\{IP}\C$\<Ordner>

param(
    [Parameter(Mandatory = $true)][string]$Server,
    [string]$PCs = '',
    [string]$Zielordner = '',
    [string]$Ordner = 'Program Files (x86)\SchILD-NRW3',
    [switch]$NurPruefen,
    [switch]$Erzwingen,
    [string]$Benutzer = '',
    [string]$ZielVorlage = ''
)

$ErrorActionPreference = 'Stop'
$Exe = 'SchILD30.exe'

function Abbruch([string]$text) {
    Write-Host ''
    Write-Host "FEHLER: $text" -ForegroundColor Red
    exit 1
}

# ---------------------------------------------------------------- PC-Liste auswerten
function Get-PcListe([string]$text) {
    $liste = New-Object System.Collections.Generic.List[string]
    foreach ($teil in ($text -split '[,;\s]+' | Where-Object { $_ })) {
        if ($teil -match '^(\d{1,3}\.\d{1,3}\.\d{1,3}\.)(\d{1,3})-(\d{1,3})$') {
            $von = [int]$Matches[2]; $bis = [int]$Matches[3]
            if ($von -gt $bis -or $bis -gt 254) { Abbruch "Ungueltiger Bereich: $teil" }
            for ($i = $von; $i -le $bis; $i++) { $liste.Add($Matches[1] + $i) }
        } elseif ($teil -match '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$') {
            $liste.Add($teil)
        } else {
            Abbruch "Ungueltiger Eintrag in der PC-Liste: $teil"
        }
    }
    return $liste | Select-Object -Unique
}

function Get-Version([string]$datei) {
    try {
        $vi = (Get-Item -LiteralPath $datei -ErrorAction Stop).VersionInfo
        $v = $vi.ProductVersion
        if (-not $v) { $v = $vi.FileVersion }
        return ($v -replace '\s', '')
    } catch { return $null }
}

# Ist der PC ueber SMB (Port 445) erreichbar? Kurzer Test, damit ausgeschaltete PCs nicht lange haengen.
function Test-Smb([string]$ip) {
    if ($ZielVorlage) { return $true }
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $tcp.BeginConnect($ip, 445, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(1500)) { return $false }
        $tcp.EndConnect($ar); return $true
    } catch { return $false } finally { $tcp.Close() }
}

# Datei gesperrt = SchILD3 laeuft gerade auf dem PC
function Test-Gesperrt([string]$datei) {
    if (-not (Test-Path -LiteralPath $datei)) { return $false }
    try {
        $s = [System.IO.File]::Open($datei, 'Open', 'ReadWrite', 'None'); $s.Close(); return $false
    } catch { return $true }
}

if ($Zielordner) {
    $Zielordner = $Zielordner.TrimEnd('\')
    $liste = @($Zielordner)
} else {
    if (-not $PCs) { Abbruch 'Bitte -Zielordner oder -PCs angeben.' }
    $liste = @(Get-PcListe $PCs)
    if ($liste.Count -eq 0) { Abbruch 'Die PC-Liste ist leer.' }
}

# ---------------------------------------------------------------- 1. Bereitgestellte Version vom Server
$wc = New-Object System.Net.WebClient
$wc.Proxy = $null
$basis = "http://$Server/schild3-client"
Write-Host "Frage $basis/aktuell.json ab"
try {
    $info = [System.Text.Encoding]::UTF8.GetString($wc.DownloadData("$basis/aktuell.json")) | ConvertFrom-Json
} catch {
    Abbruch "Auf dem Server ist noch keine SchILD3-Version bereitgestellt oder er ist nicht erreichbar ($($_.Exception.InnerException.Message)). Admin-Oberflaeche, Reiter Server: 'Auf den Server laden'."
}
if ($info.datei -notmatch '^Setup_SchILD3_v[\d.]+\.zip$' -or $info.sha256 -notmatch '^[0-9a-f]{64}$') { Abbruch 'aktuell.json auf dem Server ist ungueltig.' }
Write-Host ("Gewuenschte Version: SchILD3 {0} (auf dem Server seit {1})" -f $info.version, $info.stand)

# ---------------------------------------------------------------- 2. ZIP holen (Zwischenspeicher) und entpacken
$cache = Join-Path $env:LOCALAPPDATA 'SchILD3-Verteilung'
$zipDatei = Join-Path $cache $info.datei
$quelle = Join-Path $cache ('SchILD3_' + $info.version)
New-Item -ItemType Directory -Force -Path $cache | Out-Null

# .NET statt Get-FileHash/Expand-Archive: funktioniert auch, wenn PowerShell-Module nicht geladen werden koennen
function Get-Sha([string]$d) {
    $sha = [System.Security.Cryptography.SHA256]::Create(); $f = [System.IO.File]::OpenRead($d)
    try { return (-join ($sha.ComputeHash($f) | ForEach-Object { $_.ToString('x2') })) } finally { $f.Close(); $sha.Dispose() }
}
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not $NurPruefen) {
    if (-not (Test-Path -LiteralPath $zipDatei) -or (Get-Sha $zipDatei) -ne $info.sha256) {
        Write-Host "Lade $($info.datei) ($([math]::Round($info.groesse / 1MB)) MB) ..."
        try { $wc.DownloadFile("$basis/$($info.datei)", "$zipDatei.part") } catch { Abbruch "Download fehlgeschlagen: $($_.Exception.InnerException.Message)" }
        Move-Item -LiteralPath "$zipDatei.part" -Destination $zipDatei -Force
        if ((Get-Sha $zipDatei) -ne $info.sha256) { Remove-Item -LiteralPath $zipDatei -Force; Abbruch 'Pruefsumme der ZIP stimmt nicht. Bitte erneut starten.' }
        if (Test-Path -LiteralPath $quelle) { Remove-Item -LiteralPath $quelle -Recurse -Force }
    } else {
        Write-Host "$($info.datei) liegt schon im Zwischenspeicher ($cache)."
    }
    if (-not (Test-Path -LiteralPath (Join-Path $quelle $Exe))) {
        Write-Host 'Entpacke ...'
        if (Test-Path -LiteralPath $quelle) { Remove-Item -LiteralPath $quelle -Recurse -Force }
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipDatei, $quelle)
        if (-not (Test-Path -LiteralPath (Join-Path $quelle $Exe))) { Abbruch "$Exe fehlt in der ZIP." }
    }
    # alte Zwischenstaende entfernen
    Get-ChildItem -LiteralPath $cache | Where-Object { $_.FullName -ne $zipDatei -and $_.FullName -ne $quelle -and $_.Extension -ne ".txt" } |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}
$sollVersion = if ($NurPruefen) { $info.version } else { Get-Version (Join-Path $quelle $Exe) }

# ---------------------------------------------------------------- 3. Anmeldung an den PCs (optional)
$cred = $null
if ($Benutzer -and -not $ZielVorlage -and -not $Zielordner) {
    $cred = Get-Credential -UserName $Benutzer -Message 'Konto mit Adminrechten auf den Teilnehmer-PCs'
    if (-not $cred) { Abbruch 'Keine Anmeldedaten eingegeben.' }
}

# ---------------------------------------------------------------- 4. PCs der Reihe nach
$ergebnis = New-Object System.Collections.Generic.List[object]
$protokoll = Join-Path $cache ("verteilen_{0:yyyy-MM-dd_HHmmss}.txt" -f (Get-Date))
Write-Host ''
if ($Zielordner) { Write-Host "Gemeinsamer Ordner: $Zielordner" } else { Write-Host ("{0} PC(s): {1}" -f $liste.Count, ($liste -join ', ')) }
Write-Host ''

foreach ($ip in $liste) {
    $ziel = if ($Zielordner) { $Zielordner } elseif ($ZielVorlage) { $ZielVorlage.Replace('{IP}', $ip) } else { "\\$ip\C$\$Ordner" }
    $zeile = [ordered]@{ PC = $(if ($Zielordner) { 'Ordner' } else { $ip }); Vorher = ''; Nachher = ''; Ergebnis = '' }
    Write-Host ("{0,-16}" -f $zeile.PC) -NoNewline
    $laufwerk = $null
    try {
        if (-not $Zielordner -and -not (Test-Smb $ip)) { throw 'nicht erreichbar (aus oder Firewall)' }
        if ($cred) {
            $laufwerk = 'SchILD3Ziel'
            New-PSDrive -Name $laufwerk -PSProvider FileSystem -Root "\\$ip\C$" -Credential $cred -ErrorAction Stop | Out-Null
        }
        if (-not (Test-Path -LiteralPath (Split-Path $ziel -Parent))) {
            if ($Zielordner) { throw "kein Zugriff auf $(Split-Path $ziel -Parent) (Laufwerk verbunden?)" }
            throw "kein Zugriff auf $(Split-Path $ziel -Parent) (Adminrechte/Freigabe C$?)"
        }
        $zielExe = Join-Path $ziel $Exe
        $vorher = Get-Version $zielExe
        $zeile.Vorher = if ($vorher) { $vorher } else { '-' }
        if (-not $vorher) { throw "SchILD3 ist dort nicht installiert ($ziel) - bitte einmal mit dem Setup installieren" }
        if ($NurPruefen) {
            $zeile.Nachher = $vorher
            $zeile.Ergebnis = if ($vorher -eq $info.version -or $vorher.StartsWith($info.version + '.')) { 'aktuell' } else { "abweichend (gewuenscht $($info.version))" }
        } elseif ($vorher -eq $sollVersion -and -not $Erzwingen) {
            $zeile.Nachher = $vorher; $zeile.Ergebnis = 'schon aktuell'
        } elseif (Test-Gesperrt $zielExe) {
            $zeile.Nachher = $vorher
            if ($Zielordner) { throw 'SchILD3 ist noch auf mindestens einem PC geoeffnet - ueberall schliessen und erneut starten' }
            throw 'SchILD3 ist dort geoeffnet - bitte schliessen und erneut starten'
        } else {
            if ($Zielordner) {
                # alten Stand einmal sichern: <Zielordner>_Sicherung_<alte Version> (wird nicht automatisch geloescht)
                $sicherung = '{0}_Sicherung_{1}' -f $ziel, $vorher
                if (-not (Test-Path -LiteralPath $sicherung)) {
                    & robocopy.exe $ziel $sicherung /E /R:1 /W:2 /NP /NFL /NDL /NJH /NJS | Out-Null
                    if ($LASTEXITCODE -ge 8) { throw "Sicherung nach $sicherung fehlgeschlagen (robocopy $LASTEXITCODE)" }
                    $zeile.Sicherung = $sicherung
                }
            }
            $rc = & robocopy.exe $quelle $ziel /E /R:1 /W:2 /NP /NFL /NDL /NJH /NJS
            $rc = $LASTEXITCODE
            $nachher = Get-Version $zielExe
            $zeile.Nachher = $nachher
            if ($rc -ge 8) { throw "Kopieren fehlgeschlagen (robocopy $rc) - evtl. war SchILD3 geoeffnet" }
            if ($nachher -ne $sollVersion) { throw "nach dem Kopieren steht dort $nachher statt $sollVersion" }
            $zeile.Ergebnis = 'aktualisiert'
        }
        $farbe = 'Green'
    } catch {
        $zeile.Ergebnis = "FEHLER: $($_.Exception.Message)"
        $farbe = 'Red'
    } finally {
        if ($laufwerk) { Remove-PSDrive -Name $laufwerk -ErrorAction SilentlyContinue }
    }
    if ($zeile.Ergebnis -like 'abweichend*') { $farbe = 'Yellow' }
    Write-Host ("{0,-14} -> {1,-14} {2}" -f $zeile.Vorher, $zeile.Nachher, $zeile.Ergebnis) -ForegroundColor $farbe
    $ergebnis.Add([pscustomobject]$zeile)
}

# ---------------------------------------------------------------- 5. Zusammenfassung
$fehler = @($ergebnis | Where-Object { $_.Ergebnis -like 'FEHLER*' })
Write-Host ''
if ($Zielordner) {
    $s = $ergebnis[0].Sicherung
    if ($s) { Write-Host "Alter Stand gesichert in: $s" }
    Write-Host ("Fertig{0}. Protokoll: {1}" -f $(if ($fehler.Count) { ' mit Fehler' } else { '' }), $protokoll)
} else {
    Write-Host ("Fertig: {0} PC(s), davon {1} mit Fehler. Protokoll: {2}" -f $ergebnis.Count, $fehler.Count, $protokoll)
}
$kopf = "SchILD3-Client verteilen {0:yyyy-MM-dd HH:mm}, gewuenscht {1} (Datei {2})" -f (Get-Date), $sollVersion, $info.version
($kopf, ($ergebnis | Format-Table -AutoSize | Out-String -Width 200)) | Set-Content -LiteralPath $protokoll -Encoding UTF8
if ($fehler.Count -gt 0) {
    if (-not $Zielordner) { Write-Host 'PCs mit Fehler koennen spaeter mit -PCs "<IP>" einzeln nachgeholt werden.' -ForegroundColor Yellow }
    exit 2
}
exit 0
