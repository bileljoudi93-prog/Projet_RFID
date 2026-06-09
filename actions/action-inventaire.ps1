<#
.SYNOPSIS
    Action INVENTAIRE - Genere un inventaire materiel (HTML + JSON).

.DESCRIPTION
    Version 2.0 : double sortie HTML (humain) et JSON (machine).

    DOUBLE USAGE :
      - HTML : fiche d'identite materielle pour le technicien.
        Ouvre automatiquement dans le navigateur par defaut.
      - JSON : format structure exploitable par des outils tiers
        (CMDB, API REST, base de donnees de parc, etc.).
        Conserve pour la Phase B (migration vers Raspberry Pi + API Flask).

    ARCHITECTURE :
      - Collecte unique dans un objet structure $inventaire
      - Export JSON via ConvertTo-Json (serialisation native)
      - Export HTML via le module commun Generate-HtmlReport.ps1
      - Aucune duplication de logique : un seul jeu de donnees, deux rendus.

.NOTES
    Projet  : Station de maintenance RFID - BTS CIEL E5
    Action  : INVENTAIRE
    Version : 2.0 (Phase A3 - double sortie HTML + JSON)
#>

param(
    [string]$DossierRapports = "C:\ProjetRFID\rapports"
)

# ============================================================
#   Chargement du module commun de generation HTML
# ============================================================

$cheminModule = Join-Path $PSScriptRoot "Generate-HtmlReport.ps1"
if (-not (Test-Path $cheminModule)) {
    Write-Host "[INVENTAIRE] ERREUR : module manquant : $cheminModule" -ForegroundColor Red
    exit 1
}
. $cheminModule

if (-not (Test-Path $DossierRapports)) {
    New-Item -ItemType Directory -Path $DossierRapports -Force | Out-Null
}

$horodatage  = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$cheminJson  = Join-Path $DossierRapports "inventaire_$horodatage.json"
$cheminHtml  = Join-Path $DossierRapports "inventaire_$horodatage.html"

Write-Host "[INVENTAIRE] Collecte des informations materielles..." -ForegroundColor Cyan

# ============================================================
#   COLLECTE STRUCTUREE (objet $inventaire)
# ============================================================

$infoOS   = Get-CimInstance Win32_OperatingSystem
$infoCS   = Get-CimInstance Win32_ComputerSystem
$infoBIOS = Get-CimInstance Win32_BIOS
$cpu      = Get-CimInstance Win32_Processor | Select-Object -First 1

# Construction d'un objet riche, hierarchique
$inventaire = [ordered]@{
    metadonnees = [ordered]@{
        date_inventaire = (Get-Date -Format "o")  # Format ISO 8601
        version_outil   = "2.0"
        operateur       = $env:USERNAME
    }
    identite = [ordered]@{
        nom_machine  = $env:COMPUTERNAME
        fabricant    = $infoCS.Manufacturer
        modele       = $infoCS.Model
        numero_serie = $infoBIOS.SerialNumber
        domaine      = $infoCS.Domain
    }
    systeme = [ordered]@{
        nom_os       = $infoOS.Caption
        version      = $infoOS.Version
        build        = $infoOS.BuildNumber
        architecture = $infoOS.OSArchitecture
        date_install = if ($infoOS.InstallDate) { $infoOS.InstallDate.ToString("o") } else { $null }
    }
    bios = [ordered]@{
        fabricant = $infoBIOS.Manufacturer
        version   = $infoBIOS.SMBIOSBIOSVersion
        date      = if ($infoBIOS.ReleaseDate) { $infoBIOS.ReleaseDate.ToString("o") } else { $null }
    }
    processeur = [ordered]@{
        modele           = $cpu.Name.Trim()
        fabricant        = $cpu.Manufacturer
        coeurs_physiques = $cpu.NumberOfCores
        coeurs_logiques  = $cpu.NumberOfLogicalProcessors
        frequence_mhz    = $cpu.MaxClockSpeed
        architecture     = $cpu.AddressWidth
    }
    memoire = [ordered]@{
        totale_go = [math]::Round($infoCS.TotalPhysicalMemory / 1GB, 2)
        barrettes = @()
    }
    disques           = @()
    interfaces_reseau = @()
}

# --- Barrettes de RAM ---
# Win32_PhysicalMemory.MemoryType : 26=DDR3, 24=DDR2, 20=DDR, 0=Inconnu
# Sur du materiel recent, MemoryType est souvent a 0 et SMBIOSMemoryType
# donne la vraie reponse. On preferera donc l'affichage textuel.
$typesMemoire = @{
    20 = 'DDR'; 21 = 'DDR2'; 24 = 'DDR3'; 26 = 'DDR4'; 34 = 'DDR5'
}
Get-CimInstance Win32_PhysicalMemory | ForEach-Object {
    $typeNum = [int]$_.SMBIOSMemoryType
    $typeLib = if ($typesMemoire.ContainsKey($typeNum)) { $typesMemoire[$typeNum] } else { "Type $typeNum" }

    $inventaire.memoire.barrettes += [ordered]@{
        emplacement   = $_.DeviceLocator
        capacite_go   = [math]::Round($_.Capacity / 1GB, 2)
        frequence_mhz = $_.Speed
        fabricant     = $_.Manufacturer
        type          = $typeLib
    }
}

# --- Disques physiques ---
Get-PhysicalDisk | ForEach-Object {
    $inventaire.disques += [ordered]@{
        modele       = $_.Model
        type_media   = $_.MediaType   # SSD ou HDD
        bus_type     = $_.BusType
        taille_go    = [math]::Round($_.Size / 1GB, 2)
        sante        = $_.HealthStatus
        numero_serie = $_.SerialNumber
    }
}

# --- Interfaces reseau ---
Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | ForEach-Object {
    $ip = (Get-NetIPAddress -InterfaceIndex $_.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).IPAddress
    $inventaire.interfaces_reseau += [ordered]@{
        nom          = $_.Name
        description  = $_.InterfaceDescription
        adresse_mac  = $_.MacAddress
        adresse_ip   = $ip
        vitesse_mbps = [math]::Round($_.LinkSpeed / 1MB, 0)
        statut       = $_.Status.ToString()
    }
}

Write-Host "[INVENTAIRE] $($inventaire.disques.Count) disque(s) | $($inventaire.memoire.barrettes.Count) barrette(s) RAM | $($inventaire.interfaces_reseau.Count) interface(s) reseau active(s)" -ForegroundColor DarkCyan

# ============================================================
#   EXPORT JSON (pour exploitation machine)
# ============================================================

$inventaire | ConvertTo-Json -Depth 6 | Out-File -FilePath $cheminJson -Encoding UTF8
Write-Host "[INVENTAIRE] Fichier JSON genere : $cheminJson" -ForegroundColor Cyan

# ============================================================
#   CONSTRUCTION DU DASHBOARD HTML
# ============================================================

Write-Host "[INVENTAIRE] Generation du dashboard HTML..." -ForegroundColor Cyan

# --- Cards principales (vue d'ensemble materielle) ---

$cardMachine = New-HtmlCard `
    -Icone "ID" `
    -Libelle "Identite materielle" `
    -Valeur $inventaire.identite.nom_machine `
    -SousValeur "$($inventaire.identite.fabricant) $($inventaire.identite.modele)" `
    -CouleurAccent "#06b6d4"

$cardCpu = New-HtmlCard `
    -Icone "CPU" `
    -Libelle "Processeur" `
    -Valeur "$($inventaire.processeur.coeurs_physiques) coeurs" `
    -SousValeur "$($inventaire.processeur.frequence_mhz) MHz - $($inventaire.processeur.coeurs_logiques) threads" `
    -CouleurAccent "#3b82f6"

# Calcul du nombre de barrettes pour le sous-libelle
$nbBarrettes = $inventaire.memoire.barrettes.Count
$libelleBarrettes = if ($nbBarrettes -le 1) { "$nbBarrettes barrette" } else { "$nbBarrettes barrettes" }
$cardRam = New-HtmlCard `
    -Icone "RAM" `
    -Libelle "Memoire installee" `
    -Valeur "$($inventaire.memoire.totale_go) Go" `
    -SousValeur $libelleBarrettes `
    -CouleurAccent "#8b5cf6"

$cardDisques = New-HtmlCard `
    -Icone "DSK" `
    -Libelle "Stockage" `
    -Valeur "$($inventaire.disques.Count) disque(s)" `
    -SousValeur "physiques detectes" `
    -CouleurAccent "#10b981"

$cardReseau = New-HtmlCard `
    -Icone "NET" `
    -Libelle "Interfaces reseau" `
    -Valeur "$($inventaire.interfaces_reseau.Count) active(s)" `
    -SousValeur "connexion(s) UP" `
    -CouleurAccent "#f59e0b"

$cards = @($cardMachine, $cardCpu, $cardRam, $cardDisques, $cardReseau)

# ============================================================
#   CONSTRUCTION DES SECTIONS DETAILLEES
# ============================================================

# --- Section : Identite (liste cle/valeur) ---
$identiteContenu = @"
<dl class="kv-list">
  <dt>Nom du poste</dt><dd>$(ConvertTo-HtmlSafe $inventaire.identite.nom_machine)</dd>
  <dt>Fabricant</dt><dd>$(ConvertTo-HtmlSafe $inventaire.identite.fabricant)</dd>
  <dt>Modele</dt><dd>$(ConvertTo-HtmlSafe $inventaire.identite.modele)</dd>
  <dt>Numero de serie</dt><dd>$(ConvertTo-HtmlSafe $inventaire.identite.numero_serie)</dd>
  <dt>Domaine</dt><dd>$(ConvertTo-HtmlSafe $inventaire.identite.domaine)</dd>
</dl>
"@
$sectionIdentite = New-HtmlSection -Titre "Identite de la machine" -Icone "01" -ContenuHtml $identiteContenu

# --- Section : Systeme d'exploitation ---
$dateInstall = if ($inventaire.systeme.date_install) {
    ([datetime]$inventaire.systeme.date_install).ToString('dd/MM/yyyy')
} else { 'inconnue' }

$systemeContenu = @"
<dl class="kv-list">
  <dt>Systeme</dt><dd>$(ConvertTo-HtmlSafe $inventaire.systeme.nom_os)</dd>
  <dt>Version</dt><dd>$(ConvertTo-HtmlSafe $inventaire.systeme.version)</dd>
  <dt>Build</dt><dd>$(ConvertTo-HtmlSafe $inventaire.systeme.build)</dd>
  <dt>Architecture</dt><dd>$(ConvertTo-HtmlSafe $inventaire.systeme.architecture)</dd>
  <dt>Date d'installation</dt><dd>$dateInstall</dd>
</dl>
"@
$sectionSysteme = New-HtmlSection -Titre "Systeme d'exploitation" -Icone "02" -ContenuHtml $systemeContenu

# --- Section : BIOS / Firmware ---
$dateBios = if ($inventaire.bios.date) {
    ([datetime]$inventaire.bios.date).ToString('dd/MM/yyyy')
} else { 'inconnue' }

$biosContenu = @"
<dl class="kv-list">
  <dt>Fabricant</dt><dd>$(ConvertTo-HtmlSafe $inventaire.bios.fabricant)</dd>
  <dt>Version</dt><dd>$(ConvertTo-HtmlSafe $inventaire.bios.version)</dd>
  <dt>Date</dt><dd>$dateBios</dd>
</dl>
"@
$sectionBios = New-HtmlSection -Titre "BIOS / UEFI" -Icone "03" -ContenuHtml $biosContenu

# --- Section : Processeur detaille ---
$cpuContenu = @"
<dl class="kv-list">
  <dt>Modele</dt><dd>$(ConvertTo-HtmlSafe $inventaire.processeur.modele)</dd>
  <dt>Fabricant</dt><dd>$(ConvertTo-HtmlSafe $inventaire.processeur.fabricant)</dd>
  <dt>Coeurs physiques</dt><dd>$($inventaire.processeur.coeurs_physiques)</dd>
  <dt>Coeurs logiques (threads)</dt><dd>$($inventaire.processeur.coeurs_logiques)</dd>
  <dt>Frequence max</dt><dd>$($inventaire.processeur.frequence_mhz) MHz</dd>
  <dt>Architecture</dt><dd>$($inventaire.processeur.architecture) bits</dd>
</dl>
"@
$sectionCpu = New-HtmlSection -Titre "Processeur" -Icone "04" -ContenuHtml $cpuContenu

# --- Section : Memoire (tableau des barrettes) ---
$sectionRam = if ($inventaire.memoire.barrettes.Count -gt 0) {
    # On convertit les hashtables ordonnees en PSCustomObject pour New-HtmlTable
    $barrettesAffichage = $inventaire.memoire.barrettes | ForEach-Object {
        [PSCustomObject]@{
            Emplacement = $_.emplacement
            Capacite    = "$($_.capacite_go) Go"
            Frequence   = "$($_.frequence_mhz) MHz"
            Type        = $_.type
            Fabricant   = $_.fabricant
        }
    }
    New-HtmlSection -Titre "Memoire vive (barrettes)" -Icone "05" -ContenuHtml (New-HtmlTable -Donnees $barrettesAffichage)
} else {
    New-HtmlSection -Titre "Memoire vive (barrettes)" -Icone "05" -ContenuHtml '<p class="empty">Aucune information de barrette disponible.</p>'
}

# --- Section : Disques physiques ---
$sectionDisques = if ($inventaire.disques.Count -gt 0) {
    $disquesAffichage = $inventaire.disques | ForEach-Object {
        [PSCustomObject]@{
            Modele     = $_.modele
            Type       = $_.type_media
            Bus        = $_.bus_type
            Taille     = "$($_.taille_go) Go"
            Sante      = $_.sante
        }
    }
    New-HtmlSection -Titre "Disques physiques" -Icone "06" -ContenuHtml (New-HtmlTable -Donnees $disquesAffichage)
} else {
    New-HtmlSection -Titre "Disques physiques" -Icone "06" -ContenuHtml '<p class="empty">Aucun disque physique detecte.</p>'
}

# --- Section : Reseau ---
$sectionReseau = if ($inventaire.interfaces_reseau.Count -gt 0) {
    $reseauAffichage = $inventaire.interfaces_reseau | ForEach-Object {
        [PSCustomObject]@{
            Interface  = $_.nom
            MAC        = $_.adresse_mac
            IP         = $_.adresse_ip
            Vitesse    = "$($_.vitesse_mbps) Mbps"
            Statut     = $_.statut
        }
    }
    New-HtmlSection -Titre "Interfaces reseau actives" -Icone "07" -ContenuHtml (New-HtmlTable -Donnees $reseauAffichage)
} else {
    New-HtmlSection -Titre "Interfaces reseau actives" -Icone "07" -ContenuHtml '<p class="empty">Aucune interface active.</p>'
}

# --- Section : Lien vers le JSON ---
$nomFichierJson = Split-Path $cheminJson -Leaf
$jsonContenu = @"
<p style="color: #cbd5e1; margin-bottom: 12px;">
  Un export JSON structure a egalement ete genere pour exploitation par des outils tiers
  (CMDB, API, base de parc).
</p>
<p style="color: #94a3b8; font-size: 13px; font-family: monospace;">
  $(ConvertTo-HtmlSafe $cheminJson)
</p>
"@
$sectionJson = New-HtmlSection -Titre "Export machine (JSON)" -Icone "08" -ContenuHtml $jsonContenu

$sections = @(
    $sectionIdentite,
    $sectionSysteme,
    $sectionBios,
    $sectionCpu,
    $sectionRam,
    $sectionDisques,
    $sectionReseau,
    $sectionJson
)

# ============================================================
#   ASSEMBLAGE FINAL
# ============================================================

$html = New-DashboardHtml `
    -Titre "Inventaire materiel" `
    -SousTitre "Fiche d'identite complete du poste de travail" `
    -CouleurTheme "#06b6d4" `
    -NomAction "INVENTAIRE" `
    -Cards $cards `
    -Sections $sections

$html | Out-File -FilePath $cheminHtml -Encoding UTF8

Write-Host "[INVENTAIRE] Rapport HTML genere : $cheminHtml" -ForegroundColor Cyan

# Ouverture dans le navigateur par defaut
Start-Process $cheminHtml