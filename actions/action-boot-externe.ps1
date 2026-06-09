<#
.SYNOPSIS
    Action BOOT_EXTERNE - Redemarre le PC vers le menu de boot UEFI.

.DESCRIPTION
    Permet de demarrer sur un support externe (cle USB Debian Live,
    outil de maintenance, etc.) via un badge RFID dedie.

    SECURITE : double garde-fou
      1. POPUP DE CONFIRMATION obligatoire avant action
      2. DELAI de 10 secondes apres confirmation (compte a rebours visible)

    MECANISME : utilise 'shutdown /r /fw /t 10' qui redemarre la machine
    et l'envoie directement dans le menu firmware UEFI. L'utilisateur
    choisit ensuite manuellement le media de boot (USB, reseau, etc.).
    C'est l'approche la moins invasive : aucune modification persistante
    de la configuration de demarrage.

    PRIVILEGES : l'option /fw exige des droits administrateur. Le script
    detecte le contexte et se reeleve via UAC si necessaire.

.NOTES
    Projet  : Station de maintenance RFID - BTS CIEL E5
    Action  : BOOT_EXTERNE
    Version : 1.0 (Phase A5)
#>

param(
    [string]$DossierRapports = "C:\ProjetRFID\rapports"
)

# ============================================================
#   Chargement du module commun (pour rapport HTML)
# ============================================================

$cheminModule = Join-Path $PSScriptRoot "Generate-HtmlReport.ps1"
if (-not (Test-Path $cheminModule)) {
    Write-Host "[BOOT_EXTERNE] ERREUR : module manquant : $cheminModule" -ForegroundColor Red
    exit 1
}
. $cheminModule

# Assembly Windows Forms pour la popup
Add-Type -AssemblyName System.Windows.Forms

if (-not (Test-Path $DossierRapports)) {
    New-Item -ItemType Directory -Path $DossierRapports -Force | Out-Null
}

$horodatage = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"

Write-Host ""
Write-Host "============================================" -ForegroundColor Red
Write-Host "  ACTION BOOT EXTERNE - Demande detectee" -ForegroundColor Red
Write-Host "============================================" -ForegroundColor Red

# ============================================================
#   ETAPE 1 : POPUP DE CONFIRMATION
# ============================================================

# Pourquoi une popup et pas une confirmation console :
# - Le script tourne en arriere-plan (lance par l'orchestrateur via Start-Process)
# - Une popup s'affiche au premier plan, force l'attention
# - Standardise l'experience pour un utilisateur non-tech (technicien terrain)

$titrePopup = "Station de maintenance RFID - CONFIRMATION REQUISE"
$messagePopup = @"
Vous avez declenche un REDEMARRAGE VERS LE MENU DE BOOT UEFI.

Ce qui va se passer :
  1. Le PC va redemarrer dans 10 secondes
  2. Vous arriverez sur le menu de demarrage du firmware
  3. Vous pourrez choisir une cle USB ou un autre media de boot

ATTENTION :
  - Toutes les applications ouvertes seront fermees
  - Le travail non sauvegarde sera perdu
  - Assurez-vous qu'une cle USB bootable est branchee

Voulez-vous CONTINUER ?
"@

# MessageBox.Show retourne une valeur DialogResult :
#   Yes / No / Cancel / OK / etc.
# Parametres : (texte, titre, boutons, icone, bouton par defaut)
# - YesNo               : 2 boutons OUI/NON
# - Warning             : icone triangle jaune
# - Button2             : NON est selectionne par defaut (securite)
$reponse = [System.Windows.Forms.MessageBox]::Show(
    $messagePopup,
    $titrePopup,
    [System.Windows.Forms.MessageBoxButtons]::YesNo,
    [System.Windows.Forms.MessageBoxIcon]::Warning,
    [System.Windows.Forms.MessageBoxDefaultButton]::Button2
)

# ============================================================
#   ETAPE 2 : TRAITEMENT DE LA REPONSE
# ============================================================

if ($reponse -ne [System.Windows.Forms.DialogResult]::Yes) {
    # ----------- ANNULATION -----------
    Write-Host "[BOOT_EXTERNE] Action ANNULEE par l'utilisateur." -ForegroundColor Yellow

    # Rapport HTML d'annulation (pour traçabilite en oral E5)
    $cheminRapport = Join-Path $DossierRapports "boot-externe_$horodatage.html"

    $cards = @(
        (New-HtmlCard -Icone "X" -Libelle "Resultat" -Valeur "ANNULE" -SousValeur "par l'utilisateur" -CouleurAccent "#94a3b8")
        (New-HtmlCard -Icone "OK" -Libelle "Etat machine" -Valeur "Inchangee" -SousValeur "aucune action effectuee" -CouleurAccent "#10b981")
    )

    $sectionInfo = New-HtmlSection -Titre "Detail de l'evenement" -Icone "01" -ContenuHtml @"
<dl class="kv-list">
  <dt>Horodatage</dt><dd>$horodatage</dd>
  <dt>Operateur</dt><dd>$(ConvertTo-HtmlSafe $env:USERNAME)</dd>
  <dt>Machine</dt><dd>$(ConvertTo-HtmlSafe $env:COMPUTERNAME)</dd>
  <dt>Action demandee</dt><dd>Redemarrage vers menu UEFI</dd>
  <dt>Decision</dt><dd><span class="pill pill-neutral">Refusee a la confirmation</span></dd>
</dl>
"@

    $html = New-DashboardHtml `
        -Titre "Boot externe - Annulation" `
        -SousTitre "L'utilisateur a refuse la confirmation" `
        -CouleurTheme "#94a3b8" `
        -NomAction "BOOT_EXTERNE" `
        -Cards $cards `
        -Sections @($sectionInfo)

    $html | Out-File -FilePath $cheminRapport -Encoding UTF8
    Start-Process $cheminRapport

    exit 0
}

# ----------- CONFIRMATION REÇUE -----------
Write-Host "[BOOT_EXTERNE] Confirmation utilisateur reçue." -ForegroundColor Green

# ============================================================
#   ETAPE 3 : VERIFICATION DES PRIVILEGES ADMINISTRATEUR
# ============================================================

# 'shutdown /r /fw' exige des droits admin pour acceder au firmware.
# On verifie le contexte courant et on se reeleve si necessaire.

function Test-EstAdmin {
    # Recupere l'identite Windows courante
    $identiteCourante = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    # Construit un principal pour interroger ses roles
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identiteCourante)
    # Test du role Administrateur
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-EstAdmin)) {
    Write-Host "[BOOT_EXTERNE] Droits admin requis - reelevation via UAC..." -ForegroundColor Yellow

    # Reelevation : on relance le meme script en mode admin
    # -Verb RunAs declenche le prompt UAC
    try {
        Start-Process powershell.exe `
            -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`"" `
            -Verb RunAs
        Write-Host "[BOOT_EXTERNE] Processus admin lance. Ce processus se termine." -ForegroundColor Gray
        exit 0
    } catch {
        # L'utilisateur a refuse l'UAC ou erreur technique
        Write-Host "[BOOT_EXTERNE] ECHEC reelevation : $($_.Exception.Message)" -ForegroundColor Red

        [System.Windows.Forms.MessageBox]::Show(
            "Le redemarrage UEFI necessite des droits administrateur.`n`nL'elevation UAC a ete refusee ou a echoue.`n`nAction annulee.",
            "Boot externe - Echec",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null

        exit 1
    }
}

# ============================================================
#   ETAPE 4 : COMPTE A REBOURS ET REDEMARRAGE
# ============================================================

Write-Host ""
Write-Host "============================================" -ForegroundColor Red
Write-Host "  REDEMARRAGE DANS 10 SECONDES" -ForegroundColor Red
Write-Host "  Ctrl+C pour annuler maintenant" -ForegroundColor Yellow
Write-Host "============================================" -ForegroundColor Red
Write-Host ""

# Compte a rebours visuel dans la console (en plus du compte a rebours
# integre a shutdown /t 10, ca double la visibilite)
for ($i = 5; $i -ge 1; $i--) {
    Write-Host "  T-$i seconde(s)..." -ForegroundColor Yellow
    Start-Sleep -Seconds 1
}

# ============================================================
#   ETAPE 5 : DECLENCHEMENT DU REDEMARRAGE UEFI
# ============================================================

# shutdown.exe est l'outil natif Windows. Parametres utilises :
#   /r   = redemarrer (et non eteindre)
#   /fw  = au prochain demarrage, entrer dans le firmware UEFI
#   /t 5 = delai de 5 secondes supplementaires avant le shutdown
# Cela laisse une derniere fenetre d'annulation : 'shutdown /a'

try {
    Write-Host "[BOOT_EXTERNE] Execution de shutdown /r /fw /t 5..." -ForegroundColor Red
    Start-Process -FilePath "shutdown.exe" -ArgumentList "/r /fw /t 5" -NoNewWindow -Wait

    Write-Host "[BOOT_EXTERNE] Commande executee. Le PC va redemarrer." -ForegroundColor Green

    # Note : si on arrive ici, le shutdown a ete planifie.
    # On NE peut PAS generer le rapport HTML maintenant car le PC s'eteint.
    # On laisse une trace dans la console (journalise par l'orchestrateur via le port serie)
}
catch {
    Write-Host "[BOOT_EXTERNE] ECHEC : $($_.Exception.Message)" -ForegroundColor Red

    [System.Windows.Forms.MessageBox]::Show(
        "Echec du redemarrage UEFI :`n`n$($_.Exception.Message)",
        "Boot externe - Erreur",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null

    exit 1
}