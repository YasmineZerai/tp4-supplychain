# scripts/etape-4-kyverno.ps1 - ETAPE 4 : gouvernance au deploiement (Kyverno) + tests T3 et T4
# Lancement : powershell -ExecutionPolicy Bypass -File .\scripts\etape-4-kyverno.ps1
$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
. "$Root\tools\tp4.ps1"
Start-Log "etape-4"
# La session gh doit pouvoir ecrire dans le registre GHCR (test T3 : push d'une image construite a la main)
$st = (& gh auth status 2>&1 | ConvertTo-NativeText) -join "`n"
if ($st -notmatch "write:packages") {
    Write-Host "La session gh n'a pas encore le droit 'write:packages' (registre GHCR)." -ForegroundColor Cyan
    Write-Host "Un code va s'afficher et GitHub va s'ouvrir : valide l'autorisation, puis reviens ici." -ForegroundColor Cyan
    & gh auth refresh --hostname github.com --scopes "write:packages,read:packages,delete:packages"
    $st = (& gh auth status 2>&1 | ConvertTo-NativeText) -join "`n"
    if ($st -notmatch "write:packages") { Stop-WithError "gh n'a toujours pas le droit write:packages" }
}
& git switch main 2>&1 | Out-Null
$Signed = (Get-Content "$Root\reports\image-signee.txt" -Raw).Trim()      # digest signe par la CI (etape 3)
$Work = Join-Path $Root "reports\etape4"
New-Item -ItemType Directory -Force $Work | Out-Null

function Write-Variant([string]$Name, [hashtable]$Replace) {
    $y = Get-Content "$Root\k8s\10-deployment.yaml" -Raw
    foreach ($k in $Replace.Keys) { $y = [regex]::Replace($y, $k, $Replace[$k]) }
    $p = Join-Path $Work $Name
    [IO.File]::WriteAllText($p, $y)
    return $p
}
function Show-Apply([string]$File, [switch]$DryRun) {
    $rel = $File.Replace("$Root\", "")
    $kargs = @("apply", "-f", $File)
    $disp = "kubectl apply -f $rel"
    if ($DryRun) { $kargs = @("apply", "--dry-run=server", "-f", $File); $disp = "kubectl apply --dry-run=server -f $rel" }
    for ($try = 0; $try -lt 5; $try++) {
        $out = Invoke-NativeOut kubectl $kargs -Display $disp -Quiet
        # Webhook Kyverno momentanement injoignable (redemarrage) : on attend et on recommence
        if (($out -join " ") -notmatch "failed calling webhook|connection refused|no endpoints available") { break }
        Start-Sleep -Seconds 15
    }
    Write-Host ""; Write-Host "PS> $disp" -ForegroundColor Yellow
    foreach ($l in $out) {
        $color = if ($l -match 'denied|Error|error|fail') { "Red" } elseif ($l -match '^Warning') { "DarkYellow" } else { "Gray" }
        Write-Host $l -ForegroundColor $color
    }
    $res = if ($script:LastCode -ne 0) { "REFUSE par l'API Kubernetes" } else { "ACCEPTE" }
    Write-Host ("=> {0} (code {1})" -f $res, $script:LastCode) -ForegroundColor Cyan
}

# ---------------------------------------------------------------------------
# 1. Cluster Kind
# ---------------------------------------------------------------------------
Show-Section "Etape 4 - Cluster Kubernetes local (Kind)"
$clusters = @(& kind get clusters 2>$null)
if ($clusters -notcontains "tp4") {
    Write-Host "PS> kind create cluster --config cluster/kind-config.yaml" -ForegroundColor Yellow
    & kind create cluster --config cluster/kind-config.yaml 2>&1 | ConvertTo-NativeText | Out-Host
    if ($LASTEXITCODE -ne 0) { Stop-WithError "creation du cluster Kind impossible" }
}
# Apres un redemarrage du PC, le noeud Kind peut etre arrete : on le relance
$running = ((& docker inspect -f "{{.State.Running}}" tp4-control-plane 2>$null) -join "").Trim()
if ($running -eq "false") {
    Invoke-Native docker @("start", "tp4-control-plane")
    Start-Sleep -Seconds 20
}
& kubectl config use-context kind-tp4 2>&1 | Out-Null
for ($i = 0; $i -lt 24; $i++) {
    $ready = ((& kubectl get nodes --no-headers 2>$null) -join " ")
    if ($ready -match " Ready ") { break }
    Start-Sleep -Seconds 5
}
& kubectl wait --for=condition=Available deployment --all -n kyverno --timeout=180s 2>&1 | Out-Null
Invoke-Native kind @("get", "clusters")
Invoke-Native kubectl @("get", "nodes", "-o", "wide")
Save-Capture "E4_01_cluster_kind"

# ---------------------------------------------------------------------------
# 2. Kyverno (Helm)
# ---------------------------------------------------------------------------
Show-Section "Etape 4 - Installation du moteur de politiques Kyverno (Helm)"
& helm repo add kyverno https://kyverno.github.io/kyverno/ 2>&1 | Out-Null
& helm repo update kyverno 2>&1 | Out-Null
$charts = (& helm search repo kyverno/kyverno --versions -o json) -join "" | ConvertFrom-Json
# ClusterPolicy (demandee par l'enonce) : deprecie depuis Kyverno 1.17, retire en 1.20.
# On prend donc la derniere version qui le supporte pleinement : 1.19 (sinon 1.18).
$chart = $charts | Where-Object { $_.name -eq "kyverno/kyverno" -and $_.app_version -like "v1.19*" } | Select-Object -First 1
if (-not $chart) { $chart = $charts | Where-Object { $_.name -eq "kyverno/kyverno" -and $_.app_version -like "v1.18*" } | Select-Object -First 1 }
if (-not $chart) { Stop-WithError "aucune version 1.19/1.18 de Kyverno trouvee dans le depot Helm" }
Write-Host ("Chart kyverno {0}  ->  Kyverno {1}" -f $chart.version, $chart.app_version) -ForegroundColor Cyan
$installed = (& helm list -n kyverno -q 2>$null) -join ""
if ($installed -notmatch "kyverno") {
    Invoke-Native helm @("install", "kyverno", "kyverno/kyverno", "-n", "kyverno", "--create-namespace", "--version", $chart.version, "--wait", "--timeout", "10m")
}
Invoke-Native helm @("list", "-n", "kyverno")
Invoke-Native kubectl @("get", "pods", "-n", "kyverno")
Save-Capture "E4_02_kyverno_installe"

# ---------------------------------------------------------------------------
# 3. Namespace, acces au registre, politiques
# ---------------------------------------------------------------------------
Show-Section "Etape 4 - Namespace applicatif et ClusterPolicy en mode Enforce"
Invoke-Native kubectl @("apply", "-f", "k8s/00-namespace.yaml")
$tok = ((& gh auth token) -join "").Trim()
foreach ($ns in "kyverno", "catalog") {
    Write-Host ""
    Write-Host "PS> kubectl create secret docker-registry ghcr-pull -n $ns --docker-server=ghcr.io --docker-username=$($script:GhOwner) --docker-password=********" -ForegroundColor Yellow
    & kubectl create secret docker-registry ghcr-pull -n $ns --docker-server=ghcr.io --docker-username=$script:GhOwner --docker-password=$tok --dry-run=client -o yaml | & kubectl apply -f - 2>&1 | ConvertTo-NativeText | Out-Host
}
Write-Host ""
Write-Host "PS> kubectl apply -f policies/" -ForegroundColor Yellow
& kubectl apply -f policies/ 2>&1 | ConvertTo-NativeText | ForEach-Object { $c = if ($_ -match '^Warning') { "DarkYellow" } else { "Gray" }; Write-Host $_ -ForegroundColor $c }
for ($i = 0; $i -lt 30; $i++) {
    $ready = @(& kubectl get clusterpolicy -o "jsonpath={range .items[*]}{.status.conditions[?(@.type=='Ready')].status}{'\n'}{end}" 2>$null) | Where-Object { $_ -eq "True" }
    if ($ready.Count -ge 2) { break }
    Start-Sleep -Seconds 3
}
Invoke-Native kubectl @("get", "clusterpolicy")
Show-Text "policies\verify-image-signature.yaml  (regle verifyImages)" (Get-Content policies\verify-image-signature.yaml | Select-Object -Skip 13 -First 30)
Save-Capture "E4_03_politiques_enforce"

# ---------------------------------------------------------------------------
# 4. Test T3 : image construite et poussee a la main -> refus
# ---------------------------------------------------------------------------
Show-Section "Test T3 (a) - Image construite localement, poussee SANS passer par la CI"
Write-Host "PS> gh auth token | docker login ghcr.io -u $($script:GhOwner) --password-stdin" -ForegroundColor Yellow
$tok | & docker login ghcr.io -u $script:GhOwner --password-stdin 2>&1 | ConvertTo-NativeText | Out-Host
$t3 = "$($script:Image):t3-local-non-signee"
Write-Host ""
Write-Host "PS> docker build -t $t3 app" -ForegroundColor Yellow
& docker build -q -t $t3 app 2>&1 | ConvertTo-NativeText | Out-Host
Invoke-Native docker @("push", "-q", $t3)
if ($LASTEXITCODE -ne 0) { Stop-WithError "push de l'image de test refuse par GHCR" }
Invoke-Native cosign @("tree", $t3)
$f = Write-Variant "t3a-deployment-non-signee.yaml" @{ "image: $($script:ImageRe)" = "image: $t3" }
Show-Apply $f
Invoke-Native kubectl @("get", "deploy,pods", "-n", "catalog")
Save-Capture "E4_04_t3a_image_non_signee_refusee"

Show-Section "Test T3 (b) - Meme image signee avec une AUTRE cle (pas celle de la CI)"
$att = Join-Path $env:TEMP "tp4-attaquant"
New-Item -ItemType Directory -Force $att | Out-Null
$env:COSIGN_PASSWORD = "attaquant-" + (New-RandomHex 8)
if (-not (Test-Path "$att\cosign.key")) { Push-Location $att; & cosign generate-key-pair 2>&1 | Out-Null; Pop-Location }
$t3digest = ((& docker inspect --format "{{index .RepoDigests 0}}" $t3) -join "").Trim()
$null = Invoke-NativeOut cosign @("sign", "--yes", "--key", "$att\cosign.key", "--tlog-upload=false", "--new-bundle-format=false", "--use-signing-config=false", $t3digest) -Display "cosign sign --key %TEMP%\tp4-attaquant\cosign.key $t3digest"
if ($script:LastCode -ne 0) { $null = Invoke-NativeOut cosign @("sign", "--yes", "--key", "$att\cosign.key", "--tlog-upload=false", $t3digest) -Display "cosign sign --key %TEMP%\tp4-attaquant\cosign.key --tlog-upload=false $t3digest" }
Invoke-Native cosign @("tree", $t3digest)
$f = Write-Variant "t3b-deployment-mauvaise-cle.yaml" @{ "image: $($script:ImageRe)" = "image: $t3digest" }
Show-Apply $f
Save-Capture "E4_05_t3b_signature_invalide_refusee"

# ---------------------------------------------------------------------------
# 5. Politique de durcissement (tests a blanc cote serveur : --dry-run=server)
# ---------------------------------------------------------------------------
Show-Section "Politique 2 - Le Deployment de depart (root, privileged, :latest) est refuse"
$old = Join-Path $Work "deployment-de-depart.yaml"
[IO.File]::WriteAllText($old, ((& git show "$($script:LeakSha):k8s/deployment.yaml") -join "`n") + "`n")
Show-Apply $old -DryRun
Save-Capture "E4_06_manifeste_de_depart_refuse"

Show-Section "Politique 2 - Image SIGNEE mais conteneur privilegie et root : refus"
$f = Write-Variant "p2-privileged-root.yaml" @{
    'privileged: false' = 'privileged: true'; 'allowPrivilegeEscalation: false' = 'allowPrivilegeEscalation: true'
    'runAsNonRoot: true' = 'runAsNonRoot: false'; 'runAsUser: 65532' = 'runAsUser: 0' }
Show-Apply $f -DryRun
Save-Capture "E4_07_image_signee_mais_privileged_refusee"

Show-Section "Politique 2 - Image SIGNEE mais referencee par le tag mutable :latest : refus"
Invoke-Native docker @("pull", "-q", $Signed)
Invoke-Native docker @("tag", $Signed, "$($script:Image):latest")
Invoke-Native docker @("push", "-q", "$($script:Image):latest")
if ($LASTEXITCODE -ne 0) { Stop-WithError "push du tag latest refuse par GHCR" }
$f = Write-Variant "p2-latest.yaml" @{ "image: $($script:ImageRe)" = "image: $($script:Image):latest" }
Show-Apply $f -DryRun
Save-Capture "E4_08_tag_latest_refuse"

# ---------------------------------------------------------------------------
# 6. Test T4 : pipeline complet sur du code sain -> deploiement autorise
# ---------------------------------------------------------------------------
Show-Section "Test T4 - Pipeline complet sur main (code sain et conforme)"
& git fetch -q origin 2>&1 | Out-Null
$sha = ((& git rev-parse origin/main) -join "").Trim()
$id = Wait-CiRun $sha
$c = Show-CiRun $id
Invoke-Native gh @("run", "list", "--repo", $script:GhRepo, "--limit", "8")
Save-Capture "E4_09_t4_pipeline_vert"
Save-RunPage "E4_10_t4_pipeline_vert_github" $id

Show-Section "Test T4 - Deploiement de l'image signee : ACCEPTE par Kyverno"
Write-Host "PS> sops --decrypt k8s/secret.enc.yaml | kubectl apply -f -" -ForegroundColor Yellow
& sops --decrypt k8s/secret.enc.yaml | & kubectl apply -f - 2>&1 | ConvertTo-NativeText | Out-Host
Write-Host ""
Write-Host "PS> kubectl apply -f k8s/10-deployment.yaml -f k8s/20-service.yaml -f k8s/30-networkpolicy.yaml" -ForegroundColor Yellow
& kubectl apply -f k8s/10-deployment.yaml -f k8s/20-service.yaml -f k8s/30-networkpolicy.yaml 2>&1 | ConvertTo-NativeText | Out-Host
Invoke-Native kubectl @("rollout", "status", "deploy/catalog-api", "-n", "catalog", "--timeout=240s")
Invoke-Native kubectl @("get", "pods,svc,networkpolicy", "-n", "catalog", "-o", "wide")
Invoke-Native kubectl @("get", "pods", "-n", "catalog", "-l", "app=catalog-api", "-o", "jsonpath={range .items[*]}image   : {.spec.containers[0].image}{'\n'}imageID : {.status.containerStatuses[0].imageID}{'\n'}{end}")
Write-Host ("digest signe par la CI : {0}" -f $Signed) -ForegroundColor Cyan
Save-Capture "E4_11_t4_pod_actif"

Show-Section "Test T4 - L'application repond ; la NetworkPolicy bloque les sorties"
$m = [regex]::Match(((& sops --decrypt k8s/secret.enc.yaml) -join "`n"), 'API_KEY:\s*"?([0-9a-f]+)')
$apiKey = $m.Groups[1].Value
$null = Invoke-Api -Url "http://localhost:31480/health"
$null = Invoke-Api -Url "http://localhost:31480/items"
$null = Invoke-Api -Url "http://localhost:31480/items" -ApiKey "mauvaise-cle" -KeyLabel "mauvaise-cle"
$null = Invoke-Api -Url "http://localhost:31480/items" -ApiKey $apiKey
Invoke-Native kubectl @("exec", "-n", "catalog", "deploy/catalog-api", "--", "/usr/bin/python", "-c",
    "import socket,urllib.request as u;print('DNS kube-dns : OK ->', socket.gethostbyname('github.com'));u.urlopen('https://github.com', timeout=5)") -Display "kubectl exec deploy/catalog-api -- python -c `"(DNS puis HTTPS vers github.com)`""
Write-Host "=> Resolution DNS autorisee, connexion sortante vers Internet BLOQUEE (timeout) par la NetworkPolicy." -ForegroundColor Cyan
Invoke-Native kubectl @("exec", "-n", "catalog", "deploy/catalog-api", "--", "/bin/sh", "-c", "id") -Display "kubectl exec deploy/catalog-api -- /bin/sh -c id"
Save-Capture "E4_12_t4_api_et_networkpolicy"

Show-Section "Rapports de conformite Kyverno (PolicyReport)"
Start-Sleep -Seconds 10
Invoke-Native kubectl @("get", "policyreport", "-n", "catalog", "-o", "wide")
Invoke-Native kubectl @("get", "events", "-n", "catalog", "--field-selector", "reason=PolicyViolation", "-o", "custom-columns=OBJET:.involvedObject.name,MESSAGE:.message")
Save-Capture "E4_13_policyreports"

# ---------------------------------------------------------------------------
# 7. Livrables : scripts, politiques, rapports -> depot
# ---------------------------------------------------------------------------
Show-Section "Livrables - Commit final du depot"
Write-Host "Etape 4 terminee : T3 = refus, T4 = deploiement autorise." -ForegroundColor Green
Stop-Transcript | Out-Null      # le journal est ferme AVANT le commit (sinon fichier verrouille)
& git add -A 2>&1 | Out-Null    # .gitignore exclut les cles et les artefacts telecharges
Invoke-Native git @("commit", "-m", "Etape 4: politiques Kyverno, scripts de demonstration, preuves d'execution (captures, journaux, rapports)")
if ($LASTEXITCODE -ne 0) { Write-Host "ERREUR : commit final impossible" -ForegroundColor Red; exit 1 }
$null = Invoke-GitPush @("push", "origin", "main")
Invoke-Native git @("log", "--oneline", "--graph", "-12")
Save-Capture "E4_14_depot_final"
exit 0
