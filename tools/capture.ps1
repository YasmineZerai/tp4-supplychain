﻿# tools/capture.ps1 - fonctions partagees par les scripts d'etape
#   Save-Capture        : capture la fenetre du terminal qui execute le script (meme si elle est derriere)
#   Save-WindowCapture  : capture une autre fenetre (navigateur...) reperee par son titre
#   Show-Section        : efface la console et affiche un titre
#   Invoke-Step         : affiche une commande "PS> ..." puis l'execute

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
if (-not ("TP3Win" -as [type])) {
    Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public class TP3Win {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder sb, int max);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);

    // Fenetres visibles (avec titre) des processus donnes, dans l'ordre d'empilement (du dessus vers le dessous)
    public static IntPtr[] WindowsOf(uint[] pids) {
        System.Collections.Generic.List<IntPtr> list = new System.Collections.Generic.List<IntPtr>();
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            if (!IsWindowVisible(h) || GetWindowTextLength(h) == 0) return true;
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (Array.IndexOf(pids, pid) >= 0) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }
    public static string Title(IntPtr h) {
        System.Text.StringBuilder sb = new System.Text.StringBuilder(512);
        GetWindowText(h, sb, 512);
        return sb.ToString();
    }

    // Capture du contenu d'une fenetre, meme masquee par une autre (PW_RENDERFULLCONTENT = 2)
    public static Bitmap Print(IntPtr h) {
        RECT r; GetWindowRect(h, out r);
        int w = r.Right - r.Left, hh = r.Bottom - r.Top;
        if (w <= 0 || hh <= 0) return null;
        Bitmap bmp = new Bitmap(w, hh);
        using (Graphics g = Graphics.FromImage(bmp)) {
            IntPtr hdc = g.GetHdc();
            PrintWindow(h, hdc, 2);
            g.ReleaseHdc(hdc);
        }
        return bmp;
    }

    // Image vide (noire/uniforme) => la capture PrintWindow a echoue
    public static bool LooksBlank(Bitmap b) {
        Color first = b.GetPixel(b.Width / 2, b.Height / 2);
        int diff = 0;
        for (int i = 1; i < 40; i++) {
            Color c = b.GetPixel((b.Width * i) / 41, (b.Height * ((i * 7) % 40 + 1)) / 41);
            if (c.ToArgb() != first.ToArgb()) diff++;
        }
        return diff < 3;
    }

    // Plan B : mettre la fenetre au premier plan puis photographier sa zone d'ecran
    public static Bitmap Screen(IntPtr h) {
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero);
        SetForegroundWindow(h);
        System.Threading.Thread.Sleep(700);
        RECT r; GetWindowRect(h, out r);
        int w = r.Right - r.Left, hh = r.Bottom - r.Top;
        Bitmap bmp = new Bitmap(w, hh);
        using (Graphics g = Graphics.FromImage(bmp)) {
            g.CopyFromScreen(r.Left, r.Top, 0, 0, new Size(w, hh));
        }
        return bmp;
    }
}
"@
}
[void][TP3Win]::SetProcessDPIAware()
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}   # accents corrects

$script:RepoRoot    = Split-Path -Parent $PSScriptRoot
$script:CapturesDir = Join-Path $script:RepoRoot "docs\captures"
New-Item -ItemType Directory -Force $script:CapturesDir | Out-Null
$script:TermHwnd = [IntPtr]::Zero

function Get-TerminalWindow {
    # Remonte les processus parents jusqu'a trouver la fenetre (Windows Terminal ou console classique)
    $p = Get-CimInstance Win32_Process -Filter "ProcessId=$PID"
    for ($i = 0; $i -lt 8 -and $p; $i++) {
        $proc = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
        if ($proc -and $proc.MainWindowHandle -ne [IntPtr]::Zero) { return $proc.MainWindowHandle }
        $p = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.ParentProcessId)" -ErrorAction SilentlyContinue
    }
    $wt = Get-Process WindowsTerminal -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } | Select-Object -First 1
    if ($wt) { return $wt.MainWindowHandle }
    return [IntPtr]::Zero
}

function Save-Bitmap($bmp, [string]$Name) {
    $path = Join-Path $script:CapturesDir "$Name.png"
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Write-Host "[capture enregistree] docs\captures\$Name.png" -ForegroundColor Green
}

function Capture-Window([IntPtr]$hwnd) {
    if ([TP3Win]::IsIconic($hwnd) -or -not [TP3Win]::IsZoomed($hwnd)) {
        [void][TP3Win]::ShowWindow($hwnd, 3)   # agrandir (plein ecran)
        Start-Sleep -Milliseconds 800
    }
    $bmp = [TP3Win]::Print($hwnd)
    if ($bmp -eq $null -or [TP3Win]::LooksBlank($bmp)) {
        if ($bmp) { $bmp.Dispose() }
        $bmp = [TP3Win]::Screen($hwnd)
    }
    return $bmp
}

function Save-Capture {
    # Capture la fenetre du terminal qui execute ce script
    param([Parameter(Mandatory = $true)][string]$Name, [int]$DelaySeconds = 1)
    Start-Sleep -Seconds $DelaySeconds
    if ($script:TermHwnd -eq [IntPtr]::Zero) { $script:TermHwnd = Get-TerminalWindow }
    if ($script:TermHwnd -ne [IntPtr]::Zero) {
        Save-Bitmap (Capture-Window $script:TermHwnd) $Name
    } else {
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
        $g.Dispose()
        Save-Bitmap $bmp $Name
    }
}

function Save-WindowCapture {
    # Capture une fenetre dont le titre contient $TitleLike (ex. un onglet de navigateur)
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$TitleLike,
        [int]$TimeoutSeconds = 20
    )
    $hwnd = [IntPtr]::Zero
    for ($i = 0; $i -lt $TimeoutSeconds; $i++) {
        $w = Get-Process | Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero -and $_.MainWindowTitle -like "*$TitleLike*" } |
            Select-Object -First 1
        if ($w) { $hwnd = $w.MainWindowHandle; break }
        Start-Sleep -Seconds 1
    }
    if ($hwnd -eq [IntPtr]::Zero) {
        Write-Host "[capture impossible] aucune fenetre ne contient '$TitleLike'" -ForegroundColor Red
        return
    }
    Start-Sleep -Seconds 2   # laisser la page finir de s'afficher
    Save-Bitmap (Capture-Window $hwnd) $Name
}

function Show-Section {
    param([Parameter(Mandatory = $true)][string]$Title)
    Clear-Host
    $line = "=" * 78
    Write-Host $line -ForegroundColor Cyan
    Write-Host "  TP4 DevSecOps - Supply Chain & Policy-as-Code  |  $Title" -ForegroundColor Cyan
    Write-Host "  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  |  $env:COMPUTERNAME" -ForegroundColor DarkCyan
    Write-Host $line -ForegroundColor Cyan
}

function Invoke-Step {
    param([Parameter(Mandatory = $true)][string]$Command)
    Write-Host ""
    Write-Host "PS> $Command" -ForegroundColor Yellow
    Invoke-Expression $Command | Out-Host
}

function Invoke-Cmd {
    # Comme Invoke-Step, mais pour une commande native dont on veut aussi voir les erreurs
    # (stderr) en texte normal : utile pour montrer un refus de l'API Kubernetes.
    param([Parameter(Mandatory = $true)][string]$Command)
    Write-Host ""
    Write-Host "PS> $Command" -ForegroundColor Yellow
    cmd /c "$Command 2>&1" | Out-Host
}

function Get-EdgeWindows {
    $ids = @(Get-Process msedge -ErrorAction SilentlyContinue | ForEach-Object { [uint32]$_.Id })
    if ($ids.Count -eq 0) { return @() }
    return [TP3Win]::WindowsOf([uint32[]]$ids)
}

function Save-BrowserCapture {
    # Ouvre $Url dans une NOUVELLE fenetre Edge, la capture, puis ferme uniquement cette fenetre
    # (les fenetres et onglets deja ouverts ne sont jamais touches).
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Url,
        [int]$WaitSeconds = 12,
        [string]$Keys = ""      # touches envoyees avant la capture (ex. "^{-}{END}" : dezoom + bas de page)
    )
    $before = @(Get-EdgeWindows)
    Start-Process "msedge.exe" -ArgumentList @("--new-window", $Url)
    $hwnd = [IntPtr]::Zero
    for ($i = 0; $i -lt 20 -and $hwnd -eq [IntPtr]::Zero; $i++) {
        Start-Sleep -Milliseconds 500
        foreach ($h in @(Get-EdgeWindows)) { if ($before -notcontains $h) { $hwnd = $h; break } }
    }
    if ($hwnd -eq [IntPtr]::Zero) {
        Write-Host "[capture impossible] nouvelle fenetre Edge introuvable pour $Url" -ForegroundColor Red
        return
    }
    [void][TP3Win]::ShowWindow($hwnd, 3)
    Start-Sleep -Seconds $WaitSeconds
    Write-Host "  page : $([TP3Win]::Title($hwnd))" -ForegroundColor DarkGray
    if ($Keys) {
        [TP3Win]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero); [TP3Win]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
        [void][TP3Win]::SetForegroundWindow($hwnd)
        Start-Sleep -Milliseconds 800
        [System.Windows.Forms.SendKeys]::SendWait($Keys)
        Start-Sleep -Seconds 3
    }
    Save-Bitmap (Capture-Window $hwnd) $Name
    if ($Keys -and $Keys.Contains("^{-}")) {
        [void][TP3Win]::SetForegroundWindow($hwnd)
        [System.Windows.Forms.SendKeys]::SendWait("^0")   # remet le zoom du site a 100 %
        Start-Sleep -Milliseconds 500
    }
    [void][TP3Win]::PostMessage($hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)   # WM_CLOSE sur cette fenetre seulement
    Start-Sleep -Seconds 1
}

# ---------------------------------------------------------------------------
# Fonctions utilitaires (reprises du TP3)
# ---------------------------------------------------------------------------

filter ConvertTo-NativeText {
    # PowerShell 5.1 transforme chaque ligne de stderr d'un programme natif en ErrorRecord ;
    # une ligne vide devient "System.Management.Automation.RemoteException". On remet du texte simple.
    $t = "$_"
    if ($t -eq 'System.Management.Automation.RemoteException') { '' } else { $t }
}

function Invoke-Native {
    # Affiche "PS> exe args" puis execute la commande native ; stderr est affiche en texte normal
    # (utile pour montrer un refus : exec sans shell, RBAC...). Le code de sortie reste dans $LASTEXITCODE.
    param([Parameter(Mandatory = $true)][string]$Exe, [string[]]$Arguments = @(), [string]$Display = "")
    if (-not $Display) { $Display = "$Exe " + ($Arguments -join " ") }
    Write-Host ""
    Write-Host "PS> $Display" -ForegroundColor Yellow
    & $Exe @Arguments 2>&1 | ConvertTo-NativeText | Out-Host
}

function Hide-Secret([string]$Value) {
    if (-not $Value) { return "" }
    return $Value.Substring(0, [Math]::Min(4, $Value.Length)) + "****(masque, $($Value.Length) car.)"
}

function New-RandomHex([int]$Bytes = 32) {
    # Generateur cryptographique (et non Get-Random, qui n'est pas fait pour des secrets)
    $buf = New-Object byte[] $Bytes
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    $rng.GetBytes($buf); $rng.Dispose()
    return (($buf | ForEach-Object { $_.ToString("x2") }) -join "")
}

function New-RandomBase64([int]$Bytes = 32) {
    $buf = New-Object byte[] $Bytes
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    $rng.GetBytes($buf); $rng.Dispose()
    return [Convert]::ToBase64String($buf)
}

function Invoke-Api {
    # Appel HTTP affiche facon "curl", sans jamais afficher la cle en clair.
    param(
        [string]$Method = "GET",
        [Parameter(Mandatory = $true)][string]$Url,
        [string]$ApiKey = "",
        [string]$Json = "",
        [string]$KeyLabel = ""
    )
    $disp = "curl -X $Method $Url"
    if ($ApiKey) {
        $shown = if ($KeyLabel) { $KeyLabel } else { Hide-Secret $ApiKey }
        $disp += " -H `"X-API-Key: $shown`""
    }
    if ($Json) { $disp += " -d '$Json'" }
    Write-Host ""
    Write-Host "PS> $disp" -ForegroundColor Yellow
    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Method = $Method
        $req.Timeout = 15000
        if ($ApiKey) { $req.Headers.Add("X-API-Key", $ApiKey) }
        if ($Json) {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($Json)
            $req.ContentType = "application/json"
            $req.ContentLength = $bytes.Length
            $st = $req.GetRequestStream(); $st.Write($bytes, 0, $bytes.Length); $st.Close()
        }
        try { $resp = $req.GetResponse() }
        catch [System.Net.WebException] {
            $resp = $_.Exception.Response
            if (-not $resp) { throw }
        }
        $code = [int]$resp.StatusCode
        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
        $body = $reader.ReadToEnd(); $reader.Close(); $resp.Close()
    } catch {
        Write-Host "  ERREUR reseau : $($_.Exception.Message)" -ForegroundColor Red
        return [pscustomobject]@{ Code = 0; Body = "" }
    }
    $color = if ($code -ge 200 -and $code -lt 300) { "Green" } else { "Red" }
    Write-Host "HTTP $code" -ForegroundColor $color
    Write-Host $body
    return [pscustomobject]@{ Code = $code; Body = $body }
}

function Invoke-Trivy {
    # Utilise trivy s'il est installe, sinon l'image officielle aquasec/trivy (via Docker).
    param([Parameter(Mandatory = $true)][string[]]$TrivyArgs, [switch]$Quiet)
    $local = Get-Command trivy -ErrorAction SilentlyContinue
    if ($local) {
        $exe = "trivy"; $fullArgs = $TrivyArgs
        $display = "trivy " + ($TrivyArgs -join " ")
    } else {
        $exe = "docker"
        $fullArgs = @("run", "--rm",
            "-v", "/var/run/docker.sock:/var/run/docker.sock",
            "-v", "tp4-trivy-cache:/root/.cache/",
            "-v", "$($script:RepoRoot):/work", "-w", "/work",
            "aquasec/trivy:latest") + $TrivyArgs
        $display = "trivy " + ($TrivyArgs -join " ") + "   # (trivy execute via l'image aquasec/trivy)"
    }
    if ($Quiet) {
        & $exe @fullArgs 2>&1 | Out-Null
        return
    }
    Write-Host ""
    Write-Host "PS> $display" -ForegroundColor Yellow
    & $exe @fullArgs 2>&1 | ConvertTo-NativeText | Where-Object { $_ -notmatch '^\d{4}-\d\d-\d\dT.*\s(INFO|DEBUG)\s' } | Out-Host
}

function Show-TrivySummary {
    # Resume d'un rapport JSON Trivy : nombre de vulnerabilites par gravite et par type de paquet.
    param([Parameter(Mandatory = $true)][string]$JsonPath, [string]$Label = "")
    $r = Get-Content $JsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $vulns = @()
    $pkgs = 0
    foreach ($res in @($r.Results)) {
        if ($res.Packages) { $pkgs += @($res.Packages).Count }
        foreach ($v in @($res.Vulnerabilities)) {
            if ($v) { $vulns += [pscustomobject]@{ Class = $res.Class; Target = $res.Target; Sev = $v.Severity; Id = $v.VulnerabilityID; Pkg = $v.PkgName; Installed = $v.InstalledVersion; Fixed = $v.FixedVersion } }
        }
    }
    $count = @{}
    foreach ($s in "CRITICAL", "HIGH", "MEDIUM", "LOW", "UNKNOWN") { $count[$s] = @($vulns | Where-Object { $_.Sev -eq $s }).Count }
    $os = $r.Metadata.OS
    Write-Host ""
    Write-Host ("Image       : {0}" -f $r.ArtifactName) -ForegroundColor Cyan
    if ($os) { Write-Host ("OS detecte  : {0} {1}" -f $os.Family, $os.Name) -ForegroundColor Cyan }
    Write-Host ("Paquets     : {0} (OS + Python)" -f $pkgs) -ForegroundColor Cyan
    Write-Host ("Total vulns : {0}   CRITICAL={1}  HIGH={2}  MEDIUM={3}  LOW={4}  UNKNOWN={5}" -f $vulns.Count, $count["CRITICAL"], $count["HIGH"], $count["MEDIUM"], $count["LOW"], $count["UNKNOWN"]) -ForegroundColor Cyan
    $vulns | Group-Object Class | ForEach-Object {
        Write-Host ("   - {0,-12} : {1} vulnerabilites" -f $_.Name, $_.Count)
    }
    return [pscustomobject]@{ Label = $Label; Image = $r.ArtifactName; Packages = $pkgs; Total = $vulns.Count; Critical = $count["CRITICAL"]; High = $count["HIGH"]; Medium = $count["MEDIUM"]; Low = $count["LOW"]; Unknown = $count["UNKNOWN"]; Vulns = $vulns }
}
