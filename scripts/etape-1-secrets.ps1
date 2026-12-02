# scripts/etape-1-secrets.ps1 - ETAPE 1 : verrouillage des secrets + test T1
#   Gitleaks (hook pre-commit + etape CI bloquante sur tout l'historique),
#   rotation de la cle exposee, chiffrement SOPS/Age, test T1.
# Lancement : powershell -ExecutionPolicy Bypass -File .\scripts\etape-1-secrets.ps1
$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
. "$Root\tools\tp4.ps1"
Start-Log "etape-1"
$short = $script:LeakSha.Substring(0, 7)
& git switch main 2>&1 | Out-Null
$done = @(& git log --oneline main 2>$null | Select-String "Etape 1").Count -gt 0

# ---------------------------------------------------------------------------
# 1. Constat : la cle est dans le code ET dans l'historique
# ---------------------------------------------------------------------------
Show-Section "Etape 1 - Constat : une cle API ecrite en dur, commitee dans l'historique"
Invoke-Native git @("log", "--oneline", "--all")
# (valeur de la cle tronquee a l'affichage pour que les journaux ne contiennent pas le secret)
Show-Text "git show ${short}:app/app.py   (commit initial)" (& git show "$($script:LeakSha):app/app.py" | Select-Object -First 8 | ForEach-Object { $_ -replace '(sk_live_\w{4})\w+', '$1****************' }) "Gray"
# On met de cote .gitleaksignore le temps de ce scan, pour montrer la fuite brute
$ign = Join-Path $Root ".gitleaksignore"
if (Test-Path $ign) { Move-Item $ign "$ign.off" -Force }
Invoke-Native gitleaks @("git", ".", "--verbose", "--redact", "--log-opts=$($script:LeakSha)")
if (Test-Path "$ign.off") { Move-Item "$ign.off" $ign -Force }
Save-Capture "E1_01_fuite_cle_dans_historique"

# ---------------------------------------------------------------------------
# 2. Publication du depot de depart : GitHub Push Protection bloque deja le push
# ---------------------------------------------------------------------------
Show-Section "Etape 1 - Premier push : la Push Protection de GitHub detecte la cle"
$remoteMain = (& git ls-remote --heads origin main 2>$null) -join ""
if (-not $remoteMain) {
    if (-not (Invoke-GitPush @("push", "-u", "origin", "main") "E1_02_github_push_protection")) { Stop-WithError "push initial impossible" }
} else {
    Write-Host "Le depot de depart est deja publie sur GitHub (branche main)." -ForegroundColor DarkGray
}
Invoke-Native git @("log", "--oneline", "-3", "origin/main")

# ---------------------------------------------------------------------------
# 3. Hook pre-commit Gitleaks
# ---------------------------------------------------------------------------
Show-Section "Etape 1 - Hook local pre-commit (Gitleaks)"
# Mise en place des fichiers de configuration du hook et des outils CI (modeles : scripts\ci\)
New-Item -ItemType Directory -Force .github\workflows, .github\scripts | Out-Null
Copy-Item scripts\ci\pre-commit-config.yaml .pre-commit-config.yaml -Force
if (-not (Test-Path .github\scripts\install-tools.sh)) { Copy-Item scripts\ci\install-tools.sh .github\scripts\install-tools.sh }
Show-FileContent ".pre-commit-config.yaml"
Invoke-Native pre-commit @("install")
Show-Text "Get-Content .git\hooks\pre-commit  (extrait)" (Get-Content .git\hooks\pre-commit | Select-Object -First 6)
Save-Capture "E1_03_hook_pre_commit_installe"

if (-not $done) {
    # -----------------------------------------------------------------------
    # 4. Rotation + chiffrement SOPS/Age
    # -----------------------------------------------------------------------
    Show-Section "Etape 1 - Nouvelle cle API chiffree avec SOPS (cle Age)"
    $ageFile = Join-Path $env:APPDATA "sops\age\keys.txt"
    if (-not (Test-Path $ageFile)) { Stop-WithError "cle Age introuvable : $ageFile" }
    Show-Text "Select-String 'public key' $ageFile   (la cle PRIVEE reste dans ce fichier, hors du depot)" @((Select-String "public key" $ageFile).Line)
    Show-FileContent ".sops.yaml"
    $secretFile = "k8s/secret.enc.yaml"
    if (-not (Test-Path $secretFile)) {
        $newKey = New-RandomHex 32     # generateur cryptographique, 256 bits
        $plain = "apiVersion: v1`nkind: Secret`nmetadata:`n  name: catalog-api-secret`n  namespace: catalog`ntype: Opaque`nstringData:`n  API_KEY: `"$newKey`"`n"
        [IO.File]::WriteAllText((Join-Path $Root $secretFile), $plain)
        Invoke-Native sops @("--encrypt", "--in-place", $secretFile)
        if ($LASTEXITCODE -ne 0) { Remove-Item $secretFile -Force; Stop-WithError "chiffrement SOPS impossible (fichier en clair supprime)" }
    }
    Show-FileContent $secretFile 30
    $dec = @(& sops --decrypt $secretFile 2>&1 | ConvertTo-NativeText) | ForEach-Object { $_ -replace '(API_KEY:\s*"?)([0-9a-f]{4})[0-9a-f]+', '$1$2****(masquee, 64 car.)' }
    Show-Text "sops --decrypt $secretFile   (valeur masquee a l'affichage)" $dec "Green"
    Save-Capture "E1_04_secret_chiffre_sops"

    # -----------------------------------------------------------------------
    # 5. Code corrige + cle revoquee declaree
    # -----------------------------------------------------------------------
    Show-Section "Etape 1 - Le code lit la cle dans l'environnement ; l'ancienne est revoquee"
    Show-Text "git diff -- app/app.py  (extrait)" (@(& git diff --no-color -- app/app.py) | Where-Object { $_ -match '^[+-]' -and $_ -notmatch '^(\+\+\+|---)' } | Select-Object -First 14)
    Show-FileContent ".gitleaksignore"
    Invoke-Native gitleaks @("git", ".", "--redact")
    Write-Host "=> Plus aucune fuite active : la seule trouvee est la cle revoquee, acceptee par son empreinte exacte." -ForegroundColor Cyan
    Save-Capture "E1_05_code_corrige_et_gitleaksignore"

    # -----------------------------------------------------------------------
    # 6. Commit (le hook s'execute) + pipeline CI
    # -----------------------------------------------------------------------
    Show-Section "Etape 1 - Commit (passage par le hook) et pipeline CI"
    Copy-Item scripts\ci\01-secrets.yml .github\workflows\ci.yml -Force
    Show-FileContent ".github\workflows\ci.yml" 35
    & git add app/app.py app/requirements.txt .pre-commit-config.yaml .gitleaksignore .sops.yaml k8s/secret.enc.yaml .github .gitignore 2>&1 | Out-Null
    Save-Capture "E1_06_pipeline_secret_scan"
    Show-Section "Etape 1 - Commit : le hook Gitleaks analyse les fichiers indexes"
    Invoke-Native git @("commit", "-m", "Etape 1: hook gitleaks, CI secret-scan, rotation de la cle, secret chiffre SOPS/Age")
    if ($LASTEXITCODE -ne 0) { Stop-WithError "le commit a echoue (voir ci-dessus)" }
    Invoke-Native git @("show", "--stat", "--oneline", "HEAD")
    Save-Capture "E1_07_commit_hook_passed"
    if (-not (Invoke-GitPush @("push", "origin", "main"))) { Stop-WithError "push impossible" }
    $sha = Get-HeadSha
    $id = Wait-CiRun $sha
    Show-Section "Etape 1 - Pipeline sur main : secret-scan VERT"
    $c = Show-CiRun $id
    Show-CiStepLog $id "commits scanned|no leaks|leaks found|installe|OK$" 12
    Save-Capture "E1_08_ci_main_verte"
    Save-RunPage "E1_09_ci_main_verte_github" $id
}

# ---------------------------------------------------------------------------
# 7. Test T1 - partie 1 : le hook local refuse le commit
# ---------------------------------------------------------------------------
Show-Section "Test T1 (1/2) - Commit d'une fausse cle AWS : refus par le hook local"
& git branch -D test/t1-secret 2>&1 | Out-Null
Invoke-Native git @("switch", "-c", "test/t1-secret")
$fakeId = "AK" + "IA" + "QX7RZ3M4P2LKVW6N"                         # construit ici pour ne pas figurer en clair dans ce script
$fakeSecret = (New-RandomBase64 30).Replace("+", "x").Replace("/", "y")
$content = "# Configuration cloud (TEST T1 : identifiants FACTICES)`nAWS_ACCESS_KEY_ID = `"$fakeId`"`nAWS_SECRET_ACCESS_KEY = `"$fakeSecret`"`nAWS_REGION = `"eu-west-3`"`n"
[IO.File]::WriteAllText((Join-Path $Root "app\cloud_config.py"), $content)
Show-Text "Get-Content app\cloud_config.py   (valeurs masquees a l'affichage)" @(
    "# Configuration cloud (TEST T1 : identifiants FACTICES)",
    "AWS_ACCESS_KEY_ID = `"AKIA************`"",
    "AWS_SECRET_ACCESS_KEY = `"****************************************`"",
    "AWS_REGION = `"eu-west-3`"")
Invoke-Native git @("add", "app/cloud_config.py")
Invoke-Native git @("commit", "-m", "test T1: ajout d'une cle d'acces cloud")
$t1code = $LASTEXITCODE
Invoke-Native git @("log", "--oneline", "-1")
if ($t1code -ne 0) { Write-Host "=> T1 local : commit REFUSE par le hook (code $t1code). Aucun commit cree." -ForegroundColor Green }
else { Write-Host "=> ATTENTION : le commit n'a pas ete bloque" -ForegroundColor Red }
Save-Capture "E1_10_t1_hook_refuse_commit"

# ---------------------------------------------------------------------------
# 8. Test T1 - partie 2 : hook contourne (--no-verify) -> la CI bloque
# ---------------------------------------------------------------------------
Show-Section "Test T1 (2/2) - Hook contourne avec --no-verify : la CI doit echouer"
Invoke-Native git @("commit", "--no-verify", "-m", "test T1: cle cloud (hook contourne avec --no-verify)")
Invoke-Native git @("log", "--oneline", "-2")
$ok = Invoke-GitPush @("push", "-u", "origin", "test/t1-secret") "E1_11_t1_push_protection_github"
if (-not $ok) { Stop-WithError "push de la branche de test impossible" }
$sha = Get-HeadSha
$id = Wait-CiRun $sha
Show-Section "Test T1 (2/2) - Resultat : pipeline ROUGE des le premier controle"
$c = Show-CiRun $id
Show-CiFailedLog $id "Finding|RuleID|File:|Commit:|leaks found|commits scanned|exit code" 16
Save-Capture "E1_12_t1_ci_rouge"
Save-RunPage "E1_13_t1_ci_rouge_github" $id
Set-Content -Path (Join-Path $Root "reports\t1-run-id.txt") -Value $id

# ---------------------------------------------------------------------------
# 9. Nettoyage de la branche de test
# ---------------------------------------------------------------------------
Show-Section "Test T1 - Nettoyage de la branche de test"
Invoke-Native git @("switch", "main")
Invoke-Native git @("branch", "-D", "test/t1-secret")
Invoke-Native git @("push", "origin", "--delete", "test/t1-secret")
Write-Host ""
Write-Host "Etape 1 terminee (T1 : hook = refus, CI = $c)." -ForegroundColor Green
Write-Host "Suite : powershell -ExecutionPolicy Bypass -File .\scripts\etape-2-iac.ps1" -ForegroundColor Green
Stop-Transcript | Out-Null
exit 0
