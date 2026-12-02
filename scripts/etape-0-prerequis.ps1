# scripts/etape-0-prerequis.ps1 - verifie les outils et connecte la CLI GitHub (gh)
# Lancement : powershell -ExecutionPolicy Bypass -File .\scripts\etape-0-prerequis.ps1
$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
. "$Root\tools\tp4.ps1"
Start-Log "etape-0"

Show-Section "Etape 0 - Outils du TP"
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    Write-Host "Installation de la CLI GitHub (gh) avec Scoop..." -ForegroundColor Cyan
    & scoop install gh | Out-Host
    $env:Path = [Environment]::GetEnvironmentVariable("Path", "User") + ";" + [Environment]::GetEnvironmentVariable("Path", "Machine")
}
$tools = @(
    @("git", @("--version")), @("docker", @("version", "--format", "Docker {{.Server.Version}}")),
    @("kind", @("version")), @("kubectl", @("version", "--client")), @("helm", @("version", "--short")),
    @("gitleaks", @("version")), @("pre-commit", @("--version")), @("sops", @("--version", "--check-for-updates")),
    @("age", @("--version")), @("cosign", @("version")), @("syft", @("version")), @("trivy", @("--version")), @("gh", @("--version"))
)
$missing = @()
foreach ($t in $tools) {
    if (-not (Get-Command $t[0] -ErrorAction SilentlyContinue)) { $missing += $t[0]; continue }
    $out = @(& $t[0] @($t[1]) 2>&1 | ConvertTo-NativeText | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*[_/\\|.,`-]+' })
    $line = ($out | Where-Object { $_ -match '\d+\.\d+' } | Select-Object -First 1)
    Write-Host ("{0,-11} {1}" -f $t[0], ($line -replace '\s+', ' ').Trim())
}
if ($missing.Count -gt 0) { Stop-WithError ("outils manquants : " + ($missing -join ", ")) }
& docker info 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Stop-WithError "Docker ne repond pas : lance Docker Desktop puis relance ce script." }
Write-Host ""
Write-Host "Docker Desktop repond." -ForegroundColor Green

Show-Section "Etape 0 - Connexion de la CLI GitHub (gh)"
$status = (& gh auth status 2>&1 | ConvertTo-NativeText) -join "`n"
$needed = "repo,workflow,write:packages,read:packages,delete:packages"
if ($status -notmatch "Logged in") {
    Write-Host "Connexion a GitHub : un code va s'afficher, puis ton navigateur s'ouvre." -ForegroundColor Cyan
    Write-Host "Colle le code dans la page, valide, puis reviens ici." -ForegroundColor Cyan
    & gh auth login --hostname github.com --git-protocol https --web --scopes $needed
} elseif ($status -notmatch "write:packages") {
    Write-Host "Ajout des droits 'packages' (registre GHCR) a la session gh existante..." -ForegroundColor Cyan
    & gh auth refresh --hostname github.com --scopes $needed
}
$status = (& gh auth status 2>&1 | ConvertTo-NativeText)
Show-Text "gh auth status" (Hide-Token ($status -join "`n")).Split("`n")
if (($status -join " ") -notmatch "Logged in") { Stop-WithError "gh n'est pas connecte a GitHub." }
$null = Invoke-NativeOut gh @("repo", "view", $script:GhRepo, "--json", "nameWithOwner,visibility,url")
Save-Capture "E0_01_outils_et_gh"
Write-Host ""
Write-Host "Etape 0 terminee. Lance ensuite : powershell -ExecutionPolicy Bypass -File .\scripts\etape-1-secrets.ps1" -ForegroundColor Green
Stop-Transcript | Out-Null
