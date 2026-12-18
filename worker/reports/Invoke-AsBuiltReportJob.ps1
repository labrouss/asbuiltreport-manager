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
    # Veeam only: do NOT load PowerCLI in this process - its Microsoft.Extensions.* assemblies break Veeam's connect.
    $v = '/opt/veeam/powershell/Veeam.Backup.PowerShell/Veeam.Backup.PowerShell.psd1'
    if (Test-Path $v) {
        try { Import-Module $v -Force -DisableNameChecking -ErrorAction Stop }
        catch { Write-Host "ERROR: Veeam module import failed: $($_.Exception.Message)"; exit 1 }
    }
} elseif ($Report -like 'VMware*') {
    # The VMware.vSphere report requires VCF.PowerCLI >= 9. Load it explicitly so the older
    # VMware.PowerCLI 13.x (also in the image) is not auto-loaded by the first PowerCLI cmdlet below.
    $vcf = Get-Module -ListAvailable -Name VCF.PowerCLI | Sort-Object Version -Descending | Select-Object -First 1
    if ($vcf) {
        try { Import-Module VCF.PowerCLI -RequiredVersion $vcf.Version -ErrorAction Stop; Write-Host "VERBOSE: Using VCF.PowerCLI $($vcf.Version)" }
        catch { Write-Host "ERROR: VCF.PowerCLI $($vcf.Version) failed to load: $($_.Exception.Message)" }
    } else {
        $found = (Get-Module -ListAvailable -Name *PowerCLI* | ForEach-Object { "$($_.Name) $($_.Version)" } | Sort-Object -Unique) -join ', '
        Write-Host "ERROR: VCF.PowerCLI is not installed in the worker (found: $found). Install it from the UI (Modules) or run: Install-Module VCF.PowerCLI -Scope AllUsers -Force -AllowClobber"
    }
    # PowerCLI 9 does not inherit the build-time config; accept self-signed vCenter/ESXi certs
    try {
        Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -ParticipateInCEIP $false -Scope Session -Confirm:$false -ErrorAction Stop | Out-Null
    } catch { Write-Host "VERBOSE: PowerCLI config skipped: $($_.Exception.Message)" }
}
$c     = Get-Content $CredFile -Raw | ConvertFrom-Json
Remove-Item $CredFile -Force -ErrorAction SilentlyContinue
$sec   = ConvertTo-SecureString $c.p -AsPlainText -Force
$creds = New-Object System.Management.Automation.PSCredential($c.u, $sec)

if (-not $ReportConfigFile) { $ReportConfigFile = $BaseConfigFile }
New-AsBuiltReport -Report $Report -Target $Target -Credential $creds `
    -OutputFolderPath $OutputFolderPath -Format ($Format -split ',') `
    -AsBuiltConfigFilePath $BaseConfigFile -ReportConfigFilePath $ReportConfigFile -Verbose
