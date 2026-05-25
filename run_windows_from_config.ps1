param(
    [string]$ConfigPath = ".\autodbi.config.json",
    [switch]$DryRun,
    [switch]$VerifyOnly,
    [switch]$RequeueMissing,
    [string[]]$VerifyGames
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Config file not found: $ConfigPath"
}

$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json

$scriptPath = Join-Path $PSScriptRoot "switch_dbi_mtp_transfer.ps1"
if (-not (Test-Path -LiteralPath $scriptPath)) {
    throw "Windows transfer script not found: $scriptPath"
}

$params = @{
    IncomingRoot = $config.incoming
    InstalledRoot = $config.installed
    PollSeconds = [int]([double]$config.poll_seconds)
    ConsumeTimeoutSeconds = [int]([double]$config.consume_timeout)
}

if ($config.manual_confirm_each_file) { $params.ManualConfirmEachFile = $true }
if ($config.use_mtp_observation) { $params.UseMtpObservation = $true }
if ($config.disable_explorer_progress_monitor) { $params.DisableExplorerProgressMonitor = $true }
if ($config.no_wait_consume) { $params.NoWaitConsume = $true }
if ($config.no_recurse_packages) { $params.NoRecursePackages = $true }
if ($config.skip_install_verification) { $params.SkipInstallVerification = $true }
if ($config.loop) { $params.Loop = $true }
if ($DryRun) { $params.DryRun = $true }
if ($config.estimated_transfer_mbps) { $params.EstimatedTransferMbps = [int]$config.estimated_transfer_mbps }
if ($config.post_copy_buffer_seconds) { $params.PostCopyBufferSeconds = [int]$config.post_copy_buffer_seconds }
if ($config.install_verify_timeout_seconds) { $params.InstallVerifyTimeoutSeconds = [int]$config.install_verify_timeout_seconds }
if ($config.small_package_fast_path_mb) { $params.SmallPackageFastPathMb = [int]$config.small_package_fast_path_mb }
if ($config.small_package_fallback_wait_seconds -ne $null) { $params.SmallPackageFallbackWaitSeconds = [double]$config.small_package_fallback_wait_seconds }

# Deferred verification (default: enabled). Set defer_install_verification: false in config to use per-game MTP polling.
$deferVerify = $true
if ($config.PSObject.Properties.Name -contains "defer_install_verification") {
    $deferVerify = [bool]$config.defer_install_verification
}
if ($deferVerify) { $params.DeferInstallVerification = $true }
if ($config.PSObject.Properties.Name -contains "defer_verify_settle_seconds") {
    $params.DeferVerifySettleSeconds = [int]$config.defer_verify_settle_seconds
}

if ($config.PSObject.Properties.Name -contains "copy_stall_timeout_seconds") {
    $params.CopyStallTimeoutSeconds = [int]$config.copy_stall_timeout_seconds
}
if ($config.PSObject.Properties.Name -contains "filesystem_retry_count") {
    $params.FilesystemRetryCount = [int]$config.filesystem_retry_count
}
if ($config.PSObject.Properties.Name -contains "filesystem_retry_delay_seconds") {
    $params.FilesystemRetryDelaySeconds = [int]$config.filesystem_retry_delay_seconds
}

if ($VerifyOnly) { $params.VerifyOnly = $true }
if ($RequeueMissing) { $params.RequeueMissing = $true }
if ($VerifyGames -and $VerifyGames.Count -gt 0) { $params.VerifyGames = $VerifyGames }

# Default behavior: run verify + requeue missing when no mode is specified.
if (-not $VerifyOnly -and -not $RequeueMissing) {
    $disableAuto = $false
    if ($config.PSObject.Properties.Name -contains "disable_auto_requeue_on_default") {
        $disableAuto = [bool]$config.disable_auto_requeue_on_default
    }
    if (-not $disableAuto) {
        $params.RequeueMissing = $true
    }
}

& $scriptPath @params
