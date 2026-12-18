# Runs one New-AsBuiltReport job in a clean, isolated pwsh process.
# Credentials come from the environment (a private 0600 temp file, deleted on read) so they never appear in the process list.
param(
    [Parameter(Mandatory)][string]$Report,
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][string]$OutputFolderPath,
    [Parameter(Mandatory)][string]$Format,
    [Parameter(Mandatory)][string]$BaseConfigFile,
    [string]$ReportConfigFile,
    [Parameter(Mandatory)][string]$CredFile
)
$ErrorActionPreference = 'Continue'
$VerbosePreference = 'Continue'

if ($Report -like 'Veeam*') {
    $v = '/opt/veeam/powershell/Veeam.Backup.PowerShell/Veeam.Backup.PowerShell.psd1'
    if (Test-Path $v) { Import-Module $v -Force -ErrorAction SilentlyContinue }
}
try {
    Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -ParticipateInCEIP $false -Scope Session -Confirm:$false -ErrorAction Stop | Out-Null
} catch { Write-Host "VERBOSE: PowerCLI config skipped: $($_.Exception.Message)" }

$c     = Get-Content $CredFile -Raw | ConvertFrom-Json
Remove-Item $CredFile -Force -ErrorAction SilentlyContinue
$sec   = ConvertTo-SecureString $c.p -AsPlainText -Force
$creds = New-Object System.Management.Automation.PSCredential($c.u, $sec)

if (-not $ReportConfigFile) { $ReportConfigFile = $BaseConfigFile }
New-AsBuiltReport -Report $Report -Target $Target -Credential $creds `
    -OutputFolderPath $OutputFolderPath -Format ($Format -split ',') `
    -AsBuiltConfigFilePath $BaseConfigFile -ReportConfigFilePath $ReportConfigFile -Verbose
