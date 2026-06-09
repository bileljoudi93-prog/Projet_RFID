<#
.SYNOPSIS
    Action DIAGNOSTIC - Genere un dashboard HTML de sante du systeme.

.DESCRIPTION
    Version 2.0 : sortie HTML interactive remplace le rapport texte.

    Collecte les informations vitales du poste via CIM (Common Information
    Model, successeur normalise de WMI) puis genere un dashboard moderne :
      - Cards metriques avec jauges colorees (CPU, RAM, disque)
      - Sections detaillees (services, MAJ, reseau, uptime)
      - Ouverture automatique dans le navigateur par defaut

    ARCHITECTURE :
      - La COLLECTE reste inchangee (Get-CimInstance)
      - La MISE EN FORME est deleguee au module Generate-HtmlReport.ps1
      - Decouplage collecte / presentation : principe de separation
        des responsabilites.

.NOTES
    Projet  : Station de maintenance RFID - BTS CIEL E5
    Action  : DIAGNOSTIC
    Version : 2.0 (Phase A2 - sortie HTML)
#>

param(
    [string]$DossierRapports = "C:\ProjetRFID\rapports"
)

# ============================================================
#   Chargement du module commun de generation HTML
# ============================================================

# Dot-sourcing : importe les fonctions du module dans le scope courant.
# Le module doit etre dans le meme dossier que ce script.
$cheminModule = Join-Path $PSScriptRoot "Generate-HtmlReport.ps1"
if (-not (Test-Path $cheminModule)) {
    Write-Host "[DIAGNOSTIC] ERREUR : module manquant : $cheminModule" -ForegroundColor Red
    exit 1
}
. $cheminModule

# Creation du dossier de rapports si necessaire
if (-not (Test-Path $DossierRapports)) {
    New-Item -ItemType Directory -Path $DossierRapports -Force | Out-Null
}

$horodatage    = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$cheminRapport = Join-Path $DossierRapports "diagnostic_$horodatage.html"

Write-Host "[DIAGNOSTIC] Collecte des informations systeme..." -ForegroundColor Green

# ============================================================
#   COLLECTE (inchangee par rapport a la v1)
# ============================================================

$infoOS = Get-CimInstance Win32_OperatingSystem
$infoCS = Get-CimInstance Win32_ComputerSystem
$cpu    = Get-CimInstance Win32_Processor | Select-Object -First 1

# --- Uptime ---
$dernierBoot = $infoOS.LastBootUpTime
$uptime      = (Get-Date) - $dernierBoot
$uptimeStr   = "$($uptime.Days)j $($uptime.Hours)h $($uptime.Minutes)min"

# --- RAM (calcul des pourcentages) ---
$ramTotaleGo   = [math]::Round($infoCS.TotalPhysicalMemory / 1GB, 2)
$ramLibreGo    = [math]::Round($infoOS.FreePhysicalMemory / 1MB, 2)
$ramUtiliseeGo = [math]::Round($ramTotaleGo - $ramLibreGo, 2)
$ramPourcent   = if ($ramTotaleGo -gt 0) {
    [math]::Round(($ramUtiliseeGo / $ramTotaleGo) * 100, 1)
} else { 0 }

# --- Disques (boucle pour collecter toutes les infos) ---
$disques = @()
Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
    $tailleGo = [math]::Round($_.Size / 1GB, 2)
    $libreGo  = [math]::Round($_.FreeSpace / 1GB, 2)
    $occupeGo = [math]::Round($tailleGo - $libreGo, 2)
    $pourcent = if ($tailleGo -gt 0) {
        [math]::Round(($occupeGo / $tailleGo) * 100, 1)
    } else { 0 }

    $disques += [PSCustomObject]@{
        Lecteur   = $_.DeviceID
        Total_Go  = $tailleGo
        Utilise   = "$occupeGo Go"
        Libre     = "$libreGo Go"
        Pourcent  = $pourcent
    }
}

# Recupere le disque systeme (C:) pour la card principale
$disqueSysteme = $disques | Where-Object { $_.Lecteur -eq 'C:' } | Select-Object -First 1

# --- Services critiques ---
$servicesAVerifier = @(
    @{Nom='WinDefend'; Libelle='Windows Defender'},
    @{Nom='wuauserv';  Libelle='Windows Update'},
    @{Nom='BFE';       Libelle='Pare-feu (BFE)'},
    @{Nom='Dhcp';      Libelle='Client DHCP'},
    @{Nom='Dnscache';  Libelle='Client DNS'}
)
$servicesData = @()
$servicesOk   = 0
foreach ($svc in $servicesAVerifier) {
    $etat = Get-Service -Name $svc.Nom -ErrorAction SilentlyContinue
    if ($null -ne $etat) {
        $statut = $etat.Status.ToString()
        if ($statut -eq 'Running') { $servicesOk++ }
    } else {
        $statut = 'NON INSTALLE'
    }
    $servicesData += [PSCustomObject]@{
        Service = $svc.Libelle
        Nom     = $svc.Nom
        Statut  = $statut
    }
}

# --- Mises a jour recentes ---
$majsData = @()
try {
    $majs = Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 5
    foreach ($maj in $majs) {
        $date = if ($maj.InstalledOn) { $maj.InstalledOn.ToString('dd/MM/yyyy') } else { 'inconnue' }
        $majsData += [PSCustomObject]@{
            ID          = $maj.HotFixID
            Date        = $date
            Description = $maj.Description
        }
    }
} catch {
    # Silencieux : si pas d'historique, la section sera juste vide
}

# --- Reseau ---
$reseauData = @()
Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.InterfaceAlias -notmatch 'Loopback' -and $_.IPAddress -notmatch '169\.254' } |
    ForEach-Object {
        $reseauData += [PSCustomObject]@{
            Interface = $_.InterfaceAlias
            IP        = $_.IPAddress
            Prefixe   = "/$($_.PrefixLength)"
        }
    }

Write-Host "[DIAGNOSTIC] Generation du dashboard HTML..." -ForegroundColor Green

# ============================================================
#   CONSTRUCTION DES CARDS (metriques principales)
# ============================================================

# Card 1 : Charge CPU
$cardCpu = New-HtmlCard `
    -Icone "CPU" `
    -Libelle "Charge processeur" `
    -Valeur "$($cpu.LoadPercentage) %" `
    -SousValeur "$($cpu.NumberOfCores) coeurs / $($cpu.NumberOfLogicalProcessors) threads" `
    -Pourcentage $cpu.LoadPercentage `
    -CouleurAccent "#3b82f6"

# Card 2 : Memoire vive
$cardRam = New-HtmlCard `
    -Icone "RAM" `
    -Libelle "Memoire vive" `
    -Valeur "$ramUtiliseeGo / $ramTotaleGo Go" `
    -SousValeur "$ramLibreGo Go libres" `
    -Pourcentage $ramPourcent `
    -CouleurAccent "#8b5cf6"

# Card 3 : Disque systeme
$cardDisque = if ($null -ne $disqueSysteme) {
    New-HtmlCard `
        -Icone "DSK" `
        -Libelle "Disque systeme (C:)" `
        -Valeur "$($disqueSysteme.Utilise) / $($disqueSysteme.Total_Go) Go" `
        -SousValeur "$($disqueSysteme.Libre) disponibles" `
        -Pourcentage $disqueSysteme.Pourcent `
        -CouleurAccent "#10b981"
} else { "" }

# Card 4 : Uptime
$cardUptime = New-HtmlCard `
    -Icone "UP" `
    -Libelle "Temps d'activite" `
    -Valeur $uptimeStr `
    -SousValeur "depuis $($dernierBoot.ToString('dd/MM/yyyy HH:mm'))" `
    -CouleurAccent "#f59e0b"

# Card 5 : Services
$cardServices = New-HtmlCard `
    -Icone "SVC" `
    -Libelle "Services critiques actifs" `
    -Valeur "$servicesOk / $($servicesAVerifier.Count)" `
    -SousValeur "services en cours d'execution" `
    -CouleurAccent "#06b6d4"

$cards = @($cardCpu, $cardRam, $cardDisque, $cardUptime, $cardServices)

# ============================================================
#   CONSTRUCTION DES SECTIONS
# ============================================================

# --- Section : Identite de la machine ---
$identiteContenu = @"
<dl class="kv-list">
  <dt>Nom du poste</dt><dd>$(ConvertTo-HtmlSafe $env:COMPUTERNAME)</dd>
  <dt>Utilisateur</dt><dd>$(ConvertTo-HtmlSafe $env:USERNAME)</dd>
  <dt>Domaine</dt><dd>$(ConvertTo-HtmlSafe $infoCS.Domain)</dd>
  <dt>Systeme</dt><dd>$(ConvertTo-HtmlSafe $infoOS.Caption)</dd>
  <dt>Version</dt><dd>$(ConvertTo-HtmlSafe $infoOS.Version)</dd>
  <dt>Architecture</dt><dd>$(ConvertTo-HtmlSafe $infoOS.OSArchitecture)</dd>
  <dt>Processeur</dt><dd>$(ConvertTo-HtmlSafe $cpu.Name.Trim())</dd>
  <dt>Frequence max</dt><dd>$($cpu.MaxClockSpeed) MHz</dd>
</dl>
"@
$sectionIdentite = New-HtmlSection -Titre "Identite de la machine" -Icone "01" -ContenuHtml $identiteContenu

# --- Section : Disques (tableau complet) ---
$sectionDisques = New-HtmlSection -Titre "Disques logiques" -Icone "02" -ContenuHtml (New-HtmlTable -Donnees $disques)

# --- Section : Services (avec pills colorees) ---
# On transforme le tableau de services pour avoir des pills colorees au lieu de texte brut
$servicesAvecPills = @()
foreach ($s in $servicesData) {
    $pillClass = switch ($s.Statut) {
        'Running'      { 'pill-ok' }
        'Stopped'      { 'pill-danger' }
        'NON INSTALLE' { 'pill-neutral' }
        default        { 'pill-warn' }
    }
    $servicesAvecPills += [PSCustomObject]@{
        Service = $s.Service
        Nom     = $s.Nom
        Statut  = "<span class='pill $pillClass'>$($s.Statut)</span>"
    }
}
# On contourne l'echappement HTML en construisant le tableau manuellement pour cette section
$sbServices = New-Object System.Text.StringBuilder
[void]$sbServices.Append('<table class="data-table"><thead><tr><th>Service</th><th>Nom systeme</th><th>Statut</th></tr></thead><tbody>')
foreach ($s in $servicesAvecPills) {
    [void]$sbServices.Append("<tr><td>$(ConvertTo-HtmlSafe $s.Service)</td><td>$(ConvertTo-HtmlSafe $s.Nom)</td><td>$($s.Statut)</td></tr>")
}
[void]$sbServices.Append('</tbody></table>')
$sectionServices = New-HtmlSection -Titre "Services critiques" -Icone "03" -ContenuHtml $sbServices.ToString()

# --- Section : Mises a jour ---
$sectionMajs = if ($majsData.Count -gt 0) {
    New-HtmlSection -Titre "5 dernieres mises a jour Windows" -Icone "04" -ContenuHtml (New-HtmlTable -Donnees $majsData)
} else {
    New-HtmlSection -Titre "Mises a jour Windows" -Icone "04" -ContenuHtml '<p class="empty">Historique des mises a jour non disponible.</p>'
}

# --- Section : Reseau ---
$sectionReseau = if ($reseauData.Count -gt 0) {
    New-HtmlSection -Titre "Interfaces reseau actives" -Icone "05" -ContenuHtml (New-HtmlTable -Donnees $reseauData)
} else {
    New-HtmlSection -Titre "Interfaces reseau actives" -Icone "05" -ContenuHtml '<p class="empty">Aucune interface active detectee.</p>'
}

$sections = @($sectionIdentite, $sectionDisques, $sectionServices, $sectionMajs, $sectionReseau)

# ============================================================
#   ASSEMBLAGE FINAL
# ============================================================

$html = New-DashboardHtml `
    -Titre "Diagnostic systeme" `
    -SousTitre "Etat de sante complet du poste de travail" `
    -CouleurTheme "#10b981" `
    -NomAction "DIAGNOSTIC" `
    -Cards $cards `
    -Sections $sections

# Ecriture du fichier
$html | Out-File -FilePath $cheminRapport -Encoding UTF8

Write-Host "[DIAGNOSTIC] Rapport HTML genere : $cheminRapport" -ForegroundColor Green
Write-Host "[DIAGNOSTIC] CPU=$($cpu.LoadPercentage)% | RAM=$ramPourcent% | Services=$servicesOk/$($servicesAVerifier.Count)" -ForegroundColor DarkGreen

# Ouverture dans le navigateur par defaut.
# Start-Process avec un fichier .html declenche l'association de fichier Windows
# (qui pointe vers Edge/Chrome/Firefox selon la configuration utilisateur).
Start-Process $cheminRapport