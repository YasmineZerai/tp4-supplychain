# scripts/etape-2-iac.ps1 - ETAPE 2 : securite de l'IaC + test T2
#   Trivy config (avant / apres), Dockerfile et manifestes durcis, NetworkPolicy,
#   etapes iac-scan + sast-sca + build-scan dans la CI, test T2.
# Lancement : powershell -ExecutionPolicy Bypass -File .\scripts\etape-2-iac.ps1
$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
. "$Root\tools\tp4.ps1"
Start-Log "etape-2"
& git switch main 2>&1 | Out-Null
$done = @(& git log --oneline main 2>$null | Select-String "Etape 2").Count -gt 0
$before = Join-Path $Root "reports\avant"
New-Item -ItemType Directory -Force "$before\k8s", "$before\app" | Out-Null

if (-not $done) {
# ---------------------------------------------------------------------------
# 1. Analyse des manifestes et du Dockerfile de depart
# ---------------------------------------------------------------------------
Show-Section "Etape 2 - Manifeste Kubernetes de depart (version commitee)"
[IO.File]::WriteAllText("$before\k8s\deployment.yaml", ((& git show "HEAD:k8s/deployment.yaml") -join "`n") + "`n")
[IO.File]::WriteAllText("$before\app\Dockerfile", ((& git show "HEAD:app/Dockerfile") -join "`n") + "`n")
Show-Text "git show HEAD:k8s/deployment.yaml  (Deployment)" (Get-Content "$before\k8s\deployment.yaml" | Select-Object -Skip 5 -First 22)
Save-Capture "E2_01_manifeste_de_depart"

Show-Section "Etape 2 - trivy config sur le manifeste de depart (HIGH et CRITICAL)"
Invoke-Trivy @("config", "--severity", "HIGH,CRITICAL", "reports/avant/k8s")
Save-Capture "E2_02_trivy_config_manifeste_avant"

Show-Section "Etape 2 - trivy config : bilan complet avant durcissement"
Invoke-Trivy @("config", "--format", "json", "--output", "reports/trivy-config-avant.json", "reports/avant") -Quiet
$r = Get-Content reports\trivy-config-avant.json -Raw -Encoding UTF8 | ConvertFrom-Json
$rows = foreach ($res in @($r.Results)) { foreach ($m in @($res.Misconfigurations)) { if ($m) {
    [pscustomobject]@{ Fichier = ($res.Target -replace '^.*avant[\\/]', ''); Gravite = $m.Severity; ID = $m.ID; Probleme = $m.Title } } } }
$rows | Sort-Object @{e={ @{CRITICAL=0;HIGH=1;MEDIUM=2;LOW=3}[$_.Gravite] }}, Fichier | Format-Table -AutoSize -Wrap | Out-String -Width 160 | Out-Host
$rows | Group-Object Gravite | ForEach-Object { Write-Host ("  {0,-8} : {1}" -f $_.Name, $_.Count) -ForegroundColor Cyan }
Save-Capture "E2_03_trivy_config_bilan_avant"

# ---------------------------------------------------------------------------
# 2. Dockerfile durci : images de base epinglees par digest
# ---------------------------------------------------------------------------
Show-Section "Etape 2 - Dockerfile durci : images de base epinglees par digest"
$df = Get-Content app\Dockerfile -Raw
foreach ($pair in @(@("chainguard/python:latest-dev", "DIGEST_BUILDER"), @("chainguard/python:latest", "DIGEST_RUNTIME"))) {
    if ($df -match $pair[1]) {
        Invoke-Native docker @("pull", "-q", $pair[0])
        $rd = (& docker inspect --format "{{index .RepoDigests 0}}" $pair[0]) -join ""
        $digest = ($rd -split "@")[1] -replace '^sha256:', ''
        if ($digest.Length -ne 64) { Stop-WithError "digest introuvable pour $($pair[0])" }
        Write-Host ("  {0}  ->  sha256:{1}" -f $pair[0], $digest) -ForegroundColor Cyan
        $df = $df.Replace($pair[1], $digest)
    }
}
[IO.File]::WriteAllText((Join-Path $Root "app\Dockerfile"), $df)
Show-Text "Get-Content app\Dockerfile  (lignes cles)" (Get-Content app\Dockerfile | Where-Object { $_ -match '^(FROM|USER|COPY|HEALTHCHECK|ENTRYPOINT)' })
Write-Host ""
Write-Host "PS> docker build -t catalog-api:tp4-local app" -ForegroundColor Yellow
$log = & docker build --progress=plain -t catalog-api:tp4-local app 2>&1 | ConvertTo-NativeText
if ($LASTEXITCODE -ne 0) { $log | Select-Object -Last 30 | Out-Host; Stop-WithError "construction de l'image impossible" }
$log | Where-Object { $_ -match '^#\d+ \[' -or $_ -match 'naming to' } | Select-Object -Unique | Select-Object -Last 10 | Out-Host
Invoke-Native docker @("image", "ls", "catalog-api", "--format", "table {{.Repository}}:{{.Tag}}\t{{.ID}}\t{{.Size}}")
Save-Capture "E2_04_dockerfile_durci_digest_build"

# ---------------------------------------------------------------------------
# 3. Manifestes durcis + NetworkPolicy
# ---------------------------------------------------------------------------
Show-Section "Etape 2 - Deployment durci (extrait)"
Show-Text "Get-Content k8s\10-deployment.yaml  (securite)" (Get-Content k8s\10-deployment.yaml | Select-Object -Skip 20 -First 50 | Where-Object { $_ -match 'securityContext|runAs|seccomp|type: Runtime|image:|privileged|allowPriv|readOnly|capabilities|drop|resources|requests|limits|cpu|memory|automount' })
Save-Capture "E2_05_deployment_durci"
Show-Section "Etape 2 - NetworkPolicy : tout interdit par defaut, flux minimaux autorises"
Show-FileContent "k8s\30-networkpolicy.yaml"
Save-Capture "E2_06_networkpolicy"

Show-Section "Etape 2 - trivy config apres durcissement (manifestes + Dockerfile)"
Invoke-Native git @("rm", "-q", "k8s/deployment.yaml")
Invoke-Native cmd @("/c", "dir /b k8s")
Invoke-Trivy @("config", "--severity", "HIGH,CRITICAL", "--exit-code", "1", "k8s")
Write-Host "code de sortie trivy (k8s) : $LASTEXITCODE" -ForegroundColor Cyan
Invoke-Trivy @("config", "--severity", "HIGH,CRITICAL", "--exit-code", "1", "app")
Write-Host "code de sortie trivy (app/Dockerfile) : $LASTEXITCODE" -ForegroundColor Cyan
Invoke-Trivy @("config", "--format", "json", "--output", "reports/trivy-config-apres.json", "k8s") -Quiet
Invoke-Trivy @("config", "--format", "json", "--output", "reports/trivy-config-apres-app.json", "app") -Quiet
$after = @()
foreach ($f in "reports\trivy-config-apres.json", "reports\trivy-config-apres-app.json") {
    $r = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($res in @($r.Results)) { foreach ($m in @($res.Misconfigurations)) { if ($m) { $after += [pscustomobject]@{ Fichier = $res.Target; Gravite = $m.Severity; ID = $m.ID; Probleme = $m.Title } } } }
}
Write-Host ""
Write-Host ("Avant : {0} non-conformites  |  Apres : {1} (toutes gravites confondues)" -f @($rows).Count, @($after).Count) -ForegroundColor Cyan
if (@($after).Count -gt 0) { $after | Format-Table -AutoSize -Wrap | Out-String -Width 160 | Out-Host }
Save-Capture "E2_07_trivy_config_apres"

# ---------------------------------------------------------------------------
# 4. SCA locale + pipeline complet (sans publication)
# ---------------------------------------------------------------------------
Show-Section "Etape 2 - Controles applicatifs : SCA (Trivy fs) et scan de l'image locale"
Invoke-Trivy @("fs", "--scanners", "vuln", "--severity", "HIGH,CRITICAL", "app")
Invoke-Trivy @("image", "--scanners", "vuln", "--severity", "HIGH,CRITICAL", "--ignore-unfixed", "catalog-api:tp4-local")
Save-Capture "E2_08_sca_et_scan_image_local"

Show-Section "Etape 2 - Commit et pipeline : iac-scan, sast-sca, build-scan"
Copy-Item scripts\ci\02-iac.yml .github\workflows\ci.yml -Force
& git add app/Dockerfile k8s .github 2>&1 | Out-Null
Invoke-Native git @("commit", "-m", "Etape 2: manifestes durcis, NetworkPolicy, Dockerfile epingle par digest, CI iac-scan/sast-sca/build-scan")
if ($LASTEXITCODE -ne 0) { Stop-WithError "le commit a echoue (voir ci-dessus)" }
Invoke-Native git @("show", "--stat", "--oneline", "HEAD")
if (-not (Invoke-GitPush @("push", "origin", "main"))) { Stop-WithError "push impossible" }
$id = Wait-CiRun (Get-HeadSha)
Show-Section "Etape 2 - Pipeline sur main : tous les controles VERTS"
$c = Show-CiRun $id
Show-CiStepLog $id "Total:|Failures:|No issues|Tests:|Successes|Code scanned|High:|Medium:" 16
Save-Capture "E2_09_ci_main_verte"
Save-RunPage "E2_10_ci_main_verte_github" $id
}

# ---------------------------------------------------------------------------
# 5. Test T2 : privileged: true -> la CI echoue AVANT toute construction
# ---------------------------------------------------------------------------
Show-Section "Test T2 - Manifeste modifie : privileged: true"
& git branch -D test/t2-privileged 2>&1 | Out-Null
Invoke-Native git @("switch", "-c", "test/t2-privileged")
$dep = Get-Content k8s\10-deployment.yaml -Raw
[IO.File]::WriteAllText((Join-Path $Root "k8s\10-deployment.yaml"), $dep.Replace("privileged: false", "privileged: true"))
Show-Text "git diff k8s/10-deployment.yaml" (& git diff --no-color -- k8s/10-deployment.yaml | Select-Object -Skip 4)
Invoke-Native git @("commit", "-am", "test T2: conteneur privileged")
Save-Capture "E2_11_t2_modification"
if (-not (Invoke-GitPush @("push", "-u", "origin", "test/t2-privileged"))) { Stop-WithError "push de la branche T2 impossible" }
$id = Wait-CiRun (Get-HeadSha)
Show-Section "Test T2 - Resultat : iac-scan ROUGE, image jamais construite"
$c = Show-CiRun $id
Show-CiFailedLog $id "KSV|privileged|Failures|HIGH|CRITICAL|exit code" 18
Save-Capture "E2_12_t2_ci_rouge"
Save-RunPage "E2_13_t2_ci_rouge_github" $id
Invoke-Native git @("switch", "main")
Invoke-Native git @("branch", "-D", "test/t2-privileged")
Invoke-Native git @("push", "origin", "--delete", "test/t2-privileged")
Write-Host ""
Write-Host "Etape 2 terminee (T2 : $c)." -ForegroundColor Green
Write-Host "Suite : powershell -ExecutionPolicy Bypass -File .\scripts\etape-3-signature.ps1" -ForegroundColor Green
Stop-Transcript | Out-Null
exit 0
