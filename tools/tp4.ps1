# tools/tp4.ps1 - fonctions communes aux scripts du TP4 (Git, GitHub, CI, Kubernetes)
. "$PSScriptRoot\capture.ps1"

$script:GhOwner  = "YasmineZerai"
$script:GhRepo   = "YasmineZerai/tp4-supplychain"
$script:Image    = "ghcr.io/yasminezerai/tp4-supplychain"   # meme nom que le depot : paquet GHCR lie au depot
$script:KeysDir  = Join-Path $env:USERPROFILE "tp4-cles"     # cles Cosign : HORS du depot
$script:LeakSha  = "de375aa9523fcf0d407c59a8a044171289684ae6"
$script:ImageRe  = 'ghcr\.io/yasminezerai/[a-z0-9._-]+@sha256:[0-9a-f]{64}'   # reference d'image du manifeste

function Stop-WithError([string]$Message) {
    Write-Host ""; Write-Host "ERREUR : $Message" -ForegroundColor Red
    try { Stop-Transcript | Out-Null } catch {}
    exit 1
}

function Start-Log([string]$Name) {
    New-Item -ItemType Directory -Force (Join-Path $script:RepoRoot "docs\logs"), (Join-Path $script:RepoRoot "reports") | Out-Null
    Start-Transcript -Path (Join-Path $script:RepoRoot "docs\logs\$Name.log") -Force | Out-Null
}

function Show-Text([string]$Title, [string[]]$Lines, [string]$Color = "Gray") {
    Write-Host ""
    Write-Host "PS> $Title" -ForegroundColor Yellow
    $Lines | ForEach-Object { Write-Host $_ -ForegroundColor $Color }
}

function Show-FileContent([string]$Path, [int]$First = 0) {
    $c = Get-Content $Path -Encoding UTF8
    if ($First -gt 0) { $c = $c | Select-Object -First $First }
    Show-Text "Get-Content $Path" $c
}

function Invoke-NativeOut {
    # Execute une commande native, l'affiche, renvoie sa sortie (texte) ; code dans $script:LastCode
    param([Parameter(Mandatory = $true)][string]$Exe, [string[]]$Arguments = @(), [string]$Display = "", [switch]$Quiet)
    if (-not $Display) { $Display = "$Exe " + ($Arguments -join " ") }
    if (-not $Quiet) { Write-Host ""; Write-Host "PS> $Display" -ForegroundColor Yellow }
    $out = @(& $Exe @Arguments 2>&1 | ConvertTo-NativeText)
    $script:LastCode = $LASTEXITCODE
    if (-not $Quiet) { $out | Out-Host }
    return $out
}

function Get-HeadSha { return ((& git rev-parse HEAD) | Out-String).Trim() }

function Invoke-GitPush {
    # git push, avec gestion de la "Push Protection" de GitHub :
    # si GitHub bloque le push (secret detecte), on capture le refus puis on enregistre
    # une exception motivee "used_in_tests" (secrets FACTICES du TP), et on repousse.
    param([string[]]$PushArgs, [string]$BlockedCapture = "")
    for ($try = 0; $try -lt 3; $try++) {
        $out = Invoke-NativeOut git $PushArgs
        if ($script:LastCode -eq 0) { return $true }
        $m = [regex]::Match(($out -join "`n"), "unblock-secret/([A-Za-z0-9_-]+)")
        if (-not $m.Success) { return $false }
        if ($BlockedCapture) { Save-Capture $BlockedCapture; $BlockedCapture = "" }
        $ph = $m.Groups[1].Value
        Write-Host ""
        Write-Host "=> GitHub Push Protection a REFUSE le push : un secret a ete reconnu cote serveur." -ForegroundColor Cyan
        Write-Host "   Le secret est factice (TP) : on enregistre une exception motivee 'used_in_tests'." -ForegroundColor Cyan
        $null = Invoke-NativeOut gh @("api", "-X", "POST", "repos/$($script:GhRepo)/secret-scanning/push-protection-bypasses",
            "-f", "reason=used_in_tests", "-f", "placeholder_id=$ph")
        if ($script:LastCode -ne 0) {
            $url = "https://github.com/$($script:GhRepo)/security/secret-scanning/unblock-secret/$ph"
            Write-Host "L'API a refuse l'exception : ouverture de la page GitHub pour l'autoriser a la main." -ForegroundColor Yellow
            Start-Process $url
            Read-Host "Dans la page ouverte, choisis 'It's used in tests' puis 'Allow secret', et appuie sur Entree ici"
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Wait-CiRun {
    # Attend le pipeline GitHub Actions declenche par le commit $Sha et renvoie son identifiant
    param([Parameter(Mandatory = $true)][string]$Sha)
    Write-Host ""
    Write-Host "Attente du pipeline GitHub Actions du commit $($Sha.Substring(0,7)) (cela prend quelques minutes)..." -ForegroundColor Cyan
    $id = $null
    for ($i = 0; $i -lt 60 -and -not $id; $i++) {
        Start-Sleep -Seconds 5
        $json = (& gh run list --repo $script:GhRepo --commit $Sha --limit 1 --json databaseId 2>$null) -join ""
        if ($json) { $r = @($json | ConvertFrom-Json); if ($r.Count -gt 0) { $id = $r[0].databaseId } }
    }
    if (-not $id) { Stop-WithError "aucun pipeline GitHub Actions trouve pour le commit $Sha" }
    Write-Host "  pipeline n. $id : https://github.com/$($script:GhRepo)/actions/runs/$id" -ForegroundColor DarkGray
    & gh run watch $id --repo $script:GhRepo --interval 10 2>&1 | Out-Null
    for ($i = 0; $i -lt 30; $i++) {
        $st = (& gh run view $id --repo $script:GhRepo --json status --jq .status 2>$null) -join ""
        if ($st -eq "completed") { break }
        Start-Sleep -Seconds 10
    }
    return $id
}

function Show-CiRun([string]$Id) {
    $null = Invoke-NativeOut gh @("run", "view", $Id, "--repo", $script:GhRepo)
    $c = (& gh run view $Id --repo $script:GhRepo --json conclusion --jq .conclusion 2>$null) -join ""
    $color = if ($c -eq "success") { "Green" } else { "Red" }
    Write-Host ("Resultat du pipeline : {0}" -f $c.ToUpper()) -ForegroundColor $color
    return $c
}

function Show-CiFailedLog([string]$Id, [string]$Pattern = ".", [int]$Last = 30) {
    Write-Host ""
    Write-Host "PS> gh run view $Id --log-failed   (extrait)" -ForegroundColor Yellow
    $log = @(& gh run view $Id --repo $script:GhRepo --log-failed 2>&1 | ConvertTo-NativeText)
    $log = $log | ForEach-Object {
        # "job<TAB>step<TAB>2026-..Z ligne" -> "step | ligne"
        $p = $_ -split "`t", 3
        if ($p.Count -eq 3) { "{0} | {1}" -f $p[1], ($p[2] -replace '^\S+Z\s', '') } else { $_ }
    } | Where-Object { $_ -match $Pattern }
    $log | Select-Object -Last $Last | Out-Host
}

function Show-CiStepLog([string]$Id, [string]$Pattern, [int]$Last = 40) {
    $log = @(& gh run view $Id --repo $script:GhRepo --log 2>&1 | ConvertTo-NativeText)
    $log | ForEach-Object {
        $p = $_ -split "`t", 3
        if ($p.Count -eq 3) { "{0} | {1}" -f $p[1], ($p[2] -replace '^\S+Z\s', '') } else { $_ }
    } | Where-Object { $_ -match $Pattern } | Select-Object -Last $Last | Out-Host
}

function Save-RunPage([string]$Name, [string]$Id) {
    Save-BrowserCapture -Name $Name -Url "https://github.com/$($script:GhRepo)/actions/runs/$Id" -WaitSeconds 12
}

function Hide-Token([string]$Text) {
    return ($Text -replace '(gh[opsu]_)[A-Za-z0-9]{10,}', '$1********')
}
