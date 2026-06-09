
<#
.SYNOPSIS
    Orchestrateur de la station de maintenance RFID.

.DESCRIPTION
    Service d'écoute du port série qui :
      1. Reçoit les messages structurés de l'ESP32
      2. Identifie l'action demandée (DIAGNOSTIC, INVENTAIRE, NETTOYAGE, VERROU, BOOT_EXTERNE)
      3. Exécute le script d'action correspondant en arrière-plan
      4. Journalise chaque événement dans un fichier CSV horodaté

    Le routage est table-driven : ajouter une action consiste à ajouter
    une entrée dans le dictionnaire $Routes et un script dans le dossier actions\.

.PARAMETER Port
    Nom du port COM de l'ESP32. Par défaut : COM7.

.PARAMETER VitesseBauds
    Vitesse série, doit matcher celle de l'ESP32. Par défaut : 115200.

.PARAMETER DossierProjet
    Racine du projet. Par défaut : C:\ProjetRFID.

.EXAMPLE
    .\ecoute-rfid.ps1 -Port COM7

.NOTES
    Auteur  : [à compléter]
    Projet  : Station de maintenance RFID - BTS CIEL E5
    Version : 1.1 (Jour 6 - ajout BOOT_EXTERNE)
#>

param(
    [string]$Port           = "COM7",
    [int]   $VitesseBauds   = 115200,
    [string]$DossierProjet  = "C:\ProjetRFID"
)

# === Configuration API ===
$ApiBaseUrl = "http://192.168.0.102:5000"
$ApiActive  = $true   # mettre $false pour desactiver l'envoi

# ============================================================
#   Configuration : routage des actions
# ============================================================

# Chaque code d'action mappe vers le script à exécuter.
# Pour ajouter une nouvelle action :
#   1. Déclarer le badge côté firmware ESP32 (liste_blanche[])
#   2. Créer le script PowerShell correspondant dans actions\
#   3. Ajouter une ligne ici
#   4. Ajouter une couleur dans le switch de Show-Evenement (optionnel)
$Routes = @{
    'DIAGNOSTIC'   = Join-Path $DossierProjet 'actions\action-diagnostic.ps1'
    'INVENTAIRE'   = Join-Path $DossierProjet 'actions\action-inventaire.ps1'
    'NETTOYAGE'    = Join-Path $DossierProjet 'actions\action-nettoyage.ps1'
    'VERROU'       = Join-Path $DossierProjet 'actions\action-verrou.ps1'
    'BOOT_EXTERNE' = Join-Path $DossierProjet 'actions\action-boot-externe.ps1'
}

# Chemin du fichier de log CSV (un par jour)
$DossierLogs = Join-Path $DossierProjet 'logs'
if (-not (Test-Path $DossierLogs)) {
    New-Item -ItemType Directory -Path $DossierLogs -Force | Out-Null
}
$FichierLog = Join-Path $DossierLogs ("journal_$(Get-Date -Format 'yyyy-MM-dd').csv")

# ============================================================
#   Fonctions utilitaires
# ============================================================

function Write-Banner {
    Write-Host ""
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "  Station de maintenance RFID - Orchestrateur" -ForegroundColor Cyan
    Write-Host "  Etape : Jour 6 - 5 actions integrees" -ForegroundColor Cyan
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "  Port      : $Port" -ForegroundColor Gray
    Write-Host "  Vitesse   : $VitesseBauds bauds" -ForegroundColor Gray
    Write-Host "  Journal   : $FichierLog" -ForegroundColor Gray
    Write-Host "  Actions   : $($Routes.Count) configurees" -ForegroundColor Gray
    Write-Host "  Arret     : Ctrl+C" -ForegroundColor Gray
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host ""
}

function ConvertFrom-MessageRfid {
    param([string]$Message)

    $Message = $Message.Trim()
    if ([string]::IsNullOrWhiteSpace($Message)) { return $null }

    $champs = $Message -split '\|'
    $resultat = [ordered]@{}

    foreach ($champ in $champs) {
        $parties = $champ -split ':', 2
        if ($parties.Count -eq 2) {
            $resultat[$parties[0].Trim()] = $parties[1].Trim()
        }
    }

    if ($resultat.Count -eq 0) { return $null }
    return [PSCustomObject]$resultat
}

<#
.SYNOPSIS
    Ajoute une ligne au journal CSV.

.DESCRIPTION
    Le fichier CSV utilise un en-tête fixe :
      DateHeure;Action;UID;Statut;Detail

    Si le fichier n'existe pas, il est créé avec l'en-tête.
    Sinon, on ajoute simplement la ligne.
#>

function Send-EventToApi {
    param([string]$Action, [string]$Uid, [string]$Statut, [string]$Detail = "")

    if (-not $ApiActive) { return }

    $body = @{
        uid     = $Uid
        action  = $Action
        statut  = $Statut
        machine = $env:COMPUTERNAME
        detail  = $Detail
    } | ConvertTo-Json -Compress

    try {
        Invoke-RestMethod -Uri "$ApiBaseUrl/events" `
                          -Method Post `
                          -Body $body `
                          -ContentType "application/json" `
                          -TimeoutSec 5 | Out-Null
    } catch {
        # Mode degrade : l'API est down, on continue en local (CSV seul)
        Write-Host "[API] Envoi echoue (mode degrade) : $($_.Exception.Message)" -ForegroundColor DarkYellow
    }
}


function Write-Journal {
    param([string]$Action, [string]$Uid, [string]$Statut, [string]$Detail = "")

    # 1. CSV local (inchange, garantie de tracabilite meme si Pi down)
    $ligne = [PSCustomObject]@{
        DateHeure = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        Action    = $Action
        UID       = $Uid
        Statut    = $Statut
        Detail    = $Detail
    }
    if (-not (Test-Path $FichierLog)) {
        $ligne | Export-Csv -Path $FichierLog -Delimiter ';' -NoTypeInformation -Encoding UTF8
    } else {
        $ligne | Export-Csv -Path $FichierLog -Delimiter ';' -NoTypeInformation -Encoding UTF8 -Append
    }

    # 2. API distante (mode degrade automatique si echec)
    Send-EventToApi -Action $Action -Uid $Uid -Statut $Statut -Detail $Detail
}

<#
.SYNOPSIS
    Exécute le script d'action correspondant en arrière-plan.

.DESCRIPTION
    Lance le script via Start-Process pour ne pas bloquer l'orchestrateur.
    Cela permet à l'écoute série de continuer pendant que l'action s'exécute.
#>
function Invoke-Action {
    param(
        [string]$NomAction,
        [string]$Uid
    )

    # L'action existe-t-elle dans la table de routage ?
    if (-not $Routes.ContainsKey($NomAction)) {
        Write-Host "[ROUTAGE] Action inconnue : $NomAction" -ForegroundColor Red
        Write-Journal -Action $NomAction -Uid $Uid -Statut "ERREUR" -Detail "Action non routee"
        return
    }

    $cheminScript = $Routes[$NomAction]

    # Le script existe-t-il sur le disque ?
    if (-not (Test-Path $cheminScript)) {
        Write-Host "[ROUTAGE] Script manquant : $cheminScript" -ForegroundColor Red
        Write-Journal -Action $NomAction -Uid $Uid -Statut "ERREUR" -Detail "Script absent"
        return
    }

    # Lancement en arriere-plan pour ne pas bloquer l'ecoute
    Write-Host "[EXEC] Lancement : $NomAction" -ForegroundColor Green
    try {
        Start-Process -FilePath "powershell.exe" `
                      -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$cheminScript`"" `
                      -WindowStyle Normal

        Write-Journal -Action $NomAction -Uid $Uid -Statut "EXECUTE" -Detail $cheminScript
    } catch {
        Write-Host "[EXEC] Echec de lancement : $_" -ForegroundColor Red
        Write-Journal -Action $NomAction -Uid $Uid -Statut "ERREUR" -Detail $_.Exception.Message
    }
}

function Show-Evenement {
    param(
        [string]$BrutMessage,
        [PSCustomObject]$Parsed
    )

    $horodatage = Get-Date -Format "HH:mm:ss"

    if ($Parsed.PSObject.Properties.Name -contains 'ACTION') {
        $action = $Parsed.ACTION
        $uid    = $Parsed.UID

        # Couleur d'affichage selon l'action
        # AJOUT v1.1 : BOOT_EXTERNE en rouge (action sensible)
        $couleur = switch ($action) {
            'DIAGNOSTIC'   { 'Green' }
            'INVENTAIRE'   { 'Cyan' }
            'NETTOYAGE'    { 'Yellow' }
            'VERROU'       { 'Magenta' }
            'BOOT_EXTERNE' { 'Red' }
            'REFUS'        { 'Red' }
            default        { 'White' }
        }

        Write-Host "[$horodatage] " -NoNewline -ForegroundColor Gray
        Write-Host "BADGE   " -NoNewline -ForegroundColor White
        Write-Host "Action=$action  " -NoNewline -ForegroundColor $couleur
        Write-Host "UID=$uid" -ForegroundColor White

        # Cas particulier : badge refuse → log mais pas d'action
        if ($action -eq 'REFUS') {
            Write-Host "[ALERTE] Badge non autorise tente d'acceder." -ForegroundColor Red
            Write-Journal -Action "REFUS" -Uid $uid -Statut "REFUSE" -Detail "Badge non autorise"
            return
        }

        # Routage vers le script d'action
        Invoke-Action -NomAction $action -Uid $uid
    }
    elseif ($Parsed.PSObject.Properties.Name -contains 'SYS') {
        Write-Host "[$horodatage] " -NoNewline -ForegroundColor Gray
        Write-Host "SYSTEME " -NoNewline -ForegroundColor White
        Write-Host "$BrutMessage" -ForegroundColor Cyan
        Write-Journal -Action "SYSTEME" -Uid "-" -Statut "INFO" -Detail $BrutMessage
    }
    else {
        Write-Host "[$horodatage] " -NoNewline -ForegroundColor Gray
        Write-Host "INCONNU " -NoNewline -ForegroundColor White
        Write-Host "$BrutMessage" -ForegroundColor DarkYellow
    }
}

# ============================================================
#   Programme principal
# ============================================================

Write-Banner

# Verification : le port existe-t-il ?
$portsDisponibles = [System.IO.Ports.SerialPort]::GetPortNames()
if ($Port -notin $portsDisponibles) {
    Write-Host "[ERREUR] Le port $Port n'est pas disponible." -ForegroundColor Red
    Write-Host "Ports detectes : $($portsDisponibles -join ', ')" -ForegroundColor Yellow
    Write-Host "Verifiez que l'ESP32 est branche et que l'Arduino IDE est ferme." -ForegroundColor Yellow
    exit 1
}

# Verification : tous les scripts d'action sont presents ?
$manquants = @()
foreach ($action in $Routes.Keys) {
    if (-not (Test-Path $Routes[$action])) {
        $manquants += "$action -> $($Routes[$action])"
    }
}
if ($manquants.Count -gt 0) {
    Write-Host "[ATTENTION] Scripts manquants :" -ForegroundColor Yellow
    $manquants | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
    Write-Host "L'orchestrateur va demarrer quand meme, mais ces actions echoueront." -ForegroundColor Yellow
    Write-Host ""
}

# Ouverture du port serie
$serie = New-Object System.IO.Ports.SerialPort $Port, $VitesseBauds, 'None', 8, 'One'
$serie.ReadTimeout = 500
$serie.NewLine     = "`n"
$serie.DtrEnable   = $true
$serie.RtsEnable   = $true

try {
    $serie.Open()
    Write-Host "[OK] Connexion au port $Port etablie." -ForegroundColor Green
    Write-Journal -Action "DEMARRAGE" -Uid "-" -Statut "OK" -Detail "Orchestrateur lance sur $Port"
    Write-Host "En attente de badges..." -ForegroundColor Gray
    Write-Host ""
}
catch {
    Write-Host "[ERREUR] Impossible d'ouvrir $Port : $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# Boucle principale
try {
    while ($true) {
        try {
            $ligne = $serie.ReadLine()
            if (-not [string]::IsNullOrWhiteSpace($ligne)) {
                $parsed = ConvertFrom-MessageRfid -Message $ligne
                if ($null -ne $parsed) {
                    Show-Evenement -BrutMessage $ligne -Parsed $parsed
                } else {
                    Write-Host "[?] Message non parsable : $ligne" -ForegroundColor DarkYellow
                }
            }
        }
        catch [System.TimeoutException] {
            Start-Sleep -Milliseconds 50
        }
    }
}
finally {
    if ($serie.IsOpen) {
        $serie.Close()
        Write-Journal -Action "ARRET" -Uid "-" -Statut "OK" -Detail "Orchestrateur arrete"
        Write-Host ""
        Write-Host "[INFO] Port $Port ferme proprement." -ForegroundColor Gray
    }
}