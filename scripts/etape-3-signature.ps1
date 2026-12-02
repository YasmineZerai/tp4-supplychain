# scripts/etape-3-signature.ps1 - ETAPE 3 : chaine de confiance (SBOM + signature Cosign)
#   Paire de cles Cosign (cle privee -> secrets GitHub), pipeline complet :
#   build -> scan -> SBOM Syft -> push GHCR -> signature + attestation SBOM -> verification.
# Lancement : powershell -ExecutionPolicy Bypass -File .\scripts\etape-3-signature.ps1
$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
. "$Root\tools\tp4.ps1"
Start-Log "etape-3"
& git switch main 2>&1 | Out-Null
Remove-Item (Join-Path $Root "docs\captures\E3_05_ci_erreur.png") -ErrorAction SilentlyContinue
$KeysDir = $script:KeysDir
New-Item -ItemType Directory -Force $KeysDir | Out-Null

# ---------------------------------------------------------------------------
# 1. Paire de cles Cosign (hors du depot)
# ---------------------------------------------------------------------------
Show-Section "Etape 3 - Paire de cles Cosign (cosign generate-key-pair)"
if (-not (Test-Path "$KeysDir\cosign.key")) {
    $pw = New-RandomBase64 24
    [IO.File]::WriteAllText("$KeysDir\cosign.password", $pw)
    $env:COSIGN_PASSWORD = $pw
    Push-Location $KeysDir
    Invoke-Native cosign @("generate-key-pair")
    Pop-Location
    # Fichiers lisibles uniquement par l'utilisatrice (heritage des droits coupe)
    foreach ($f in "cosign.key", "cosign.password") { & icacls "$KeysDir\$f" /inheritance:r /grant:r "$($env:USERNAME):(R,W)" | Out-Null }
}
$pw = (Get-Content "$KeysDir\cosign.password" -Raw).Trim()
Invoke-Native cmd @("/c", "dir /b `"$KeysDir`"") -Display "dir $KeysDir   (HORS du depot Git)"
Invoke-Native icacls @("$KeysDir\cosign.key")
Copy-Item "$KeysDir\cosign.pub" "$Root\cosign.pub" -Force
Show-FileContent "cosign.pub"
# La cle publique est inscrite dans la politique Kyverno (etape 4)
$pol = Get-Content policies\verify-image-signature.yaml -Raw
if ($pol -match "COSIGN_PUBLIC_KEY") {
    $pem = (Get-Content cosign.pub | Where-Object { $_ -match '\S' } | ForEach-Object { (" " * 22) + $_ }) -join "`n"
    $pol = $pol.Replace((" " * 22) + "COSIGN_PUBLIC_KEY", $pem)
    [IO.File]::WriteAllText((Join-Path $Root "policies\verify-image-signature.yaml"), $pol)
}
Save-Capture "E3_01_cles_cosign"

# ---------------------------------------------------------------------------
# 2. Cle privee et mot de passe dans les secrets chiffres de GitHub Actions
# ---------------------------------------------------------------------------
Show-Section "Etape 3 - Cle privee stockee dans les secrets proteges de la CI"
Write-Host ""
Write-Host "PS> Get-Content $KeysDir\cosign.key -Raw | gh secret set COSIGN_PRIVATE_KEY" -ForegroundColor Yellow
Get-Content "$KeysDir\cosign.key" -Raw | & gh secret set COSIGN_PRIVATE_KEY --repo $script:GhRepo 2>&1 | ConvertTo-NativeText | Out-Host
Write-Host ""
Write-Host "PS> gh secret set COSIGN_PASSWORD --body ********" -ForegroundColor Yellow
& gh secret set COSIGN_PASSWORD --repo $script:GhRepo --body $pw 2>&1 | ConvertTo-NativeText | Out-Host
Invoke-Native gh @("secret", "list", "--repo", $script:GhRepo)
Write-Host "=> GitHub chiffre ces valeurs (libsodium) ; elles ne sont jamais relisibles, ni affichees dans les journaux (masquees ***)." -ForegroundColor Cyan
Save-Capture "E3_02_secrets_github"
Save-BrowserCapture -Name "E3_03_secrets_github_page" -Url "https://github.com/$($script:GhRepo)/settings/secrets/actions" -WaitSeconds 10

# ---------------------------------------------------------------------------
# 3. Pipeline complet : build, scan, SBOM, publication, signature
# ---------------------------------------------------------------------------
Copy-Item scripts\ci\03-complet.yml .github\workflows\ci.yml -Force
& git add cosign.pub policies/verify-image-signature.yaml .github 2>&1 | Out-Null
$staged = @(& git diff --cached --name-only)
if ($staged.Count -gt 0) {
    Show-Section "Etape 3 - Pipeline complet : build, scan, SBOM, push GHCR, signature"
    Show-Text "Get-Content .github\workflows\ci.yml  (job 4, etapes)" (Get-Content .github\workflows\ci.yml | Where-Object { $_ -match '^\s+- name:|IMAGE:|cosign (sign|attest|verify)|syft "' } | Select-Object -Skip 10)
    $msg = "Etape 3: pipeline complet - SBOM Syft, publication GHCR ($($script:Image)), signature Cosign"
    Invoke-Native git @("commit", "-m", $msg)
    if ($LASTEXITCODE -ne 0) { Stop-WithError "le commit a echoue (voir ci-dessus)" }
    if (-not (Invoke-GitPush @("push", "origin", "main"))) { Stop-WithError "push impossible" }
    Save-Capture "E3_04_pipeline_complet_commit"
}
$sha = ((& git log -1 --format=%H --grep "Etape 3: pipeline complet") | Out-String).Trim()
$id = Wait-CiRun $sha
Show-Section "Etape 3 - Pipeline sur main : build, scan, SBOM, signature VERTS"
$c = Show-CiRun $id
if ($c -ne "success") { Show-CiFailedLog $id "." 40; Save-Capture "E3_05_ci_erreur"; Stop-WithError "le pipeline a echoue" }
Save-Capture "E3_05_ci_complete_verte"
Show-Section "Etape 3 - Journal du job 4 : publication et signature"
Show-CiStepLog $id "installe \(somme|Image publiee|Pushing signature|Pushing attestation|Signature et attestation|signatures were verified|The cosign claims|The signatures were|Wrote|syft" 30
Save-Capture "E3_06_ci_journal_signature"
Save-RunPage "E3_07_ci_complete_github" $id

# ---------------------------------------------------------------------------
# 4. Artefacts : SBOM CycloneDX et reference de l'image
# ---------------------------------------------------------------------------
Show-Section "Etape 3 - SBOM CycloneDX genere par Syft (artefact du pipeline)"
$art = Join-Path $Root "reports\ci-$id"
if (-not (Test-Path "$art\image-ref.txt")) { Invoke-Native gh @("run", "download", "$id", "--repo", $script:GhRepo, "--name", "supply-chain", "--dir", $art) }
$ref = (Get-Content "$art\image-ref.txt" -Raw).Trim()
Copy-Item "$art\sbom.cdx.json" "$Root\reports\sbom-catalog-api.cdx.json" -Force
Set-Content -Path "$Root\reports\image-signee.txt" -Value $ref -Encoding ascii
$sbom = Get-Content "$art\sbom.cdx.json" -Raw -Encoding UTF8 | ConvertFrom-Json
Write-Host ""
Write-Host ("Image         : {0}" -f $ref) -ForegroundColor Cyan
Write-Host ("Format        : {0} {1}  (outil : syft)" -f $sbom.bomFormat, $sbom.specVersion) -ForegroundColor Cyan
Write-Host ("Composants    : {0}" -f @($sbom.components).Count) -ForegroundColor Cyan
@($sbom.components) | Group-Object { if ($_.purl -match '^pkg:(\w+)/') { $matches[1] } else { $_.type } } | ForEach-Object { Write-Host ("   - {0,-10} : {1}" -f $_.Name, $_.Count) }
Write-Host ""
Write-Host "Dependances Python embarquees :" -ForegroundColor Cyan
@($sbom.components) | Where-Object { $_.purl -match '^pkg:pypi/' } | Select-Object name, version, @{n = "licence"; e = { ($_.licenses | ForEach-Object { $_.license.id, $_.license.name, $_.expression } | Where-Object { $_ } | Select-Object -First 1) } } |
    Format-Table -AutoSize | Out-String -Width 140 | Out-Host
Save-Capture "E3_08_sbom_cyclonedx"

# ---------------------------------------------------------------------------
# 5. Verification locale de la signature (cle publique)
# ---------------------------------------------------------------------------
Show-Section "Etape 3 - Verification de la signature depuis le poste (cle publique)"
Write-Host "PS> gh auth token | docker login ghcr.io -u $($script:GhOwner) --password-stdin" -ForegroundColor Yellow
(& gh auth token) | & docker login ghcr.io -u $script:GhOwner --password-stdin 2>&1 | ConvertTo-NativeText | Out-Host
$v = Invoke-NativeOut cosign @("verify", "--key", "cosign.pub", "--insecure-ignore-tlog=true", $ref) -Quiet
Write-Host ""
Write-Host "PS> cosign verify --key cosign.pub --insecure-ignore-tlog=true $ref" -ForegroundColor Yellow
$v | Where-Object { $_ -notmatch '^\[' -and $_ -match '\S' } | Out-Host
($v | Where-Object { $_ -match '^\[' }) -join "" | ForEach-Object { if ($_.Length -gt 400) { $_.Substring(0, 400) + " ..." } else { $_ } } | Out-Host
Write-Host ("code de sortie : {0}" -f $script:LastCode) -ForegroundColor Cyan
Invoke-Native cosign @("tree", $ref)
Save-Capture "E3_09_cosign_verify_local"
$pkg = ($script:Image -split "/")[-1]
$vis = (& gh api "/users/$($script:GhOwner)/packages/container/$pkg" --jq .visibility 2>$null) -join ""
Write-Host "Visibilite du paquet GHCR : $vis" -ForegroundColor DarkGray
Save-BrowserCapture -Name "E3_10_paquet_ghcr" -Url "https://github.com/users/$($script:GhOwner)/packages/container/package/$pkg" -WaitSeconds 10

# ---------------------------------------------------------------------------
# 6. Promotion : le manifeste reference le digest signe
# ---------------------------------------------------------------------------
Show-Section "Etape 3 - Promotion du digest signe dans le manifeste Kubernetes"
$digest = ($ref -split "@")[1]
$dep = Get-Content k8s\10-deployment.yaml -Raw
$dep = [regex]::Replace($dep, "image: $($script:ImageRe)", "image: $($script:Image)@$digest")
[IO.File]::WriteAllText((Join-Path $Root "k8s\10-deployment.yaml"), $dep)
Show-Text "git diff k8s/10-deployment.yaml" (& git diff --no-color -- k8s/10-deployment.yaml | Where-Object { $_ -match '^[+-]\s' })
& git add k8s/10-deployment.yaml 2>&1 | Out-Null
Invoke-Native git @("commit", "-m", "Etape 3: promotion du digest signe dans le manifeste ($($digest.Substring(0,19)))")
if (-not (Invoke-GitPush @("push", "origin", "main"))) { Stop-WithError "push impossible" }
Save-Capture "E3_11_promotion_digest"
Write-Host ""
Write-Host "Etape 3 terminee. Suite : powershell -ExecutionPolicy Bypass -File .\scripts\etape-4-kyverno.ps1" -ForegroundColor Green
Stop-Transcript | Out-Null
exit 0
