<#
.SYNOPSIS
    Action NETTOYAGE - Supprime les fichiers temporaires avec progression visible.

.DESCRIPTION
    Version 2.0 : progression temps reel + rapport HTML final.

    PHASES :
      1. MESURE : compte les fichiers et la taille totale a traiter
      2. SUPPRESSION : boucle avec Write-Progress (barre native PowerShell)
         - Chaque fichier est tente, les echecs (verrous) sont comptes
         - La barre affiche : dossier courant, fichier courant, pourcentage
      3. BILAN : dashboard HTML avec stats par dossier + total libere

    SECURITE : ne touche QUE aux dossiers de fichiers temporaires
    connus (Temp utilisateur, Temp systeme, LocalAppData\Temp).
    Aucun fichier utilisateur n'est cible.

.NOTES
    Projet  : Station de maintenance RFID - BTS CIEL E5
    Action  : NETTOYAGE
    Version : 2.0 (Phase A4 - progression + HTML)
#>

param(
    [string]$DossierRapports = "C:\ProjetRFID\rapports"
)

# ============================================================
#   Chargement du module commun de generation HTML
# ============================================================

$cheminModule = Join-Path $PSScriptRoot "Generate-HtmlReport.ps1"
if (-not (Test-Path $cheminModule)) {
    Write-Host "[NETTOYAGE] ERREUR : module manquant : $cheminModule" -ForegroundColor Red
    exit 1
}
. $cheminModule

if (-not (Test-Path $DossierRapports)) {
    New-Item -ItemType Directory -Path $DossierRapports -Force | Out-Null
}

$horodatage    = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
$cheminRapport = Join-Path $DossierRapports "nettoyage_$horodatage.html"

# Emplacements a nettoyer (uniquement dossiers TEMP officiels)
$emplacements = @(
    @{ Chemin = $env:TEMP;                Libelle = "Temp utilisateur" }
    @{ Chemin = "C:\Windows\Temp";        Libelle = "Temp systeme" }
    @{ Chemin = "$env:LOCALAPPDATA\Temp"; Libelle = "Temp local AppData" }
)

Write-Host ""
Write-Host "============================================" -ForegroundColor Yellow
Write-Host "  ACTION NETTOYAGE - Demarrage" -ForegroundColor Yellow
Write-Host "============================================" -ForegroundColor Yellow

# ============================================================
#   PHASE 1 : MESURE (pour pouvoir afficher un vrai pourcentage)
# ============================================================

Write-Host ""
Write-Host "[1/3] Analyse des dossiers temporaires..." -ForegroundColor Yellow

$totalFichiersAttendus = 0
$totalTailleAttendue   = 0

foreach ($emp in $emplacements) {
    if (-not (Test-Path $emp.Chemin)) {
        $emp.NbFichiers = 0
        $emp.TailleMo   = 0
        continue
    }

    # On recolte tous les fichiers une fois pour ne pas reparcourir 3 fois.
    # SilentlyContinue : certains sous-dossiers temp sont inaccessibles
    # (permission denied), on les ignore proprement.
    $fichiers = @(Get-ChildItem -Path $emp.Chemin -Recurse -File -Force -ErrorAction SilentlyContinue)
    $taille   = ($fichiers | Measure-Object -Property Length -Sum).Sum

    # On stocke directement dans la hashtable pour reutiliser en phase 2
    $emp.NbFichiers = $fichiers.Count
    $emp.TailleMo   = if ($taille) { [math]::Round($taille / 1MB, 2) } else { 0 }
    $emp.Fichiers   = $fichiers   # liste mise de cote pour la suppression

    $totalFichiersAttendus += $fichiers.Count
    $totalTailleAttendue   += $emp.TailleMo

    Write-Host "    $($emp.Libelle.PadRight(25)) : $($fichiers.Count) fichier(s), $($emp.TailleMo) Mo" -ForegroundColor Gray
}

Write-Host "    -------------------------------------------" -ForegroundColor DarkGray
Write-Host "    TOTAL                    : $totalFichiersAttendus fichier(s), $totalTailleAttendue Mo" -ForegroundColor White

if ($totalFichiersAttendus -eq 0) {
    Write-Host ""
    Write-Host "[INFO] Aucun fichier a nettoyer." -ForegroundColor Green

    # On genere quand meme un rapport HTML "rien a faire"
    # pour rester coherent avec les autres actions
    $cards = @(
        (New-HtmlCard -Icone "OK" -Libelle "Resultat" -Valeur "Deja propre" -SousValeur "Aucun fichier temporaire" -CouleurAccent "#10b981")
    )
    $sectionInfo = New-HtmlSection -Titre "Etat" -Icone "01" -ContenuHtml '<p style="color:#cbd5e1;">Les dossiers temporaires sont deja vides au moment du nettoyage.</p>'

    $html = New-DashboardHtml `
        -Titre "Rapport de nettoyage" `
        -SousTitre "Aucune action necessaire" `
        -CouleurTheme "#f59e0b" `
        -NomAction "NETTOYAGE" `
        -Cards $cards `
        -Sections @($sectionInfo)

    $html | Out-File -FilePath $cheminRapport -Encoding UTF8
    Start-Process $cheminRapport
    exit 0
}

# ============================================================
#   PHASE 2 : SUPPRESSION AVEC BARRE DE PROGRESSION
# ============================================================

Write-Host ""
Write-Host "[2/3] Suppression en cours..." -ForegroundColor Yellow
Write-Host ""

$totalSupprimes = 0
$totalIgnores   = 0
$totalLibereMo  = 0
$indexGlobal    = 0
$debut          = Get-Date

foreach ($emp in $emplacements) {
    if ($emp.NbFichiers -eq 0) { continue }

    $supprimesLocal = 0
    $ignoresLocal   = 0
    $tailleLibereeLocal = 0

    foreach ($fichier in $emp.Fichiers) {
        $indexGlobal++

        # Mise a jour de la barre tous les 10 fichiers (pour ne pas ralentir la boucle)
        # Write-Progress est l'API native PowerShell : Windows affiche une vraie
        # barre en haut de la console, comparable a celle d'un installeur.
        if ($indexGlobal % 10 -eq 0 -or $indexGlobal -eq $totalFichiersAttendus) {
            $pourcent = [math]::Min(100, [math]::Round(($indexGlobal / $totalFichiersAttendus) * 100, 1))
            Write-Progress `
                -Activity "Nettoyage des fichiers temporaires" `
                -Status "$($emp.Libelle) - fichier $indexGlobal / $totalFichiersAttendus" `
                -CurrentOperation $fichier.Name `
                -PercentComplete $pourcent
        }

        # On capture la taille AVANT suppression pour le bilan
        $tailleFichier = $fichier.Length

        try {
            Remove-Item -Path $fichier.FullName -Force -ErrorAction Stop
            $supprimesLocal++
            $tailleLibereeLocal += $tailleFichier
        } catch {
            # Fichier verrouille (en cours d'utilisation) : on ignore proprement
            $ignoresLocal++
        }
    }

    # Stockage des resultats locaux pour le rapport
    $emp.Supprimes    = $supprimesLocal
    $emp.Ignores      = $ignoresLocal
    $emp.LibereMo     = [math]::Round($tailleLibereeLocal / 1MB, 2)

    $totalSupprimes  += $supprimesLocal
    $totalIgnores    += $ignoresLocal
    $totalLibereMo   += $emp.LibereMo

    Write-Host "    $($emp.Libelle.PadRight(25)) : $supprimesLocal supprime(s), $ignoresLocal ignore(s), $($emp.LibereMo) Mo liberes" -ForegroundColor DarkYellow
}

# Fermeture explicite de la barre de progression
Write-Progress -Activity "Nettoyage des fichiers temporaires" -Completed

$duree = (Get-Date) - $debut
$dureeSecondes = [math]::Round($duree.TotalSeconds, 1)

# ============================================================
#   PHASE 3 : RAPPORT HTML
# ============================================================

Write-Host ""
Write-Host "[3/3] Generation du rapport HTML..." -ForegroundColor Yellow

# --- Cards principales ---

$cardLibere = New-HtmlCard `
    -Icone "MO" `
    -Libelle "Espace libere" `
    -Valeur "$totalLibereMo Mo" `
    -SousValeur "sur les disques" `
    -CouleurAccent "#10b981"

$cardSupprimes = New-HtmlCard `
    -Icone "OK" `
    -Libelle "Fichiers supprimes" `
    -Valeur "$totalSupprimes" `
    -SousValeur "sur $totalFichiersAttendus traites" `
    -CouleurAccent "#3b82f6"

$cardIgnores = New-HtmlCard `
    -Icone "!!" `
    -Libelle "Fichiers ignores" `
    -Valeur "$totalIgnores" `
    -SousValeur "verrouilles ou inaccessibles" `
    -CouleurAccent "#f59e0b"

$cardDuree = New-HtmlCard `
    -Icone "TM" `
    -Libelle "Duree" `
    -Valeur "$dureeSecondes s" `
    -SousValeur "temps d'execution" `
    -CouleurAccent "#8b5cf6"

# Taux de reussite
$tauxReussite = if ($totalFichiersAttendus -gt 0) {
    [math]::Round(($totalSupprimes / $totalFichiersAttendus) * 100, 1)
} else { 0 }

$cardTaux = New-HtmlCard `
    -Icone "%" `
    -Libelle "Taux de reussite" `
    -Valeur "$tauxReussite %" `
    -SousValeur "fichiers traites avec succes" `
    -Pourcentage $tauxReussite `
    -CouleurAccent "#06b6d4"

$cards = @($cardLibere, $cardSupprimes, $cardIgnores, $cardDuree, $cardTaux)

# --- Section : bilan par dossier (tableau) ---

$detailParDossier = @()
foreach ($emp in $emplacements) {
    $detailParDossier += [PSCustomObject]@{
        Dossier      = $emp.Libelle
        Chemin       = $emp.Chemin
        Fichiers     = $emp.NbFichiers
        Supprimes    = $emp.Supprimes
        Ignores      = $emp.Ignores
        LibereMo     = "$($emp.LibereMo) Mo"
    }
}

$sectionDetail = New-HtmlSection `
    -Titre "Detail par emplacement" `
    -Icone "01" `
    -ContenuHtml (New-HtmlTable -Donnees $detailParDossier)

# --- Section : explication des fichiers ignores ---

$sectionExplication = New-HtmlSection `
    -Titre "A propos des fichiers ignores" `
    -Icone "02" `
    -ContenuHtml @"
<p style="color: #cbd5e1; margin-bottom: 8px;">
  Les <strong style="color:#f59e0b;">$totalIgnores fichier(s) ignore(s)</strong>
  sont en cours d'utilisation par Windows ou par une application active
  (navigateur, antivirus, mise a jour systeme, etc.).
</p>
<p style="color: #cbd5e1;">
  Ce comportement est normal et attendu : Windows verrouille ces fichiers pour
  garantir l'integrite du systeme. Un nouveau nettoyage apres redemarrage
  permettrait de supprimer la plupart d'entre eux.
</p>
"@

# --- Section : portee du nettoyage (justification securite) ---

$portees = $emplacements | ForEach-Object {
    [PSCustomObject]@{
        Emplacement = $_.Libelle
        Chemin      = $_.Chemin
        Type        = "Dossier temporaire systeme"
    }
}

$sectionPortee = New-HtmlSection `
    -Titre "Perimetre du nettoyage" `
    -Icone "03" `
    -ContenuHtml @"
<p style="color: #cbd5e1; margin-bottom: 12px;">
  Le nettoyage agit <strong style="color:#10b981;">uniquement</strong> sur les
  dossiers temporaires officiels du systeme. Aucun fichier utilisateur
  (documents, telechargements, projets) n'est cible.
</p>
$(New-HtmlTable -Donnees $portees)
"@

$sections = @($sectionDetail, $sectionExplication, $sectionPortee)

# ============================================================
#   ASSEMBLAGE FINAL
# ============================================================

$html = New-DashboardHtml `
    -Titre "Rapport de nettoyage" `
    -SousTitre "Suppression des fichiers temporaires - bilan complet" `
    -CouleurTheme "#f59e0b" `
    -NomAction "NETTOYAGE" `
    -Cards $cards `
    -Sections $sections

$html | Out-File -FilePath $cheminRapport -Encoding UTF8

Write-Host ""
Write-Host "============================================" -ForegroundColor Yellow
Write-Host "  NETTOYAGE TERMINE" -ForegroundColor Yellow
Write-Host "============================================" -ForegroundColor Yellow
Write-Host "  Espace libere    : $totalLibereMo Mo" -ForegroundColor Green
Write-Host "  Fichiers traites : $totalSupprimes / $totalFichiersAttendus" -ForegroundColor White
Write-Host "  Fichiers ignores : $totalIgnores" -ForegroundColor DarkYellow
Write-Host "  Duree            : $dureeSecondes secondes" -ForegroundColor Gray
Write-Host "  Rapport HTML     : $cheminRapport" -ForegroundColor Cyan
Write-Host ""

# Ouverture du rapport dans le navigateur par defaut
Start-Process $cheminRapport