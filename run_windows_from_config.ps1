param(
    [string]$ConfigPath = ".\autodbi.config.json",
    [switch]$DryRun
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
if ($config.loop) { $params.Loop = $true }
if ($DryRun) { $params.DryRun = $true }
if ($config.estimated_transfer_mbps) { $params.EstimatedTransferMbps = [int]$config.estimated_transfer_mbps }
if ($config.post_copy_buffer_seconds) { $params.PostCopyBufferSeconds = [int]$config.post_copy_buffer_seconds }

& $scriptPath @params
