<#
.SYNOPSIS
    Module commun de generation de rapports HTML pour les actions RFID.

.DESCRIPTION
    Fournit des fonctions reutilisables pour produire des dashboards HTML
    autonomes (CSS inline, aucune dependance externe, fonctionne hors-ligne).

    Conçu selon le principe DRY : DIAGNOSTIC, INVENTAIRE et toute future
    action peuvent appeler ce module pour produire un rendu coherent.

    FONCTIONS EXPOSEES :
      - New-DashboardHtml : assemble un rapport HTML complet
      - Get-CouleurSeuil  : retourne une couleur selon un pourcentage et des seuils
      - New-HtmlCard      : construit le HTML d'une carte metrique
      - New-HtmlSection   : construit le HTML d'une section avec tableau ou contenu libre

.NOTES
    Projet : Station de maintenance RFID - BTS CIEL E5
    Type   : Module utilitaire (dot-sourcing depuis les actions)
    Usage  : . "$PSScriptRoot\Generate-HtmlReport.ps1"

    Compatibilite : PowerShell 5.1+ (Windows 10/11 natif)
#>

# ============================================================
#   Fonctions utilitaires de couleur
# ============================================================

<#
.SYNOPSIS
    Retourne une couleur CSS selon un pourcentage d'utilisation.

.DESCRIPTION
    Convention de seuils :
      - < 60%  : vert  (OK)
      - 60-80% : orange (attention)
      - > 80%  : rouge (critique)

    Utilisee pour les jauges de RAM, disque, charge CPU, etc.
#>
function Get-CouleurSeuil {
    param(
        [Parameter(Mandatory=$true)][double]$Pourcentage,
        [double]$SeuilAttention = 60,
        [double]$SeuilCritique  = 80
    )

    if ($Pourcentage -ge $SeuilCritique)  { return '#ef4444' }  # rouge
    if ($Pourcentage -ge $SeuilAttention) { return '#f59e0b' }  # orange
    return '#10b981'                                            # vert
}

<#
.SYNOPSIS
    Echappe les caracteres speciaux HTML.

.DESCRIPTION
    Securite minimale : evite qu'un nom de machine ou un chemin contenant
    < > & " puisse casser le rendu ou injecter du HTML.
#>
function ConvertTo-HtmlSafe {
    param([string]$Texte)

    if ([string]::IsNullOrEmpty($Texte)) { return "" }

    return $Texte `
        -replace '&', '&amp;' `
        -replace '<', '&lt;' `
        -replace '>', '&gt;' `
        -replace '"', '&quot;' `
        -replace "'", '&#39;'
}

# ============================================================
#   Constructeurs de fragments HTML
# ============================================================

<#
.SYNOPSIS
    Construit le HTML d'une carte metrique (KPI).

.DESCRIPTION
    Une "card" affiche une metrique unique avec :
      - une icone (emoji ou texte court)
      - un libelle
      - une valeur principale
      - une jauge optionnelle (pourcentage)
      - une couleur d'accent

.PARAMETER Icone
    Caractere ou emoji affiche en grand (ex: "RAM", "CPU", emoji disque).

.PARAMETER Libelle
    Texte descriptif sous l'icone.

.PARAMETER Valeur
    Valeur principale affichee en gros.

.PARAMETER SousValeur
    Texte secondaire en petit (ex: "12.5 / 16 Go").

.PARAMETER Pourcentage
    Si fourni, affiche une jauge horizontale colorée selon les seuils.

.PARAMETER CouleurAccent
    Couleur CSS pour la bordure gauche de la carte.
#>
function New-HtmlCard {
    param(
        [string]$Icone        = "",
        [string]$Libelle      = "",
        [string]$Valeur       = "",
        [string]$SousValeur   = "",
        [Nullable[double]]$Pourcentage = $null,
        [string]$CouleurAccent = "#3b82f6"
    )

    $libelleSafe    = ConvertTo-HtmlSafe $Libelle
    $valeurSafe     = ConvertTo-HtmlSafe $Valeur
    $sousValeurSafe = ConvertTo-HtmlSafe $SousValeur
    $iconeSafe      = ConvertTo-HtmlSafe $Icone

    # Jauge optionnelle
    $htmlJauge = ""
    if ($null -ne $Pourcentage) {
        $couleurJauge = Get-CouleurSeuil -Pourcentage $Pourcentage
        # Clamp entre 0 et 100 pour l'affichage
        $largeur = [Math]::Min([Math]::Max($Pourcentage, 0), 100)
        $htmlJauge = @"
        <div class="gauge-track">
          <div class="gauge-fill" style="width: $largeur%; background: $couleurJauge;"></div>
        </div>
        <div class="gauge-label">$Pourcentage % utilise</div>
"@
    }

    return @"
    <div class="card" style="border-left-color: $CouleurAccent;">
      <div class="card-icon" style="color: $CouleurAccent;">$iconeSafe</div>
      <div class="card-label">$libelleSafe</div>
      <div class="card-value">$valeurSafe</div>
      <div class="card-subvalue">$sousValeurSafe</div>
      $htmlJauge
    </div>
"@
}

<#
.SYNOPSIS
    Construit le HTML d'une section avec titre et contenu.

.PARAMETER Titre
    Titre de la section affiche en haut.

.PARAMETER Icone
    Icone decorative a cote du titre.

.PARAMETER ContenuHtml
    Contenu HTML deja forme (tableau, liste, paragraphe).
#>
function New-HtmlSection {
    param(
        [string]$Titre = "",
        [string]$Icone = "",
        [string]$ContenuHtml = ""
    )

    $titreSafe = ConvertTo-HtmlSafe $Titre
    $iconeSafe = ConvertTo-HtmlSafe $Icone

    return @"
    <section class="section">
      <h2 class="section-title">
        <span class="section-icon">$iconeSafe</span>
        $titreSafe
      </h2>
      <div class="section-content">
        $ContenuHtml
      </div>
    </section>
"@
}

<#
.SYNOPSIS
    Construit un tableau HTML a partir d'un tableau d'objets PowerShell.

.DESCRIPTION
    Conversion automatique : chaque propriete devient une colonne,
    chaque objet devient une ligne. Echappe les valeurs.

.PARAMETER Donnees
    Tableau d'objets (PSCustomObject ou hashtables).
#>
function New-HtmlTable {
    param(
        [Parameter(Mandatory=$true)]$Donnees
    )

    if ($null -eq $Donnees -or @($Donnees).Count -eq 0) {
        return '<p class="empty">Aucune donnee.</p>'
    }

    # Recupere les noms de colonnes du premier element
    $premier = @($Donnees)[0]
    $colonnes = @()
    if ($premier -is [hashtable] -or $premier -is [System.Collections.Specialized.OrderedDictionary]) {
        $colonnes = $premier.Keys
    } else {
        $colonnes = $premier.PSObject.Properties.Name
    }

    # Entete
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<table class="data-table"><thead><tr>')
    foreach ($col in $colonnes) {
        [void]$sb.Append('<th>')
        [void]$sb.Append((ConvertTo-HtmlSafe $col))
        [void]$sb.Append('</th>')
    }
    [void]$sb.Append('</tr></thead><tbody>')

    # Lignes
    foreach ($ligne in $Donnees) {
        [void]$sb.Append('<tr>')
        foreach ($col in $colonnes) {
            $valeur = if ($ligne -is [hashtable] -or $ligne -is [System.Collections.Specialized.OrderedDictionary]) {
                $ligne[$col]
            } else {
                $ligne.$col
            }
            [void]$sb.Append('<td>')
            [void]$sb.Append((ConvertTo-HtmlSafe ([string]$valeur)))
            [void]$sb.Append('</td>')
        }
        [void]$sb.Append('</tr>')
    }
    [void]$sb.Append('</tbody></table>')

    return $sb.ToString()
}

# ============================================================
#   Fonction principale : assemblage du dashboard complet
# ============================================================

<#
.SYNOPSIS
    Assemble un rapport HTML dashboard complet et autonome.

.DESCRIPTION
    Produit un fichier HTML standalone avec CSS inline.
    Aucune dependance externe : fonctionne hors-ligne, peut etre archive,
    envoye par mail, ou ouvert sur n'importe quel navigateur.

.PARAMETER Titre
    Titre principal du rapport.

.PARAMETER SousTitre
    Texte sous le titre (souvent la machine + date).

.PARAMETER CouleurTheme
    Couleur principale du theme (degrade d'entete).

.PARAMETER Cards
    Tableau de fragments HTML produits par New-HtmlCard.

.PARAMETER Sections
    Tableau de fragments HTML produits par New-HtmlSection.

.PARAMETER NomAction
    Code de l'action (DIAGNOSTIC, INVENTAIRE...). Affiche en badge.
#>
function New-DashboardHtml {
    param(
        [string]$Titre        = "Rapport",
        [string]$SousTitre    = "",
        [string]$CouleurTheme = "#3b82f6",
        [string]$NomAction    = "",
        [string[]]$Cards      = @(),
        [string[]]$Sections   = @()
    )

    $titreSafe     = ConvertTo-HtmlSafe $Titre
    $sousTitreSafe = ConvertTo-HtmlSafe $SousTitre
    $nomActionSafe = ConvertTo-HtmlSafe $NomAction
    $machineSafe   = ConvertTo-HtmlSafe $env:COMPUTERNAME
    $dateAffichage = (Get-Date -Format "dddd dd MMMM yyyy 'a' HH:mm:ss")

    $cardsHtml    = $Cards -join "`n"
    $sectionsHtml = $Sections -join "`n"

    # NOTE pour l'oral : on assemble le HTML par concatenation de fragments,
    # ce qui rend chaque sous-fonction testable independamment. Pattern
    # comparable au "composant" en frontend moderne (React, Vue).
    return @"
<!DOCTYPE html>
<html lang="fr">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>$titreSafe - $machineSafe</title>
<style>
  /* ========== RESET ========== */
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;
    background: linear-gradient(135deg, #0f172a 0%, #1e293b 100%);
    color: #e2e8f0;
    min-height: 100vh;
    padding: 24px;
    line-height: 1.5;
  }

  /* ========== LAYOUT ========== */
  .container { max-width: 1280px; margin: 0 auto; }

  /* ========== HEADER ========== */
  .header {
    background: linear-gradient(135deg, $CouleurTheme 0%, #1e40af 100%);
    border-radius: 16px;
    padding: 32px;
    margin-bottom: 24px;
    box-shadow: 0 10px 30px rgba(0,0,0,0.3);
    position: relative;
    overflow: hidden;
  }
  .header::before {
    content: '';
    position: absolute;
    top: -50%; right: -10%;
    width: 400px; height: 400px;
    background: radial-gradient(circle, rgba(255,255,255,0.1) 0%, transparent 70%);
    border-radius: 50%;
  }
  .header-content { position: relative; z-index: 1; }
  .header-badge {
    display: inline-block;
    background: rgba(255,255,255,0.2);
    backdrop-filter: blur(10px);
    padding: 6px 14px;
    border-radius: 999px;
    font-size: 12px;
    font-weight: 600;
    letter-spacing: 1px;
    margin-bottom: 12px;
    text-transform: uppercase;
  }
  .header h1 {
    font-size: 32px;
    font-weight: 700;
    color: #fff;
    margin-bottom: 8px;
  }
  .header .subtitle {
    color: rgba(255,255,255,0.85);
    font-size: 15px;
  }
  .header-meta {
    display: flex; gap: 24px;
    margin-top: 16px;
    color: rgba(255,255,255,0.9);
    font-size: 13px;
  }
  .header-meta div { display: flex; align-items: center; gap: 6px; }
  .header-meta .meta-label { opacity: 0.7; }

  /* ========== CARDS GRID ========== */
  .cards-grid {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(240px, 1fr));
    gap: 16px;
    margin-bottom: 24px;
  }
  .card {
    background: #1e293b;
    border: 1px solid #334155;
    border-left: 4px solid #3b82f6;
    border-radius: 12px;
    padding: 20px;
    transition: transform 0.2s, box-shadow 0.2s;
  }
  .card:hover {
    transform: translateY(-2px);
    box-shadow: 0 10px 25px rgba(0,0,0,0.4);
  }
  .card-icon {
    font-size: 13px;
    font-weight: 700;
    letter-spacing: 1px;
    text-transform: uppercase;
    margin-bottom: 8px;
  }
  .card-label {
    font-size: 12px;
    color: #94a3b8;
    text-transform: uppercase;
    letter-spacing: 0.5px;
    margin-bottom: 6px;
  }
  .card-value {
    font-size: 24px;
    font-weight: 700;
    color: #f1f5f9;
    margin-bottom: 4px;
  }
  .card-subvalue {
    font-size: 13px;
    color: #94a3b8;
  }

  /* ========== JAUGE ========== */
  .gauge-track {
    background: #0f172a;
    border-radius: 999px;
    height: 8px;
    margin-top: 12px;
    overflow: hidden;
  }
  .gauge-fill {
    height: 100%;
    border-radius: 999px;
    transition: width 0.6s ease-out;
  }
  .gauge-label {
    font-size: 11px;
    color: #94a3b8;
    margin-top: 6px;
    text-align: right;
  }

  /* ========== SECTIONS ========== */
  .section {
    background: #1e293b;
    border: 1px solid #334155;
    border-radius: 12px;
    padding: 24px;
    margin-bottom: 16px;
  }
  .section-title {
    font-size: 16px;
    font-weight: 600;
    color: #f1f5f9;
    margin-bottom: 16px;
    padding-bottom: 12px;
    border-bottom: 1px solid #334155;
    display: flex;
    align-items: center;
    gap: 10px;
  }
  .section-icon {
    color: $CouleurTheme;
    font-weight: 700;
    font-size: 12px;
    letter-spacing: 1px;
  }

  /* ========== TABLES ========== */
  .data-table {
    width: 100%;
    border-collapse: collapse;
    font-size: 14px;
  }
  .data-table th {
    text-align: left;
    padding: 10px 12px;
    color: #94a3b8;
    font-size: 11px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.5px;
    border-bottom: 1px solid #334155;
  }
  .data-table td {
    padding: 10px 12px;
    color: #cbd5e1;
    border-bottom: 1px solid #1e293b;
  }
  .data-table tr:hover td { background: rgba(59,130,246,0.05); }
  .empty { color: #64748b; font-style: italic; padding: 8px 0; }

  /* ========== KEY-VALUE LIST ========== */
  .kv-list { display: grid; grid-template-columns: 200px 1fr; gap: 8px 16px; }
  .kv-list dt { color: #94a3b8; font-size: 13px; }
  .kv-list dd { color: #f1f5f9; font-size: 14px; font-weight: 500; }

  /* ========== STATUS PILLS ========== */
  .pill {
    display: inline-block;
    padding: 3px 10px;
    border-radius: 999px;
    font-size: 11px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.5px;
  }
  .pill-ok       { background: rgba(16,185,129,0.15); color: #10b981; }
  .pill-warn     { background: rgba(245,158,11,0.15); color: #f59e0b; }
  .pill-danger   { background: rgba(239,68,68,0.15);  color: #ef4444; }
  .pill-neutral  { background: rgba(148,163,184,0.15);color: #94a3b8; }

  /* ========== FOOTER ========== */
  .footer {
    text-align: center;
    color: #64748b;
    font-size: 12px;
    margin-top: 32px;
    padding: 16px;
  }

  /* ========== IMPRESSION ========== */
  @media print {
    body { background: white; color: black; }
    .card, .section, .header { box-shadow: none; border: 1px solid #ddd; }
  }
</style>
</head>
<body>
  <div class="container">
    <header class="header">
      <div class="header-content">
        <div class="header-badge">$nomActionSafe</div>
        <h1>$titreSafe</h1>
        <div class="subtitle">$sousTitreSafe</div>
        <div class="header-meta">
          <div><span class="meta-label">Machine :</span> <strong>$machineSafe</strong></div>
          <div><span class="meta-label">Genere le :</span> <strong>$dateAffichage</strong></div>
          <div><span class="meta-label">Operateur :</span> <strong>$env:USERNAME</strong></div>
        </div>
      </div>
    </header>

    <div class="cards-grid">
      $cardsHtml
    </div>

    $sectionsHtml

    <footer class="footer">
      Station de maintenance RFID - BTS CIEL E5 - Rapport autonome (CSS inline, sans dependance)
    </footer>
  </div>
</body>
</html>
"@
}