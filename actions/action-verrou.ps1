<#
.SYNOPSIS
    Action VERROU - Verrouille la session Windows.

.DESCRIPTION
    Verrouille immediatement la session de l'utilisateur courant.
    Equivalent du raccourci Windows+L, mais declenche par badge RFID.

    Cas d'usage : le technicien quitte le poste, badge → session
    verrouillee, log horodate de l'evenement.

.NOTES
    Projet : Station de maintenance RFID - BTS CIEL E5
    Action : VERROU
#>

Write-Host "[VERROU] Verrouillage de la session demande..." -ForegroundColor Magenta

# Petite pause pour laisser le temps a PowerShell d'afficher le message
Start-Sleep -Milliseconds 300

# Appel de l'API Windows native pour verrouiller la session
# user32.dll fournit la fonction LockWorkStation()
$signature = @"
[DllImport("user32.dll", SetLastError = true)]
public static extern bool LockWorkStation();
"@

$lockApi = Add-Type -MemberDefinition $signature -Name "Win32LockWorkstation" -Namespace "Win32Functions" -PassThru
$resultat = $lockApi::LockWorkStation()

if ($resultat) {
    Write-Host "[VERROU] Session verrouillee avec succes." -ForegroundColor DarkMagenta
} else {
    Write-Host "[VERROU] Echec du verrouillage." -ForegroundColor Red
}