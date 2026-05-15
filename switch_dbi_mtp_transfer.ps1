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

    $baseMarkers = @("base", "[base]", "(base)", " v0", "_v0", "-v0")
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

function Get-ShellContext {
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
    if (-not $installItem) {
        throw "Switch install folder not found by pattern: $InstallFolderLike"
    }

    $installFolder = $installItem.GetFolder
    if (-not $installFolder) {
        throw "Could not open Switch install folder namespace."
    }

    return @{
        Shell = $shell
        SwitchItem = $switchItem
        InstallItem = $installItem
        InstallFolder = $installFolder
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
        [int]$MaxMonitorSeconds = 7200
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
        Write-Log "[warn] copy window not detected quickly; fallback to estimated wait"
        return $false
    }

    Write-Log "[ok] monitoring Explorer copy progress..."
    $monitorStart = Get-Date
    $lastPrintedPct = -1
    $lastHeartbeatSecond = -1
    while (((Get-Date) - $monitorStart).TotalSeconds -lt $MaxMonitorSeconds) {
        if (-not [Win32CopyMonitor]::IsWindow($activeHandle)) {
            Write-Log "[ok] Explorer copy window closed for: $FileName"
            return $true
        }

        $pct = [Win32CopyMonitor]::GetProgressPercent($activeHandle)
        if ($pct -ne $null) {
            if ($pct -ge ($lastPrintedPct + 5) -or $pct -eq 100 -or $lastPrintedPct -lt 0) {
                Write-Log "[progress] $pct% - $FileName"
                $lastPrintedPct = $pct
            }
        } else {
            $elapsed = [int]((Get-Date) - $monitorStart).TotalSeconds
            if ($elapsed -ne 0 -and ($elapsed % 10 -eq 0) -and $elapsed -ne $lastHeartbeatSecond) {
                Write-Log "[wait] copy in progress... (${elapsed}s)"
                $lastHeartbeatSecond = $elapsed
            }
        }

        Start-Sleep -Seconds 1
    }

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

function Move-GameFolderToInstalled {
    param([System.IO.DirectoryInfo]$GameFolder)

    $target = Join-Path $InstalledRoot $GameFolder.Name
    if (Test-Path -LiteralPath $target) {
        $suffix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $target = Join-Path $InstalledRoot "$($GameFolder.Name)__${suffix}"
    }

    if ($DryRun) {
        Write-Log "[dry-run] move '$($GameFolder.FullName)' -> '$target'"
        return
    }

    Move-Item -LiteralPath $GameFolder.FullName -Destination $target
    Write-Log "[done] moved to installed: $target"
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
        $monitored = Wait-ExplorerCopyCompletion -BeforeHandles $explorerBefore -FileName $File.Name
        if ($monitored) {
            return
        }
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

    $gameFolders = @(Get-ChildItem -LiteralPath $IncomingRoot -Directory | Sort-Object Name)
    if (-not $gameFolders -or $gameFolders.Length -eq 0) {
        Write-Log "[idle] no game folders in incoming"
        return $false
    }

    $totalGames = $gameFolders.Length
    $gameIndex = 0
    foreach ($gameFolder in $gameFolders) {
        $gameIndex++
        Write-Log ""
        Write-Log "[game] $gameIndex/$totalGames -> $($gameFolder.Name)"

        $allFiles = @(Get-ChildItem -LiteralPath $gameFolder.FullName -File | Where-Object { Test-GameFile -File $_ } | Sort-Object Name)
        if (-not $allFiles -or $allFiles.Length -eq 0) {
            Write-Log "[skip] no NSP/NSZ/XCI/XCZ files in folder"
            Move-GameFolderToInstalled -GameFolder $gameFolder
            continue
        }

        $ordered = @(Get-OrderedFiles -Files $allFiles)
        Write-Log "[plan] transfer order:"
        $i = 0
        foreach ($f in $ordered) {
            $i++
            $sizeGb = [Math]::Round($f.Length / 1GB, 2)
            Write-Log "  $i. $($f.Name) (${sizeGb} GB)"
        }

        $fileIndex = 0
        foreach ($file in $ordered) {
            $fileIndex++
            Write-Log "[file] $fileIndex/$($ordered.Length)"
            $ctx = Get-ShellContext
            Copy-FileToMtp -File $file -InstallFolderNamespace $ctx.InstallFolder
        }

        Move-GameFolderToInstalled -GameFolder $gameFolder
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
Write-Log "  Wait consume: $(-not $NoWaitConsume)"
Write-Log "  Loop mode: $Loop"
Write-Log "  Dry run: $DryRun"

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
