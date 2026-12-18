Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
Write-Host "Installing VMware PowerCLI (~500MB)..."
Install-Module VMware.PowerCLI -Repository PSGallery -Force -Scope AllUsers -AcceptLicense -SkipPublisherCheck
Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false -Scope AllUsers | Out-Null
if (Get-Module -ListAvailable VCF.PowerCLI) { Import-Module VCF.PowerCLI; Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false -Scope AllUsers | Out-Null }
Set-PowerCLIConfiguration -ParticipateInCEIP $false -Confirm:$false -Scope AllUsers | Out-Null
# VMware.vSphere/ESXi report modules require VCF.PowerCLI >= 9 (install at build so it survives container recreation)
Write-Host "Installing VCF.PowerCLI..."
Install-Module VCF.PowerCLI -Repository PSGallery -Force -Scope AllUsers -AcceptLicense -SkipPublisherCheck -AllowClobber
Import-Module VCF.PowerCLI
Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -ParticipateInCEIP $false -Confirm:$false -Scope AllUsers | Out-Null
Get-Module -ListAvailable VCF.PowerCLI | ForEach-Object { Write-Host "VCF.PowerCLI $($_.Version)" }
Write-Host "PowerCLI installed."
