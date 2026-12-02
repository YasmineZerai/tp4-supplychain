# scripts/tout-lancer.ps1 - enchaine les etapes 1 a 4 du TP4 et s'arrete a la premiere erreur
# Lancement : powershell -ExecutionPolicy Bypass -File .\scripts\tout-lancer.ps1
# Optionnel : -A 2 pour reprendre a partir de l'etape 2 (ou 3, 4)
param([int]$A = 1)
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
$etapes = @("etape-1-secrets.ps1", "etape-2-iac.ps1", "etape-3-signature.ps1", "etape-4-kyverno.ps1")
$debut = Get-Date
for ($i = $A; $i -le 4; $i++) {
    $s = $etapes[$i - 1]
    Write-Host ""
    Write-Host ("#" * 78) -ForegroundColor Magenta
    Write-Host "  Lancement de $s" -ForegroundColor Magenta
    Write-Host ("#" * 78) -ForegroundColor Magenta
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $s)
    if ($LASTEXITCODE -ne 0) {
        Write-Host ""
        Write-Host "ARRET : $s a echoue (code $LASTEXITCODE). Journal : docs\logs\" -ForegroundColor Red
        Write-Host "Pour reprendre ensuite a cette etape : powershell -ExecutionPolicy Bypass -File .\scripts\tout-lancer.ps1 -A $i" -ForegroundColor Red
        exit 1
    }
}
Write-Host ""
Write-Host ("TP4 termine : etapes 1 a 4 et tests T1 a T4 executes en {0:N0} minutes. Captures : docs\captures" -f ((Get-Date) - $debut).TotalMinutes) -ForegroundColor Green
