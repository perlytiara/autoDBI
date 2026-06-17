param(
    [string]$IncomingRoot = "E:\SWITCH GAMES\_.INCOMING._",
    [string]$InstalledRoot = "E:\SWITCH GAMES\_.INSTALLED._",
    [string]$SwitchNameLike = "Switch*",
    [string]$InstallFolderLike = "*SD Card install*",
    [int]$PollSeconds = 2,
    [int]$CopyAppearTimeoutSeconds = 240,
    [int]$ConsumeTimeoutSeconds = 1800,
    [switch]$ManualConfirmEachFile,
    [switch]$UseMtpObservation,
    [switch]$DisableExplorerProgressMonitor,
    [int]$EstimatedTransferMbps = 40,
    [int]$PostCopyBufferSeconds = 20,
    [int]$SmallPackageFastPathMb = 32,
    [double]$SmallPackageFallbackWaitSeconds = 0.5,
    [switch]$NoRecursePackages,
    [switch]$SkipInstallVerification,
    [int]$InstallVerifyTimeoutSeconds = 180,
    [switch]$DeferInstallVerification,
    [int]$DeferVerifySettleSeconds = 15,
    [int]$CopyStallTimeoutSeconds = 600,
    [int]$FilesystemRetryCount = 6,
    [int]$FilesystemRetryDelaySeconds = 5,
    [switch]$VerifyOnly,
    [switch]$RequeueMissing,
    [string[]]$VerifyGames,
    [switch]$NoWaitConsume,
    [switch]$Loop,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$CopyHereFlags = 1044

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Linq;

public static class Win32CopyMonitor {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    public delegate bool EnumChildProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hWndParent, EnumChildProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Auto)] public static extern IntPtr SendMessage(IntPtr hWnd, int Msg, IntPtr wParam, IntPtr lParam);

    public const int PBM_GETPOS = 0x0400 + 8;
    public const int PBM_GETRANGE = 0x0400 + 7;

    public static string ClassName(IntPtr hWnd) {
        var sb = new StringBuilder(256);
        GetClassName(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    public static string WindowText(IntPtr hWnd) {
        var sb = new StringBuilder(512);
        GetWindowText(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    public static IntPtr[] GetExplorerOperationWindows() {
        var windows = new List<IntPtr>();
        EnumWindows((hWnd, lParam) => {
            if (!IsWindowVisible(hWnd)) return true;
            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            if (pid == 0) return true;
            string cls = ClassName(hWnd);
            if (cls == "OperationStatusWindow" || cls == "CabinetWClass" || cls == "#32770") {
                windows.Add(hWnd);
            }
            return true;
        }, IntPtr.Zero);
        return windows.ToArray();
    }

    public static int? GetProgressPercent(IntPtr hWnd) {
        IntPtr progress = IntPtr.Zero;
        EnumChildWindows(hWnd, (child, lParam) => {
            string cls = ClassName(child);
            if (cls == "msctls_progress32") {
                progress = child;
                return false;
            }
            return true;
        }, IntPtr.Zero);

        if (progress == IntPtr.Zero) return null;

        int pos = SendMessage(progress, PBM_GETPOS, IntPtr.Zero, IntPtr.Zero).ToInt32();
        int low = SendMessage(progress, PBM_GETRANGE, IntPtr.Zero, IntPtr.Zero).ToInt32();
        int high = SendMessage(progress, PBM_GETRANGE, new IntPtr(1), IntPtr.Zero).ToInt32();
        if (high <= low) return null;
        double pct = ((double)(pos - low) / (double)(high - low)) * 100.0;
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        return (int)Math.Round(pct);
    }

    public static string[] GetChildWindowTexts(IntPtr hWnd) {
        var texts = new List<string>();
        EnumChildWindows(hWnd, (child, lParam) => {
            string txt = WindowText(child);
            if (!string.IsNullOrWhiteSpace(txt)) {
                texts.Add(txt.Trim());
            }
            return true;
        }, IntPtr.Zero);
        return texts.Distinct().ToArray();
    }
}
"@

function Write-Log {
    param([string]$Message)
    Write-Host $Message
}

function Test-GameFile {
    param([System.IO.FileInfo]$File)
    $ext = $File.Extension.ToLowerInvariant()
    return @(".nsp", ".nsz", ".xci", ".xcz") -contains $ext
}

function Get-OrderedFiles {
    param([System.IO.FileInfo[]]$Files)

    if (-not $Files -or $Files.Count -eq 0) {
        return @()
    }

    $baseMarkers = @("base", "[base]", "(base)", " v0", "_v0", "-v0", "[v0]", "(v0)", "[0]")
    $updateMarkers = @("update", "[update]", "(update)", "patch", "upd", "[upd]", "(upd)")

    $base = @()
    $updates = @()
    $rest = @()

    foreach ($f in $Files) {
        $n = $f.Name.ToLowerInvariant()
        $isUpdate = $false
        foreach ($m in $updateMarkers) {
            if ($n.Contains($m)) {
                $updates += $f
                $isUpdate = $true
                break
            }
        }
        if ($isUpdate) { continue }

        $isBase = $false
        foreach ($m in $baseMarkers) {
            if ($n.Contains($m)) {
                $base += $f
                $isBase = $true
                break
            }
        }
        if ($isBase) { continue }

        $rest += $f
    }

    if ($base.Count -eq 0) {
        $base = @($Files | Sort-Object Length -Descending | Select-Object -First 1)
    } else {
        $base = @($base | Sort-Object Length -Descending | Select-Object -First 1)
    }

    $ordered = @()
    $ordered += $base[0]

    if ($updates.Count -gt 0) {
        $update = $updates | Sort-Object Length -Descending | Select-Object -First 1
        if ($update.FullName -ne $base[0].FullName) {
            $ordered += $update
        }
    }

    $used = @{}
    foreach ($u in $ordered) { $used[$u.FullName] = $true }

    $remaining = $Files | Where-Object { -not $used.ContainsKey($_.FullName) } | Sort-Object Name
    $ordered += $remaining

    return $ordered
}

function Normalize-Name {
    param([string]$Text)
    if (-not $Text) { return "" }
    $formD = $Text.Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $formD.ToCharArray()) {
        $cat = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch)
        if ($cat -ne [Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($ch)
        }
    }
    return (($sb.ToString().ToLowerInvariant()) -replace "[^a-z0-9]", "")
}

function Invoke-FilesystemRetry {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Action,
        [string]$Label = "filesystem operation"
    )
    $attempt = 0
    while ($true) {
        $attempt++
        try {
            return & $Action
        } catch [System.IO.IOException] {
            $msg = $_.Exception.Message
            if ($attempt -ge $FilesystemRetryCount) {
                Write-Log "[error] $Label failed after $attempt attempts: $msg"
                Write-Log "[hint] check that the source HDD is awake and connected (USB power saving / selective suspend can spin the drive down during long MTP copies)"
                throw
            }
            $delay = $FilesystemRetryDelaySeconds
            Write-Log "[retry] $Label hit IO error ('$msg'); waiting ${delay}s then retrying (attempt $attempt/$FilesystemRetryCount)"
            Start-Sleep -Seconds $delay
        } catch [System.UnauthorizedAccessException] {
            if ($attempt -ge 2) { throw }
            Start-Sleep -Seconds 1
        }
    }
}

function Wait-PathReady {
    param([Parameter(Mandatory = $true)][string]$Path, [int]$TimeoutSeconds = 60)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            if (Test-Path -LiteralPath $Path) {
                [void](Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop | Select-Object -First 1)
                return $true
            }
        } catch {
            Start-Sleep -Seconds 2
            continue
        }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Get-GameFiles {
    param([System.IO.DirectoryInfo]$GameFolder)
    return Invoke-FilesystemRetry -Label "enumerate '$($GameFolder.Name)'" -Action {
        if ($NoRecursePackages) {
            return @(Get-ChildItem -LiteralPath $GameFolder.FullName -File -ErrorAction Stop | Where-Object { Test-GameFile -File $_ } | Sort-Object FullName)
        }
        return @(Get-ChildItem -LiteralPath $GameFolder.FullName -File -Recurse -ErrorAction Stop | Where-Object { Test-GameFile -File $_ } | Sort-Object FullName)
    }
}

function Get-TitleIdsFromFiles {
    param([System.IO.FileInfo[]]$Files)

    $ids = @{}
    foreach ($f in $Files) {
        $matches = [regex]::Matches($f.Name, "[\[\(]([0-9A-Fa-f]{16})[\]\)]")
        foreach ($m in $matches) {
            $id = $m.Groups[1].Value.ToUpperInvariant()
            $ids[$id] = $true
        }
    }
    return @($ids.Keys | Sort-Object)
}

function Get-PrimaryTitleId {
    param([System.IO.FileInfo]$File)
    $m = [regex]::Match($File.Name, "[\[\(]([0-9A-Fa-f]{16})[\]\)]")
    if ($m.Success) {
        return $m.Groups[1].Value.ToUpperInvariant()
    }
    return $null
}

function Get-FileVersionFromName {
    param([System.IO.FileInfo]$File)
    $m = [regex]::Match($File.Name, "(?i)[\[\(]v([0-9]+)[\]\)]")
    if ($m.Success) {
        $v = 0
        if ([int]::TryParse($m.Groups[1].Value, [ref]$v)) {
            return $v
        }
    }
    return $null
}

function Should-InstallFile {
    param(
        [System.IO.FileInfo]$File,
        $CsvCatalog
    )

    if (-not $CsvCatalog -or -not $CsvCatalog.Available) {
        return @{
            Install = $true
            Reason = "csv_unavailable"
        }
    }

    $id = Get-PrimaryTitleId -File $File
    if (-not $id) {
        return @{
            Install = $true
            Reason = "no_id"
        }
    }

    if (Is-UpdateLikeId -TitleId $id) {
        $fileVersion = Get-FileVersionFromName -File $File
        $baseId = Get-BaseIdFromUpdateId -TitleId $id
        if ($CsvCatalog.ById.ContainsKey($id)) {
            return @{
                Install = $false
                Reason = "update_id_present"
            }
        }
        if ($baseId -and $CsvCatalog.ById.ContainsKey($baseId)) {
            $entry = $CsvCatalog.ById[$baseId]
            if ($fileVersion -ne $null) {
                if ($entry.Version -ge $fileVersion) {
                    return @{
                        Install = $false
                        Reason = "base_version_covers_update"
                    }
                }
            } elseif ($entry.Version -gt 0) {
                return @{
                    Install = $false
                    Reason = "base_has_nonzero_version"
                }
            }
        }
        return @{
            Install = $true
            Reason = "update_missing"
        }
    }

    # Base app or DLC package IDs: exact ID in CSV means already installed.
    if ($CsvCatalog.ById.ContainsKey($id)) {
        return @{
            Install = $false
            Reason = "id_present"
        }
    }
    return @{
        Install = $true
        Reason = "id_missing"
    }
}

function Filter-NeededFiles {
    param(
        [System.IO.FileInfo[]]$Files,
        $CsvCatalog
    )

    $needed = @()
    $skipped = @()
    foreach ($f in $Files) {
        $decision = Should-InstallFile -File $f -CsvCatalog $CsvCatalog
        if ($decision.Install) {
            $needed += $f
        } else {
            $skipped += [pscustomobject]@{
                Name = $f.Name
                Reason = $decision.Reason
            }
        }
    }
    return @{
        Needed = @($needed)
        Skipped = @($skipped)
    }
}

function Get-MissingTitleIds {
    param(
        [string[]]$TitleIds,
        $CsvCatalog
    )

    if (-not $CsvCatalog -or -not $CsvCatalog.Available) {
        return @($TitleIds)
    }

    $missing = @()
    foreach ($id in $TitleIds) {
        if ($CsvCatalog.ById.ContainsKey($id)) { continue }
        if (Is-UpdateLikeId -TitleId $id) {
            $baseId = Get-BaseIdFromUpdateId -TitleId $id
            if ($baseId -and $CsvCatalog.ById.ContainsKey($baseId) -and $CsvCatalog.ById[$baseId].Version -gt 0) {
                continue
            }
        }
        $missing += $id
    }
    return @($missing)
}

function Test-AllTitleIdsOnSwitch {
    param(
        [string[]]$TitleIds,
        $CsvCatalog
    )
    if (-not $TitleIds -or $TitleIds.Count -eq 0) { return $false }
    if (-not $CsvCatalog -or -not $CsvCatalog.Available) { return $false }
    return (@(Get-MissingTitleIds -TitleIds $TitleIds -CsvCatalog $CsvCatalog)).Count -eq 0
}

function Is-UpdateLikeId {
    param([string]$TitleId)
    if (-not $TitleId -or $TitleId.Length -ne 16) { return $false }
    return $TitleId.EndsWith("800")
}

function Get-BaseIdFromUpdateId {
    param([string]$TitleId)
    if (-not (Is-UpdateLikeId -TitleId $TitleId)) { return $null }
    try {
        $v = [UInt64]::Parse($TitleId, [Globalization.NumberStyles]::HexNumber)
        if ($v -lt 0x800) { return $null }
        $base = $v - 0x800
        return "{0:X16}" -f $base
    } catch {
        return $null
    }
}

function Build-CsvCatalog {
    param($InstalledGamesFolderNamespace)

    function Parse-CsvToCatalog {
        param([string]$Path)
        $lines = Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue
        $byId = @{}
        foreach ($line in $lines) {
            $m = [regex]::Match($line, "^0x([0-9A-Fa-f]{16}),([0-9]+),\""(.*)\""")
            if (-not $m.Success) { continue }
            $id = $m.Groups[1].Value.ToUpperInvariant()
            $version = 0
            [void][int]::TryParse($m.Groups[2].Value, [ref]$version)
            $name = $m.Groups[3].Value
            $byId[$id] = @{
                Version = $version
                Name = $name
                Raw = $line
            }
        }
        return $byId
    }

    $workspaceCsv = Join-Path $PSScriptRoot "InstalledApplications.csv"
    $csvCopyFlags = 1556 # SILENT + NOCONFIRMATION + NOERRORUI + NOCONFIRMMKDIR

    $csvItem = $InstalledGamesFolderNamespace.Items() | Where-Object { $_.Name -eq "InstalledApplications.csv" } | Select-Object -First 1
    if (-not $csvItem) {
        if (Test-Path -LiteralPath $workspaceCsv) {
            $cached = Parse-CsvToCatalog -Path $workspaceCsv
            if ($cached.Keys.Count -gt 0) {
                return @{
                    Available = $true
                    ById = $cached
                    TempPath = $null
                    TempDir = $null
                    Source = "workspace_cache_no_switch_csv"
                }
            }
        }
        return @{
            Available = $false
            ById = @{}
            TempPath = $null
            TempDir = $null
            Source = "not_found"
        }
    }

    $tempDir = Join-Path $env:TEMP ("autodbi-csv-" + [guid]::NewGuid().ToString("N"))
    New-Item -Path $tempDir -ItemType Directory -Force | Out-Null
    $tempPath = Join-Path $tempDir "InstalledApplications.csv"

    $shell = New-Object -ComObject Shell.Application
    $dest = $shell.Namespace($tempDir)
    try {
        $dest.CopyHere($csvItem, $csvCopyFlags)
    } catch {
        return @{
            Available = $false
            ById = @{}
            TempPath = $tempPath
            TempDir = $tempDir
            Source = "copy_error"
        }
    }

    $ok = $false
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Milliseconds 200
        if (Test-Path -LiteralPath $tempPath) {
            $ok = $true
            break
        }
    }

    if (-not $ok) {
        if (Test-Path -LiteralPath $workspaceCsv) {
            $cached = Parse-CsvToCatalog -Path $workspaceCsv
            if ($cached.Keys.Count -gt 0) {
                return @{
                    Available = $true
                    ById = $cached
                    TempPath = $tempPath
                    TempDir = $tempDir
                    Source = "workspace_cache_copy_timeout"
                }
            }
        }
        return @{
            Available = $false
            ById = @{}
            TempPath = $tempPath
            TempDir = $tempDir
            Source = "copy_timeout"
        }
    }
    $byId = Parse-CsvToCatalog -Path $tempPath

    # Always refresh local CSV from the current Switch-side CSV when available.
    try {
        Copy-Item -LiteralPath $tempPath -Destination $workspaceCsv -Force
    } catch {
        # Non-fatal: verification can still use the temp copy parsed above.
    }

    return @{
        Available = $true
        ById = $byId
        TempPath = $tempPath
        TempDir = $tempDir
        Source = "mtp_copy_fresh"
    }
}

function Cleanup-CsvCatalog {
    param($Catalog)
    if ($Catalog -and $Catalog.TempPath -and (Test-Path -LiteralPath $Catalog.TempPath)) {
        Remove-Item -LiteralPath $Catalog.TempPath -Force -ErrorAction SilentlyContinue
    }
    if ($Catalog -and $Catalog.TempDir -and (Test-Path -LiteralPath $Catalog.TempDir)) {
        Remove-Item -LiteralPath $Catalog.TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-GameFolderSourceLabel {
    param([System.IO.DirectoryInfo]$GameFolder)

    $full = $GameFolder.FullName.ToLowerInvariant()
    if ($full.StartsWith($InstalledRoot.ToLowerInvariant())) {
        return "installed_dir"
    }
    if ($full.StartsWith($IncomingRoot.ToLowerInvariant())) {
        return "incoming_dir"
    }
    return "other"
}

function Get-ShellContext {
    param(
        [switch]$RequireInstallFolder = $true
    )

    $shell = New-Object -ComObject Shell.Application
    $thisPc = $shell.Namespace(17)
    if (-not $thisPc) {
        throw "Could not open This PC shell namespace."
    }

    $switchItem = $thisPc.Items() | Where-Object { $_.Name -like $SwitchNameLike } | Select-Object -First 1
    if (-not $switchItem) {
        throw "Switch device not found. Connect Switch with DBI MTP first."
    }

    $switchRoot = $shell.Namespace($switchItem.Path)
    if (-not $switchRoot) {
        throw "Could not open Switch MTP namespace."
    }

    $installItem = $switchRoot.Items() | Where-Object { $_.Name -like $InstallFolderLike } | Select-Object -First 1
    $installFolder = $null
    if ($installItem) {
        $installFolder = $installItem.GetFolder
    } elseif ($RequireInstallFolder) {
        throw "Switch install folder not found by pattern: $InstallFolderLike"
    }
    if ($RequireInstallFolder -and -not $installFolder) {
        throw "Could not open Switch install folder namespace."
    }

    $installedGamesItem = $switchRoot.Items() | Where-Object { $_.Name -like "*Installed games*" } | Select-Object -First 1
    if (-not $installedGamesItem) {
        throw "Could not find Installed games folder on Switch."
    }

    $installedGamesFolder = $installedGamesItem.GetFolder
    if (-not $installedGamesFolder) {
        throw "Could not open Installed games folder namespace."
    }

    return @{
        Shell = $shell
        SwitchItem = $switchItem
        InstallItem = $installItem
        InstallFolder = $installFolder
        InstalledGamesItem = $installedGamesItem
        InstalledGamesFolder = $installedGamesFolder
    }
}

function Get-MtpItemByName {
    param(
        [Parameter(Mandatory = $true)]$FolderNamespace,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $items = $FolderNamespace.Items()
    foreach ($item in $items) {
        if ($item.Name -eq $Name) {
            return $item
        }
    }
    return $null
}

function Get-MtpNamesSet {
    param([Parameter(Mandatory = $true)]$FolderNamespace)

    $set = @{}
    $items = $FolderNamespace.Items()
    foreach ($item in $items) {
        if ($null -ne $item.Name -and $item.Name -ne "") {
            $set[$item.Name] = $true
        }
    }
    return $set
}

function Wait-MtpItemState {
    param(
        [Parameter(Mandatory = $true)]$FolderNamespace,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][bool]$ShouldExist,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds
    )

    $start = Get-Date
    $lastLogSecond = -1
    while (((Get-Date) - $start).TotalSeconds -lt $TimeoutSeconds) {
        $found = $null -ne (Get-MtpItemByName -FolderNamespace $FolderNamespace -Name $Name)
        if ($found -eq $ShouldExist) {
            return $true
        }
        $elapsed = [int]((Get-Date) - $start).TotalSeconds
        if ($elapsed -ne 0 -and ($elapsed % 10 -eq 0) -and $elapsed -ne $lastLogSecond) {
            $state = if ($ShouldExist) { "appear" } else { "be consumed" }
            Write-Log "[wait] still waiting for '$Name' to $state... (${elapsed}s)"
            $lastLogSecond = $elapsed
        }
        Start-Sleep -Seconds $PollSeconds
    }
    return $false
}

function Wait-MtpTransferSettled {
    param(
        [Parameter(Mandatory = $true)]$FolderNamespace,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$NamesBefore,
        [Parameter(Mandatory = $true)][int]$AppearTimeoutSeconds,
        [Parameter(Mandatory = $true)][int]$SettleTimeoutSeconds
    )

    $observedName = $null
    $startAppear = Get-Date
    $lastLogSecond = -1
    while (((Get-Date) - $startAppear).TotalSeconds -lt $AppearTimeoutSeconds) {
        $exact = Get-MtpItemByName -FolderNamespace $FolderNamespace -Name $Name
        if ($exact) {
            $observedName = $Name
            break
        }

        $items = $FolderNamespace.Items()
        foreach ($item in $items) {
            if ($null -eq $item.Name -or $item.Name -eq "") {
                continue
            }
            if (-not $NamesBefore.ContainsKey($item.Name)) {
                $observedName = $item.Name
                break
            }
        }
        if ($observedName) {
            break
        }

        $elapsed = [int]((Get-Date) - $startAppear).TotalSeconds
        if ($elapsed -ne 0 -and ($elapsed % 10 -eq 0) -and $elapsed -ne $lastLogSecond) {
            Write-Log "[wait] waiting for copied item to appear... (${elapsed}s)"
            $lastLogSecond = $elapsed
        }
        Start-Sleep -Seconds $PollSeconds
    }

    if (-not $observedName) {
        Write-Log "[warn] did not observe copied item appear by name or folder delta"
        return @{
            Appeared = $false
            ObservedName = $null
            Settled = $false
        }
    }

    Write-Log "[ok] appeared in Switch install folder as: $observedName"
    Write-Log "[wait] waiting for Explorer copy to settle..."

    $stableCount = 0
    $stableNeeded = 3
    $lastSize = -1L
    $start = Get-Date
    while (((Get-Date) - $start).TotalSeconds -lt $SettleTimeoutSeconds) {
        $item = Get-MtpItemByName -FolderNamespace $FolderNamespace -Name $observedName
        if (-not $item) {
            Write-Log "[ok] item disappeared during settle wait (likely consumed quickly)"
            return @{
                Appeared = $true
                ObservedName = $observedName
                Settled = $true
            }
        }

        $size = -1L
        try {
            $size = [long]$item.Size
        } catch {
            $size = -1L
        }

        if ($size -gt 0 -and $size -eq $lastSize) {
            $stableCount++
        } else {
            $stableCount = 0
        }
        $lastSize = $size

        if ($stableCount -ge $stableNeeded) {
            Write-Log "[ok] transfer settled at size: $size bytes"
            return @{
                Appeared = $true
                ObservedName = $observedName
                Settled = $true
            }
        }

        Start-Sleep -Seconds $PollSeconds
    }

    Write-Log "[warn] settle timeout reached; continuing"
    return @{
        Appeared = $true
        ObservedName = $observedName
        Settled = $false
    }
}

function Wait-EstimatedTransfer {
    param([Parameter(Mandatory = $true)][System.IO.FileInfo]$File)

    $bits = [double]$File.Length * 8.0
    $speedBits = [double]$EstimatedTransferMbps * 1000000.0
    if ($speedBits -le 0) {
        $speedBits = 40000000.0
    }

    $estimated = [int][Math]::Ceiling($bits / $speedBits)
    $waitSeconds = $estimated + $PostCopyBufferSeconds
    if ($waitSeconds -lt 5) { $waitSeconds = 5 }

    Write-Log "[wait] waiting ${waitSeconds}s (estimated transfer + buffer)"
    $elapsed = 0
    while ($elapsed -lt $waitSeconds) {
        Start-Sleep -Seconds 1
        $elapsed++
        if (($elapsed % 10) -eq 0 -or $elapsed -eq $waitSeconds) {
            Write-Log "[wait] ${elapsed}s / ${waitSeconds}s"
        }
    }
}

function Get-ExplorerCopyWindowHandles {
    $handles = @([Win32CopyMonitor]::GetExplorerOperationWindows())
    $result = @{}
    foreach ($h in $handles) {
        if ($h -ne [IntPtr]::Zero) {
            $key = $h.ToInt64().ToString()
            $result[$key] = $h
        }
    }
    return $result
}

function Wait-ExplorerCopyCompletion {
    param(
        [Parameter(Mandatory = $true)]$BeforeHandles,
        [Parameter(Mandatory = $true)][string]$FileName,
        [int]$StartTimeoutSeconds = 30,
        [int]$MaxMonitorSeconds = 7200,
        [switch]$SuppressNoWindowWarning
    )

    $startedAt = Get-Date
    $activeHandle = $null
    while (((Get-Date) - $startedAt).TotalSeconds -lt $StartTimeoutSeconds) {
        $now = Get-ExplorerCopyWindowHandles
        foreach ($k in $now.Keys) {
            if (-not $BeforeHandles.ContainsKey($k)) {
                $activeHandle = $now[$k]
                break
            }
        }
        if ($activeHandle) { break }
        Start-Sleep -Seconds 1
    }

    if (-not $activeHandle) {
        if (-not $SuppressNoWindowWarning) {
            Write-Log "[warn] copy window not detected quickly; fallback to estimated wait"
        }
        return $false
    }

    Write-Log "[ok] monitoring Explorer copy progress..."
    $monitorStart = Get-Date
    $lastDisplaySecond = -1
    $spinner = @("|", "/", "-", "\")
    $lastEta = ""
    $lastProgressChangeAt = Get-Date
    $lastFingerprint = $null
    $stallSeconds = $CopyStallTimeoutSeconds
    if ($stallSeconds -lt 60) { $stallSeconds = 60 }
    while (((Get-Date) - $monitorStart).TotalSeconds -lt $MaxMonitorSeconds) {
        $elapsed = [int]((Get-Date) - $monitorStart).TotalSeconds
        if (-not [Win32CopyMonitor]::IsWindow($activeHandle)) {
            Write-Host ""
            Write-Log "[ok] Explorer copy window closed for: $FileName"
            return $true
        }

        $pct = [Win32CopyMonitor]::GetProgressPercent($activeHandle)
        $etaText = ""
        try {
            $texts = [Win32CopyMonitor]::GetChildWindowTexts($activeHandle)
            foreach ($t in $texts) {
                if ($t -match '(?i)(remaining|left|restant|eta|time)' -or $t -match '(?i)\b\d+\s*(second|sec|minute|min|hour|hr)s?\b') {
                    $etaText = $t
                    break
                }
            }
            if (-not $etaText) {
                $titleText = [Win32CopyMonitor]::WindowText($activeHandle)
                if ($titleText -match '(?i)(remaining|left|restant|eta|time)') {
                    $etaText = $titleText
                }
            }
        } catch {
            $etaText = ""
        }

        $etaSuffix = ""
        if ($etaText) {
            $etaSuffix = " | ETA: $etaText"
            $lastEta = $etaText
        } elseif ($lastEta) {
            $etaSuffix = " | ETA: $lastEta"
        }

        $fingerprint = "$pct|$etaText"
        if ($fingerprint -ne $lastFingerprint) {
            $lastFingerprint = $fingerprint
            $lastProgressChangeAt = Get-Date
        }

        $sinceProgress = [int]((Get-Date) - $lastProgressChangeAt).TotalSeconds
        if ($elapsed -ge 60 -and $sinceProgress -ge $stallSeconds) {
            Write-Host ""
            Write-Log "[warn] copy appears stalled (no Explorer progress for ${sinceProgress}s on '$FileName'); aborting wait and continuing"
            Write-Log "[hint] common causes: DBI's MTP buffer full from prior queue, USB HDD spun down, or USB selective suspend"
            return $false
        }

        if ($elapsed -ne $lastDisplaySecond) {
            if ($pct -ne $null) {
                $barLen = 20
                $filled = [Math]::Min($barLen, [Math]::Max(0, [int]([Math]::Floor($pct / 100.0 * $barLen))))
                $bar = ("#" * $filled) + ("-" * ($barLen - $filled))
                $stallTag = if ($sinceProgress -ge 30) { " | stalled ${sinceProgress}s" } else { "" }
                $line = "[progress] [$bar] $pct% ${elapsed}s - $FileName$etaSuffix$stallTag"
            } else {
                $spin = $spinner[$elapsed % $spinner.Length]
                $stallTag = if ($sinceProgress -ge 30) { " | stalled ${sinceProgress}s" } else { "" }
                $line = "[progress] [$spin] ${elapsed}s - $FileName$etaSuffix$stallTag"
            }
            Write-Host ("`r" + $line.PadRight(140)) -NoNewline
            $lastDisplaySecond = $elapsed
        }

        Start-Sleep -Seconds 1
    }

    Write-Host ""
    Write-Log "[warn] explorer monitor timeout reached; fallback to estimated wait"
    return $false
}

function Ensure-PathExists {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Label
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "$Label not found: $Path"
    }
}

function Get-UniquePath {
    param([Parameter(Mandatory = $true)][string]$DesiredPath)

    if (-not (Test-Path -LiteralPath $DesiredPath)) {
        return $DesiredPath
    }

    $dir = Split-Path -Path $DesiredPath -Parent
    $name = [System.IO.Path]::GetFileNameWithoutExtension($DesiredPath)
    $ext = [System.IO.Path]::GetExtension($DesiredPath)
    $n = 1
    while ($true) {
        $candidate = Join-Path $dir ($name + "__dup" + $n + $ext)
        if (-not (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
        $n++
    }
}

function Merge-DirectoryIntoTarget {
    param(
        [Parameter(Mandatory = $true)][string]$SourceDir,
        [Parameter(Mandatory = $true)][string]$TargetDir
    )

    $sourceFiles = @(Get-ChildItem -LiteralPath $SourceDir -File -Recurse -ErrorAction SilentlyContinue)
    foreach ($src in $sourceFiles) {
        $relative = $src.FullName.Substring($SourceDir.Length).TrimStart("\")
        $dest = Join-Path $TargetDir $relative
        $destParent = Split-Path -Path $dest -Parent
        if (-not (Test-Path -LiteralPath $destParent)) {
            if ($DryRun) {
                Write-Log "[dry-run] would create subfolder: $destParent"
            } else {
                New-Item -Path $destParent -ItemType Directory -Force | Out-Null
            }
        }

        if (-not (Test-Path -LiteralPath $dest)) {
            if ($DryRun) {
                Write-Log "[dry-run] would move file '$($src.FullName)' -> '$dest'"
            } else {
                Move-Item -LiteralPath $src.FullName -Destination $dest
            }
            continue
        }

        $destInfo = Get-Item -LiteralPath $dest
        if ($destInfo.Length -eq $src.Length) {
            # Same-size duplicate: keep existing target and drop source duplicate.
            if ($DryRun) {
                Write-Log "[dry-run] would drop duplicate source file: $($src.FullName)"
            } else {
                Remove-Item -LiteralPath $src.FullName -Force
            }
            continue
        }

        # Collision with different content/size: keep both by renaming moved source file.
        $alt = Get-UniquePath -DesiredPath $dest
        if ($DryRun) {
            Write-Log "[dry-run] would move conflicting file '$($src.FullName)' -> '$alt'"
        } else {
            Move-Item -LiteralPath $src.FullName -Destination $alt
        }
    }

    if ($DryRun) {
        Write-Log "[dry-run] would remove emptied source folder: $SourceDir"
        return
    }

    # Remove empty directories from deepest to shallowest.
    $dirs = @(Get-ChildItem -LiteralPath $SourceDir -Directory -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName -Descending)
    foreach ($d in $dirs) {
        try { Remove-Item -LiteralPath $d.FullName -Force } catch {}
    }
    try { Remove-Item -LiteralPath $SourceDir -Force } catch {}
}

function Move-GameFolderToInstalled {
    param([System.IO.DirectoryInfo]$GameFolder)

    $target = Join-Path $InstalledRoot $GameFolder.Name
    if (-not (Test-Path -LiteralPath $target)) {
        if ($DryRun) {
            Write-Log "[dry-run] move '$($GameFolder.FullName)' -> '$target'"
            return
        }
        Move-Item -LiteralPath $GameFolder.FullName -Destination $target
        Write-Log "[done] moved to installed: $target"
        return
    }

    Write-Log "[merge] target already exists, merging into canonical folder: $target"
    Merge-DirectoryIntoTarget -SourceDir $GameFolder.FullName -TargetDir $target
    Write-Log "[done] merged into installed: $target"
}

function Verify-GameInstalled {
    param(
        [Parameter(Mandatory = $true)]$InstalledGamesFolderNamespace,
        [Parameter(Mandatory = $true)][string]$GameName,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds
    )

    $targetNorm = Normalize-Name -Text $GameName
    $start = Get-Date
    $lastLogSecond = -1

    while (((Get-Date) - $start).TotalSeconds -lt $TimeoutSeconds) {
        $items = $InstalledGamesFolderNamespace.Items()
        foreach ($item in $items) {
            $name = $item.Name
            if (-not $name) { continue }
            $norm = Normalize-Name -Text $name
            if (-not $norm) { continue }
            if ($norm.Contains($targetNorm) -or $targetNorm.Contains($norm)) {
                return @{
                    Verified = $true
                    MatchedName = $name
                }
            }
        }

        $elapsed = [int]((Get-Date) - $start).TotalSeconds
        if ($elapsed -ne 0 -and ($elapsed % 10 -eq 0) -and $elapsed -ne $lastLogSecond) {
            Write-Log "[wait] install verify pending for '$GameName' (${elapsed}s)"
            $lastLogSecond = $elapsed
        }
        Start-Sleep -Seconds $PollSeconds
    }

    return @{
        Verified = $false
        MatchedName = $null
    }
}

function Resolve-VerifyTargets {
    if ($VerifyGames -and $VerifyGames.Count -gt 0) {
        $targets = @()
        $seen = @{}
        $allCandidates = @()
        $allCandidates += @(Get-ChildItem -LiteralPath $InstalledRoot -Directory -ErrorAction SilentlyContinue)
        $allCandidates += @(Get-ChildItem -LiteralPath $IncomingRoot -Directory -ErrorAction SilentlyContinue)

        foreach ($wanted in $VerifyGames) {
            $wantedNorm = Normalize-Name -Text $wanted
            foreach ($dir in $allCandidates) {
                $dn = Normalize-Name -Text $dir.Name
                if (-not $dn) { continue }
                if ($dn.Contains($wantedNorm) -or $wantedNorm.Contains($dn)) {
                    $key = $dir.FullName.ToLowerInvariant()
                    if (-not $seen.ContainsKey($key)) {
                        $seen[$key] = $true
                        $targets += $dir
                    }
                }
            }
        }
        return @($targets | Sort-Object Name)
    }

    # Default: verify both installed and incoming so we can archive complete incoming games first.
    $byNorm = @{}
    $installedDirs = @(Get-ChildItem -LiteralPath $InstalledRoot -Directory -ErrorAction SilentlyContinue)
    $incomingDirs = @(Get-ChildItem -LiteralPath $IncomingRoot -Directory -ErrorAction SilentlyContinue)

    foreach ($dir in $installedDirs) {
        $norm = Normalize-Name -Text $dir.Name
        if ($norm) { $byNorm[$norm] = $dir }
    }
    foreach ($dir in $incomingDirs) {
        $norm = Normalize-Name -Text $dir.Name
        if (-not $norm) { continue }
        # Prefer incoming folder when the same game exists in both places.
        $byNorm[$norm] = $dir
    }

    return @($byNorm.Values | Sort-Object Name)
}

function Invoke-VerifyOnly {
    param(
        [switch]$Quiet
    )

    Write-Log "[verify] quick verify mode enabled"
    $ctx = Get-ShellContext -RequireInstallFolder:$false
    Write-Log "[ok] Switch detected: $($ctx.SwitchItem.Name)"

    $installedEntries = @()
    if ($ctx.InstalledGamesFolder) {
        $installedEntries = @(
            $ctx.InstalledGamesFolder.Items() |
                Where-Object {
                    $_.Name -and
                    $_.Name -ne "InstalledApplications.csv" -and
                    $_.Name -notlike "*.nsp" -and
                    $_.Name -notlike "*.xci" -and
                    $_.Name -notlike "*.xcz" -and
                    $_.Name -notlike "*.nsz"
                } |
                Select-Object -ExpandProperty Name
        )
    }

    $csvCatalog = Build-CsvCatalog -InstalledGamesFolderNamespace $ctx.InstalledGamesFolder
    if (-not $Quiet) {
        if ($csvCatalog.Available) {
            Write-Log "[verify] CSV catalog loaded: $($csvCatalog.ById.Keys.Count) entries ($($csvCatalog.Source))"
        } else {
            Write-Log "[warn] CSV catalog unavailable ($($csvCatalog.Source)); using name-based verify only"
        }
    }

    $pendingEntries = @()
    if ($ctx.InstallFolder) {
        $pendingEntries = @(
            $ctx.InstallFolder.Items() |
                Where-Object { $_.Name } |
                Select-Object -ExpandProperty Name
        )
    }

    $targets = @(Resolve-VerifyTargets)
    if (-not $targets -or $targets.Count -eq 0) {
        Write-Log "[verify] no target folders found for verification."
        Cleanup-CsvCatalog -Catalog $csvCatalog
        return 0
    }

    $rows = @()
    foreach ($folder in $targets) {
        $files = @(Get-GameFiles -GameFolder $folder)
        $ids = @(Get-TitleIdsFromFiles -Files $files)
        $folderNorm = Normalize-Name -Text $folder.Name

        $installedMatch = $false
        foreach ($name in $installedEntries) {
            $n = Normalize-Name -Text $name
            if (-not $n) { continue }
            if ($n.Contains($folderNorm) -or $folderNorm.Contains($n)) {
                $installedMatch = $true
                break
            }
        }

        $pendingMatch = $false
        foreach ($p in $pendingEntries) {
            $pn = Normalize-Name -Text $p
            if ($pn.Contains($folderNorm) -or $folderNorm.Contains($pn)) {
                $pendingMatch = $true
                break
            }
            foreach ($id in $ids) {
                if ($p.ToUpperInvariant().Contains($id)) {
                    $pendingMatch = $true
                    break
                }
            }
            if ($pendingMatch) { break }
        }

        $missingIds = @()
        $presentIds = @()
        if ($csvCatalog.Available -and $ids.Count -gt 0) {
            $missingIds = @(Get-MissingTitleIds -TitleIds $ids -CsvCatalog $csvCatalog)
            $presentIds = @($ids | Where-Object { $missingIds -notcontains $_ })
        }

        $status = "missing_on_switch"
        if ($csvCatalog.Available) {
            if ($missingIds.Count -eq 0 -and $ids.Count -gt 0) {
                $status = "installed"
            } elseif ($pendingMatch) {
                $status = "pending_sd_install"
            } elseif ($installedMatch -and $ids.Count -eq 0) {
                $status = "installed"
            }
        } else {
            if ($installedMatch) {
                $status = "installed"
            } elseif ($pendingMatch) {
                $status = "pending_sd_install"
            }
        }

        $rows += [pscustomobject]@{
            Game = $folder.Name
            Source = Get-GameFolderSourceLabel -GameFolder $folder
            Packages = $files.Count
            TitleIds = ($ids -join ",")
            MissingIds = ($missingIds -join ",")
            MissingIdList = @($missingIds)
            Status = $status
        }
    }

    $missing = @($rows | Where-Object { $_.Status -eq "missing_on_switch" })
    $pending = @($rows | Where-Object { $_.Status -eq "pending_sd_install" })
    $installed = @($rows | Where-Object { $_.Status -eq "installed" })
    if (-not $Quiet) {
        Write-Log ""
        Write-Log "[verify] results:"
        $rows | Sort-Object Game | Format-Table -AutoSize
        Write-Log ""
        Write-Log "[verify] summary: installed=$($installed.Count), pending=$($pending.Count), missing=$($missing.Count)"

        if ($missing.Count -gt 0) {
            Write-Log "[verify] missing titles:"
            $missing | Sort-Object Game | ForEach-Object {
                $line = "  - " + $_.Game
                if ($_.MissingIds) {
                    $line += " (missing IDs: " + $_.MissingIds + ")"
                }
                Write-Log $line
            }
        }
    }

    Cleanup-CsvCatalog -Catalog $csvCatalog
    return @{
        Rows = $rows
        Installed = $installed
        Pending = $pending
        Missing = $missing
    }
}

function Archive-CompleteFromIncoming {
    param($VerifyReport)

    if (-not $VerifyReport -or -not $VerifyReport.Installed) {
        return 0
    }

    $archived = 0
    foreach ($row in @($VerifyReport.Installed)) {
        if ($row.Source -ne "incoming_dir") { continue }

        $folderPath = Join-Path $IncomingRoot $row.Game
        if (-not (Test-Path -LiteralPath $folderPath)) { continue }

        $folder = Get-Item -LiteralPath $folderPath
        Write-Log "[archive] all packages on Switch; moving incoming -> installed: $($row.Game)"
        Move-GameFolderToInstalled -GameFolder $folder
        $archived++
    }

    if ($archived -gt 0) {
        Write-Log "[archive] moved $archived fully-installed game(s) from incoming to installed"
    } else {
        Write-Log "[archive] no incoming games were fully installed on Switch"
    }

    return $archived
}

function Requeue-MissingFromInstalled {
    param($MissingRows)

    Ensure-PathExists -Path $IncomingRoot -Label "Incoming root"
    Ensure-PathExists -Path $InstalledRoot -Label "Installed root"

    $moved = 0
    $seenGames = @{}
    foreach ($row in $MissingRows) {
        $game = [string]$row.Game
        $gameKey = Normalize-Name -Text $game
        if ($seenGames.ContainsKey($gameKey)) {
            continue
        }
        $seenGames[$gameKey] = $true

        if ($row.PSObject.Properties.Name -contains "Source" -and $row.Source -eq "incoming_dir") {
            Write-Log "[requeue] skip '$game' - already in incoming; queue pass will install missing packages only"
            continue
        }

        $candidate = Join-Path $InstalledRoot $game
        if (-not (Test-Path -LiteralPath $candidate)) {
            $incomingCandidate = Join-Path $IncomingRoot $game
            if (Test-Path -LiteralPath $incomingCandidate) {
                Write-Log "[requeue] skip '$game' - folder is in incoming, not installed"
                continue
            }
            Write-Log "[warn] missing game folder not found in installed or incoming: $game"
            continue
        }

        $missingIds = @()
        if ($row.PSObject.Properties.Name -contains "MissingIdList") {
            $missingIds = @($row.MissingIdList)
        }

        $destRoot = Join-Path $IncomingRoot $game
        if (-not (Test-Path -LiteralPath $destRoot)) {
            if ($DryRun) {
                Write-Log "[dry-run] would create incoming folder: $destRoot"
            } else {
                New-Item -Path $destRoot -ItemType Directory -Force | Out-Null
            }
        }

        $files = @(Get-GameFiles -GameFolder (Get-Item -LiteralPath $candidate))
        if (-not $files -or $files.Count -eq 0) {
            Write-Log "[warn] no package files found under installed folder: $game"
            continue
        }

        $queuedThisGame = 0
        foreach ($file in $files) {
            $fid = Get-PrimaryTitleId -File $file
            if (-not $fid) { continue }
            if ($missingIds.Count -gt 0 -and -not ($missingIds -contains $fid)) {
                continue
            }

            $rel = $file.FullName.Substring($candidate.Length).TrimStart("\")
            $destFile = Join-Path $destRoot $rel
            $destDir = Split-Path -Path $destFile -Parent
            if (-not (Test-Path -LiteralPath $destDir)) {
                if ($DryRun) {
                    Write-Log "[dry-run] would create subfolder: $destDir"
                } else {
                    New-Item -Path $destDir -ItemType Directory -Force | Out-Null
                }
            }

            if ($DryRun) {
                Write-Log "[dry-run] would move missing package: '$($file.FullName)' -> '$destFile'"
            } else {
                Write-Log "[requeue] moving missing package: $($file.Name)"
                Move-Item -LiteralPath $file.FullName -Destination $destFile -Force
                Write-Log "[requeue] moved missing package: $($file.Name)"
            }
            $queuedThisGame++
            $moved++
        }

        if ($queuedThisGame -eq 0) {
            Write-Log "[warn] no matching missing package files found to queue for: $game"
        } else {
            Write-Log "[requeue] moved $queuedThisGame missing package(s) to incoming for: $game"
        }
    }
    Write-Log "[requeue] total missing package files moved to incoming: $moved"
}

function Copy-FileToMtp {
    param(
        [Parameter(Mandatory = $true)][System.IO.FileInfo]$File,
        [Parameter(Mandatory = $true)]$InstallFolderNamespace
    )

    if ($DryRun) {
        Write-Log "[dry-run] copy '$($File.FullName)' -> Switch"
        return
    }

    Write-Log "[copy] $($File.Name) ($([Math]::Round($File.Length / 1GB, 2)) GB)"
    $namesBefore = Get-MtpNamesSet -FolderNamespace $InstallFolderNamespace
    $explorerBefore = Get-ExplorerCopyWindowHandles

    $maxAttempts = 3
    $attempt = 0
    $copyStarted = $false
    while ($attempt -lt $maxAttempts -and -not $copyStarted) {
        $attempt++
        try {
            $InstallFolderNamespace.CopyHere($File.FullName, $CopyHereFlags)
            $copyStarted = $true
        } catch {
            Write-Log "[warn] CopyHere attempt $attempt failed: $($_.Exception.Message)"
            if ($attempt -lt $maxAttempts) {
                Start-Sleep -Seconds $PollSeconds
            }
        }
    }

    if (-not $copyStarted) {
        throw "Failed to start copy for '$($File.Name)' after $maxAttempts attempts."
    }

    if ($ManualConfirmEachFile) {
        Write-Log "[wait] confirm when this file is done in Explorer/DBI."
        [void](Read-Host "Press Enter to continue to next file")
        return
    }

    if (-not $DisableExplorerProgressMonitor) {
        $smallBytes = [int64]$SmallPackageFastPathMb * 1024 * 1024
        $isSmall = $File.Length -le $smallBytes
        $startTimeout = if ($isSmall) { 3 } else { 30 }
        $monitored = Wait-ExplorerCopyCompletion `
            -BeforeHandles $explorerBefore `
            -FileName $File.Name `
            -StartTimeoutSeconds $startTimeout `
            -SuppressNoWindowWarning:$isSmall
        if ($monitored) {
            return
        }
    }

    $smallBytes = [int64]$SmallPackageFastPathMb * 1024 * 1024
    if ($File.Length -le $smallBytes) {
        Write-Log "[fast] small package fallback: assuming queued without long wait"
        if ($SmallPackageFallbackWaitSeconds -gt 0) {
            $waitMs = [int][Math]::Round($SmallPackageFallbackWaitSeconds * 1000.0)
            if ($waitMs -gt 0) {
                Start-Sleep -Milliseconds $waitMs
            }
        }
        return
    }

    if (-not $UseMtpObservation) {
        Wait-EstimatedTransfer -File $File
        return
    }

    $transferResult = Wait-MtpTransferSettled `
            -FolderNamespace $InstallFolderNamespace `
            -Name $File.Name `
            -NamesBefore $namesBefore `
            -AppearTimeoutSeconds $CopyAppearTimeoutSeconds `
            -SettleTimeoutSeconds $ConsumeTimeoutSeconds

    if (-not $transferResult.Appeared) {
        Write-Log "[warn] could not verify copy appearance; continuing carefully"
    }

    if (-not $NoWaitConsume) {
        if ($transferResult.ObservedName) {
            Write-Log "[wait] waiting for Switch/DBI to consume file..."
            $consumed = Wait-MtpItemState -FolderNamespace $InstallFolderNamespace -Name $transferResult.ObservedName -ShouldExist $false -TimeoutSeconds $ConsumeTimeoutSeconds
            if ($consumed) {
                Write-Log "[ok] consumed: $($transferResult.ObservedName)"
            } else {
                Write-Log "[warn] consume timeout reached; continuing"
            }
        } else {
            Write-Log "[warn] skipped consume wait because item name could not be identified"
        }
    }
}

function Process-Queue {
    $ctx = Get-ShellContext
    Write-Log "[ok] Switch detected: $($ctx.SwitchItem.Name)"
    Write-Log "[ok] Install target: $($ctx.InstallItem.Name)"
    $csvCatalog = Build-CsvCatalog -InstalledGamesFolderNamespace $ctx.InstalledGamesFolder
    if ($csvCatalog.Available) {
        Write-Log "[ok] CSV install catalog loaded: $($csvCatalog.ById.Keys.Count) entries ($($csvCatalog.Source))"
    } else {
        Write-Log "[warn] CSV install catalog unavailable ($($csvCatalog.Source)); package-level skip disabled"
    }

    if (-not (Wait-PathReady -Path $IncomingRoot -TimeoutSeconds 30)) {
        Write-Log "[warn] Incoming root '$IncomingRoot' is not ready (device unresponsive). Waiting up to 60s more..."
        if (-not (Wait-PathReady -Path $IncomingRoot -TimeoutSeconds 60)) {
            Write-Log "[error] Incoming root still not ready; aborting queue processing"
            Cleanup-CsvCatalog -Catalog $csvCatalog
            return $false
        }
    }
    $gameFolders = @(Invoke-FilesystemRetry -Label "list incoming folders" -Action {
        Get-ChildItem -LiteralPath $IncomingRoot -Directory -ErrorAction Stop | Sort-Object Name
    })
    if (-not $gameFolders -or $gameFolders.Length -eq 0) {
        Write-Log "[idle] no game folders in incoming"
        Cleanup-CsvCatalog -Catalog $csvCatalog
        return $false
    }

    $totalGames = $gameFolders.Length
    $gameIndex = 0
    $deferredVerify = @()
    foreach ($gameFolder in $gameFolders) {
        $gameIndex++
        Write-Log ""
        Write-Log "[game] $gameIndex/$totalGames -> $($gameFolder.Name)"

        $allFiles = @(Get-GameFiles -GameFolder $gameFolder)
        if (-not $allFiles -or $allFiles.Length -eq 0) {
            Write-Log "[skip] no NSP/NSZ/XCI/XCZ files in folder"
            Write-Log "[skip] folder stays in incoming because no install packages were found"
            continue
        }

        $filtered = Filter-NeededFiles -Files $allFiles -CsvCatalog $csvCatalog
        $allFiles = @($filtered.Needed)
        $skipped = @($filtered.Skipped)
        if ($skipped.Count -gt 0) {
            Write-Log "[plan] skipped already-installed packages: $($skipped.Count)"
        }
        if (-not $allFiles -or $allFiles.Length -eq 0) {
            Write-Log "[ok] all package IDs already on Switch; archiving to installed"
            Move-GameFolderToInstalled -GameFolder $gameFolder
            continue
        }

        $ordered = @(Get-OrderedFiles -Files $allFiles)
        Write-Log "[plan] transfer order:"
        $i = 0
        foreach ($f in $ordered) {
            $i++
            $sizeGb = [Math]::Round($f.Length / 1GB, 2)
            $rel = $f.FullName.Substring($gameFolder.FullName.Length).TrimStart("\")
            Write-Log "  $i. $rel (${sizeGb} GB)"
        }

        $fileIndex = 0
        foreach ($file in $ordered) {
            $fileIndex++
            Write-Log "[file] $fileIndex/$($ordered.Length)"
            $ctx = Get-ShellContext
            Copy-FileToMtp -File $file -InstallFolderNamespace $ctx.InstallFolder
        }

        if ($SkipInstallVerification) {
            Write-Log "[warn] install verification skipped by flag"
            Move-GameFolderToInstalled -GameFolder $gameFolder
            continue
        }

        if ($DeferInstallVerification) {
            $orderedIds = @(Get-TitleIdsFromFiles -Files $ordered)
            $deferredVerify += [pscustomobject]@{
                Folder   = $gameFolder
                Name     = $gameFolder.Name
                TitleIds = $orderedIds
                FileCount = $ordered.Length
            }
            Write-Log "[queued] $($gameFolder.Name) -> $($ordered.Length) file(s); deferring verify to end of run"
            continue
        }

        $ctx = Get-ShellContext
        Write-Log "[verify] checking Switch Installed games for '$($gameFolder.Name)'..."
        $verify = Verify-GameInstalled `
            -InstalledGamesFolderNamespace $ctx.InstalledGamesFolder `
            -GameName $gameFolder.Name `
            -TimeoutSeconds $InstallVerifyTimeoutSeconds

        if ($verify.Verified) {
            Write-Log "[ok] verified install by entry: $($verify.MatchedName)"
            Move-GameFolderToInstalled -GameFolder $gameFolder
        } else {
            Write-Log "[warn] verification failed for '$($gameFolder.Name)'; leaving folder in incoming for retry/manual check"
        }
    }

    if ($DeferInstallVerification -and $deferredVerify.Count -gt 0) {
        Write-Log ""
        Write-Log "[verify] all transfers queued; waiting ${DeferVerifySettleSeconds}s for DBI to drain before final verify..."
        Start-Sleep -Seconds $DeferVerifySettleSeconds

        $ctxFinal = $null
        try {
            $ctxFinal = Get-ShellContext -RequireInstallFolder:$false
        } catch {
            Write-Log "[warn] could not re-acquire Switch shell context for final verify: $($_.Exception.Message)"
        }

        Cleanup-CsvCatalog -Catalog $csvCatalog
        $freshCatalog = $null
        if ($ctxFinal -and $ctxFinal.InstalledGamesFolder) {
            $freshCatalog = Build-CsvCatalog -InstalledGamesFolderNamespace $ctxFinal.InstalledGamesFolder
            if ($freshCatalog.Available) {
                Write-Log "[ok] fresh CSV catalog: $($freshCatalog.ById.Keys.Count) entries ($($freshCatalog.Source))"
            } else {
                Write-Log "[warn] fresh CSV catalog unavailable ($($freshCatalog.Source)); leaving deferred games in incoming"
            }
        } else {
            Write-Log "[warn] no Installed games folder available for final verify; leaving deferred games in incoming"
        }

        $okCount = 0
        $missCount = 0
        foreach ($entry in $deferredVerify) {
            if (-not $freshCatalog -or -not $freshCatalog.Available) {
                Write-Log "[verify-skip] '$($entry.Name)' (no CSV)"
                $missCount++
                continue
            }
            $missing = @(Get-MissingTitleIds -TitleIds $entry.TitleIds -CsvCatalog $freshCatalog)
            if ($missing.Count -eq 0) {
                Write-Log "[verify-ok] $($entry.Name) ($($entry.TitleIds.Count) ID(s))"
                Move-GameFolderToInstalled -GameFolder $entry.Folder
                $okCount++
            } else {
                Write-Log "[verify-miss] $($entry.Name) -> missing: $($missing -join ', ')"
                Write-Log "[hint] left '$($entry.Name)' in incoming; rerun to retry only the missing packages"
                $missCount++
            }
        }
        Write-Log "[verify-summary] verified=$okCount, missing/unverified=$missCount, total=$($deferredVerify.Count)"

        Cleanup-CsvCatalog -Catalog $freshCatalog
    } else {
        Cleanup-CsvCatalog -Catalog $csvCatalog
    }

    return $true
}

Ensure-PathExists -Path $IncomingRoot -Label "Incoming root"
Ensure-PathExists -Path $InstalledRoot -Label "Installed root"

Write-Log "[start] DBI MTP transfer manager"
Write-Log "  Incoming: $IncomingRoot"
Write-Log "  Installed: $InstalledRoot"
Write-Log "  Switch: $SwitchNameLike"
Write-Log "  Install folder: $InstallFolderLike"
Write-Log "  Manual confirm each file: $ManualConfirmEachFile"
Write-Log "  Explorer progress monitor: $(-not $DisableExplorerProgressMonitor)"
Write-Log "  Use MTP observation: $UseMtpObservation"
Write-Log "  Estimated transfer Mbps: $EstimatedTransferMbps"
Write-Log "  Post-copy buffer sec: $PostCopyBufferSeconds"
Write-Log "  Small package fast-path MB: $SmallPackageFastPathMb"
Write-Log "  Small package fallback wait sec: $SmallPackageFallbackWaitSeconds"
Write-Log "  Recursive package scan: $(-not $NoRecursePackages)"
Write-Log "  Install verification: $(-not $SkipInstallVerification)"
Write-Log "  Install verify timeout sec: $InstallVerifyTimeoutSeconds"
Write-Log "  Defer install verification: $DeferInstallVerification"
Write-Log "  Defer verify settle sec: $DeferVerifySettleSeconds"
Write-Log "  Copy stall timeout sec: $CopyStallTimeoutSeconds"
Write-Log "  Filesystem retry: $FilesystemRetryCount x $FilesystemRetryDelaySeconds`s"
Write-Log "  Verify only mode: $VerifyOnly"
Write-Log "  Requeue missing mode: $RequeueMissing"
if ($VerifyGames -and $VerifyGames.Count -gt 0) {
    Write-Log "  Verify games filter: $($VerifyGames -join ', ')"
}
Write-Log "  Wait consume: $(-not $NoWaitConsume)"
Write-Log "  Loop mode: $Loop"
Write-Log "  Dry run: $DryRun"

if ($VerifyOnly) {
    [void](Invoke-VerifyOnly)
    Write-Log "[done] verify complete"
    exit 0
}

if ($RequeueMissing) {
    $report = Invoke-VerifyOnly -Quiet
    Write-Log "[preflight] verify summary: installed=$($report.Installed.Count), pending=$($report.Pending.Count), missing=$($report.Missing.Count)"
    [void](Archive-CompleteFromIncoming -VerifyReport $report)

    $missingRows = @($report.Missing)
    if ($missingRows.Count -gt 0) {
        Write-Log "[requeue] games with missing packages on Switch:"
        $missingRows | Sort-Object Game | ForEach-Object { Write-Log ("  - " + $_.Game) }
        Requeue-MissingFromInstalled -MissingRows $missingRows
    } else {
        Write-Log "[requeue] nothing to move; no missing games."
    }
} else {
    $report = Invoke-VerifyOnly -Quiet
    Write-Log "[preflight] verify summary: installed=$($report.Installed.Count), pending=$($report.Pending.Count), missing=$($report.Missing.Count)"
    [void](Archive-CompleteFromIncoming -VerifyReport $report)
}

do {
    try {
        $hadWork = Process-Queue
    } catch {
        Write-Log "[wait] $($_.Exception.Message)"
        $hadWork = $false
    }

    if ($Loop) {
        if (-not $hadWork) {
            Start-Sleep -Seconds $PollSeconds
        }
    }
} while ($Loop)

Write-Log "[done] queue complete"
