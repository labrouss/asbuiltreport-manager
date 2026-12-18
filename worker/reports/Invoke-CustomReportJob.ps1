# Runs a built-in custom report script (Rightsizing / HPE Storage) in an isolated pwsh process.
# Credentials and options arrive via a private 0600 temp file (deleted on read) - never on the command line.
param(
    [Parameter(Mandatory)][string]$Report,
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][string]$Formats,
    [Parameter(Mandatory)][string]$CredFile
)
$ErrorActionPreference = 'Continue'
$c = Get-Content $CredFile -Raw | ConvertFrom-Json
Remove-Item $CredFile -Force -ErrorAction SilentlyContinue
$cred = New-Object System.Management.Automation.PSCredential($c.u, (ConvertTo-SecureString $c.p -AsPlainText -Force))
$opt  = $c.o
$fmts = @($Formats -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not (Test-Path $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }

switch -Regex ($Report) {
    'rightsiz' {
        # Dashboard + workbook by default (matches the module description); Excel only if explicitly the sole format
        $fmt = if ($fmts -contains 'Excel' -and $fmts -notcontains 'HTML') { 'Excel' } else { 'Both' }
        $p = @{ vCenter = $Target; Credential = $cred; OutputPath = ($OutputPath.TrimEnd('/') + '/'); ExportFormat = $fmt }
        if ($opt.daysBack)     { $p.DaysBack      = [int]$opt.daysBack }
        if ($opt.intervalMins) { $p.IntervalMins  = [int]$opt.intervalMins }
        if ($opt.maxChartVMs -ne $null) { $p.MaxChartVMs = [int]$opt.maxChartVMs }
        Write-Host "VERBOSE: Get-VMRightsizing -vCenter $Target -ExportFormat $fmt"
        & '/app/reports/Get-VMRightsizing.ps1' @p
    }
    'storage|3par' {
        $tk = @('/opt/HPEStoragePowerShellToolkit', '/etc/asbuiltreport/HPEStoragePowerShellToolkit') |
              Where-Object { Test-Path (Join-Path $_ 'HPEStorage.psd1') } | Select-Object -First 1
        if (-not $tk) { Write-Host "ERROR: HPEStoragePowerShellToolkit not found. Use Install on the HPE Storage Report module."; exit 1 }
        $fmt = if ($fmts -contains 'CSV' -and $fmts -contains 'HTML') { 'Both' }
               elseif ($fmts -contains 'CSV') { 'CSV' } else { 'HTML' }
        $p = @{ StorageIP = $Target; Credential = $cred; ModulePath = (Join-Path $tk 'HPEStorage.psd1'); ReportPath = $OutputPath; OutputFormat = $fmt }
        if ($opt.arrayType)         { $p.ArrayType         = [string]$opt.arrayType }
        if ($opt.perfSampleMinutes) { $p.PerfSampleMinutes = [int]$opt.perfSampleMinutes }
        Write-Host "VERBOSE: HPE-Storage-Report -StorageIP $Target -OutputFormat $fmt (toolkit: $tk)"
        & '/app/reports/HPE-Storage-Report.ps1' @p
    }
    default { Write-Host "ERROR: unknown custom report '$Report'"; exit 1 }
}
exit $LASTEXITCODE
