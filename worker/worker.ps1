#!/usr/bin/env pwsh
# AsBuiltReport Worker - HTTP listener

$Port = 8080
$Listener = [System.Net.HttpListener]::new()
$Listener.Prefixes.Add("http://+:$Port/")
$Listener.Start()
Write-Host "[Worker] Listening on :$Port"

# ── Helpers ───────────────────────────────────────────────────────────────────
function Send-Json {
    param($Context, $Obj, [int]$Code = 200)
    $Body  = $Obj | ConvertTo-Json -Depth 10 -Compress -AsArray:$false
    $Bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $Context.Response.StatusCode      = $Code
    $Context.Response.ContentType     = 'application/json'
    $Context.Response.ContentLength64 = $Bytes.Length
    $Context.Response.OutputStream.Write($Bytes, 0, $Bytes.Length)
    $Context.Response.OutputStream.Close()
    $Context.Response.Close()
}

function Read-Body {
    param($Context)
    $Reader = [System.IO.StreamReader]::new($Context.Request.InputStream)
    return $Reader.ReadToEnd() | ConvertFrom-Json
}

function Send-Stream {
    param($Context, [ScriptBlock]$Action)
    $Context.Response.StatusCode  = 200
    $Context.Response.ContentType = 'text/plain; charset=utf-8'
    $Context.Response.SendChunked = $true
    $Writer = [System.IO.StreamWriter]::new(
        $Context.Response.OutputStream,
        [System.Text.Encoding]::UTF8
    )
    $Writer.AutoFlush = $true
    try   { & $Action $Writer }
    catch { $Writer.WriteLine("ERROR: $_") }
    finally {
        try { $Writer.Flush(); $Writer.Close() } catch {}
        try { $Context.Response.Close() }         catch {}
    }
}

# ── Main loop ─────────────────────────────────────────────────────────────────
while ($Listener.IsListening) {
    try {
        $Context = $Listener.GetContext()
        $Method  = $Context.Request.HttpMethod
        $RawPath = $Context.Request.Url.AbsolutePath
        $ReqPath = $RawPath.TrimEnd('/')
        if ($ReqPath -eq '') { $ReqPath = '/' }
        Write-Host "[Worker] $Method $ReqPath"

        switch ($ReqPath) {

            '/health' {
                $GvVer = try {
                    $raw = (& dot -V 2>&1 | Out-String).Trim()
                    if ($raw -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { $raw }
                } catch { $null }
                $PdVer = try {
                    $raw = (& pandoc --version 2>&1 | Select-Object -First 1 | Out-String).Trim()
                    $raw -replace '^pandoc\s+',''
                } catch { $null }
                Send-Json $Context @{
                    status   = 'ok'
                    pwsh     = $PSVersionTable.PSVersion.ToString()
                    graphviz = $GvVer
                    pandoc   = $PdVer
                }
            }

            '/installed-modules' {
                $Installed = Get-Module -ListAvailable -Name 'AsBuiltReport.*' |
                    Group-Object Name |
                    ForEach-Object { $_.Group | Sort-Object Version -Descending | Select-Object -First 1 }
                $ModuleList = @($Installed | ForEach-Object { $_.Name -replace '^AsBuiltReport\.', '' })
                $Versions   = @{}
                foreach ($m in $Installed) {
                    $key = $m.Name -replace '^AsBuiltReport\.', ''
                    $Versions[$key] = $m.Version.ToString()
                }
                # HPE OneView uses a custom script — report it as installed if the script exists
                if (Test-Path '/app/reports/Invoke-HPEOneViewReport.ps1') {
                    $ModuleList += 'HPE.OneView'
                    $Versions['HPE.OneView'] = 'custom'
                }
                # RVTools replica script
                if (Test-Path '/app/reports/Get-RVToolsReport.ps1') {
                    $ModuleList += 'VMware.RVTools'
                    $Versions['VMware.RVTools'] = 'v2.0'
                }
                # VM Rightsizing script
                if (Test-Path '/app/reports/Get-VMRightsizing.ps1') {
                    $ModuleList += 'VMware.Rightsizing'
                    $Versions['VMware.Rightsizing'] = 'v1.0'
                }
                # HPE Storage Report script
                if (Test-Path '/app/reports/HPE-Storage-Report.ps1') {
                    $ModuleList += 'HPE.Storage'
                    $Versions['HPE.Storage'] = 'v3.0'
                }
                # Force $ModuleList to always serialize as JSON array, even if 0 or 1 element
                Send-Json $Context @{ modules = [array]$ModuleList; versions = $Versions }
            }

            '/install' {
                $Payload  = Read-Body $Context
                $ModuleId = $Payload.moduleId

                # Custom scripts — no PSGallery install needed
                if ($ModuleId -in @('HPE.OneView','VMware.RVTools','VMware.Rightsizing','HPE.Storage')) {
                    Send-Stream $Context {
                        param($Writer)
                        $scriptMap = @{ 'HPE.OneView' = 'Invoke-HPEOneViewReport.ps1'; 'VMware.RVTools' = 'Get-RVToolsReport.ps1'; 'VMware.Rightsizing' = 'Get-VMRightsizing.ps1'; 'HPE.Storage' = 'HPE-Storage-Report.ps1' }
                        $scriptFile = "/app/reports/$($scriptMap[$ModuleId])"
                        if (Test-Path $scriptFile) {
                            $Writer.WriteLine("$ModuleId uses a custom built-in script — no install needed.")
                            $Writer.WriteLine("SUCCESS: $ModuleId is ready to use.")
                        } else {
                            $Writer.WriteLine("ERROR: Script not found at $scriptFile")
                        }
                    }
                } elseif ($false) { # placeholder to maintain elseif chain
                    Send-Stream $Context {
                        param($Writer)
                        $Writer.WriteLine("HPE OneView uses the HPEOneView.{version} library directly.")
                        $Writer.WriteLine("It installs automatically on first report run.")
                        $Writer.WriteLine("SUCCESS: No pre-install needed for HPE.OneView.")
                    }
                } else {
                    $ModuleName = "AsBuiltReport.$ModuleId"
                    Send-Stream $Context {
                        param($Writer)
                        $Writer.WriteLine("Installing $ModuleName from PSGallery...")
                        try {
                            # Ensure PowerShellGet is up to date (required for -AllowPrerelease)
                            $PsgVer = (Get-Module -ListAvailable PowerShellGet | Sort-Object Version -Descending | Select-Object -First 1).Version
                            if ($PsgVer -lt [Version]'2.0.0') {
                                $Writer.WriteLine("Updating PowerShellGet...")
                                Install-Module PowerShellGet -Force -AllowClobber -Scope AllUsers | Out-Null
                                Import-Module PowerShellGet -Force
                            }
                            Install-Module -Name $ModuleName -Repository PSGallery `
                                -Force -Scope AllUsers -AcceptLicense -AllowPrerelease -AllowClobber -ErrorAction Stop *>&1 |
                                ForEach-Object { $Writer.WriteLine($_.ToString()) }
                            $Writer.WriteLine("SUCCESS: $ModuleName installed.")
                        } catch {
                            $Writer.WriteLine("ERROR: $($_.Exception.Message)")
                        }
                    }
                }
            }

            '/run-report' {
                $Payload    = Read-Body $Context
                $ModuleId   = $Payload.moduleId
                $Target     = ($Payload.target).Trim()
                $Username   = $Payload.credentials.username
                $Password   = $Payload.credentials.password
                $Formats    = ($Payload.formats -join ',')
                $OutputPath = $Payload.outputPath
                $JobId      = $Payload.jobId
                $ConfigPath = "/etc/asbuiltreport/$ModuleId/AsBuiltReport.json"

                Write-Host "[Worker] Job $JobId | $ModuleId -> $Target | formats: $Formats"

                Send-Stream $Context {
                    param($Writer)
                    $Writer.WriteLine("VERBOSE: Starting job $JobId")
                    $Writer.WriteLine("VERBOSE: Module  = AsBuiltReport.$ModuleId")
                    $Writer.WriteLine("VERBOSE: Target  = $Target")
                    $Writer.WriteLine("VERBOSE: Formats = $Formats")
                    $Writer.WriteLine("VERBOSE: Output  = $OutputPath")

                    try {
                        # Install VCF.PowerCLI if running ESXi report (requires it instead of VMware.PowerCLI)
                        if ($ModuleId -eq 'VMware.ESXi') {
                            if (-not (Get-Module -ListAvailable -Name 'VCF.PowerCLI' -ErrorAction SilentlyContinue)) {
                                $Writer.WriteLine("VERBOSE: Installing VCF.PowerCLI (required for VMware.ESXi module)...")
                                Install-Module -Name 'VCF.PowerCLI' -Repository PSGallery -Force -Scope AllUsers -AcceptLicense -SkipPublisherCheck -ErrorAction Stop
                                $Writer.WriteLine("VERBOSE: VCF.PowerCLI installed.")
                            }
                            Import-Module VCF.PowerCLI -Force -ErrorAction SilentlyContinue
                        }

                        # Explicitly import Veeam PS module (required on Linux)
                        $VeeamModule = '/opt/veeam/powershell/Veeam.Backup.PowerShell/Veeam.Backup.PowerShell.psd1'
                        if (Test-Path $VeeamModule) {
                            Import-Module $VeeamModule -Force -ErrorAction SilentlyContinue
                            $Writer.WriteLine("VERBOSE: Veeam PS module imported from $VeeamModule")
                        }

                        if (-not (Test-Path $OutputPath)) {
                            New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
                        }

                        $SecPass = ConvertTo-SecureString $Password -AsPlainText -Force
                        $Creds   = New-Object System.Management.Automation.PSCredential($Username, $SecPass)

                        # Build output filename
                        $SafeName    = $ModuleId -replace '[^a-zA-Z0-9._-]', '_'
                        $Timestamp   = Get-Date -Format 'yyyy-MM-dd_HHmm'
                        $OutFilename = "$SafeName.$Timestamp"

                        # Ensure per-module config dir exists
                        $BaseConfigDir  = "/etc/asbuiltreport/$ModuleId"
                        $BaseConfigFile = "$BaseConfigDir/AsBuiltReport.json"
                        if (-not (Test-Path $BaseConfigDir)) {
                            New-Item -ItemType Directory -Path $BaseConfigDir -Force | Out-Null
                        }

                        # Write the AsBuiltReport core config in the exact structure the module expects
                        # This matches the schema saved by New-AsBuiltReport interactively
                        # Report Name must be a valid filename - use module ID with dots replaced
                        $ReportName = "AsBuiltReport.$ModuleId"

                        # Load InfoLevel defaults from the module's own sample JSON if available
                        $ModuleSampleJson = (Get-Module -ListAvailable "AsBuiltReport.$ModuleId" |
                            Select-Object -First 1).ModuleBase + "/AsBuiltReport.$ModuleId.json"

                        $InfoLevel  = [ordered]@{}
                        $Options    = [ordered]@{}
                        if (Test-Path $ModuleSampleJson) {
                            $Sample    = Get-Content $ModuleSampleJson -Raw | ConvertFrom-Json
                            if ($Sample.InfoLevel)  { $InfoLevel  = $Sample.InfoLevel }
                            if ($Sample.Options)    { $Options    = $Sample.Options }
                            $Writer.WriteLine("VERBOSE: Loaded InfoLevel defaults from module sample JSON")
                        }

                        $CoreConfig = [ordered]@{
                            Report = [ordered]@{
                                Name               = $ReportName
                                Author             = "AsBuiltReport Manager"
                                Version            = "1.0"
                                Status             = "Released"
                                ShowCoverPageImage = $false
                                ShowTableOfContents= $true
                                ShowHeaderFooter   = $true
                                ShowSectionNumbers = $false
                                ShowTableCaptions  = $true
                            }
                            UserDefinedVariables = [ordered]@{
                                Company = [ordered]@{
                                    FullName  = ""
                                    ShortName = ""
                                    Contact   = ""
                                    Email     = ""
                                    Phone     = ""
                                    Address   = ""
                                }
                            }
                            InfoLevel = $InfoLevel
                            Options   = $Options
                        }
                        $CoreConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $BaseConfigFile -Encoding UTF8
                        $Writer.WriteLine("VERBOSE: Wrote AsBuiltReport config to $BaseConfigFile")

                        # [routing handled above for RVTools/Rightsizing/HPEStorage]
                        if ($ModuleId -eq 'VMware.RVTools') {
                            $Script = '/app/reports/Get-RVToolsReport.ps1'
                            $Writer.WriteLine("VERBOSE: Using RVTools replica script")
                            # Ensure ImportExcel is available
                            if (-not (Get-Module -ListAvailable -Name 'ImportExcel' -ErrorAction SilentlyContinue)) {
                                $Writer.WriteLine("VERBOSE: Installing ImportExcel module...")
                                Install-Module -Name ImportExcel -Repository PSGallery -Force -Scope AllUsers -AcceptLicense
                            }
                            $PwshArgs = @(
                                '-NonInteractive'
                                '-NoProfile'
                                '-File', $Script
                                '-VCenterServer', $Target
                                '-Username', $Username
                                '-Password', $Password
                                '-ExportExcel'
                                '-ExportPath', $OutputPath
                            )
                            & pwsh @PwshArgs *>&1 | ForEach-Object { $Writer.WriteLine($_.ToString()) }
                            # Mark done — find the generated xlsx
                            $Writer.WriteLine("::DONE::$JobId")

                        # VM Rightsizing — custom script (child process, uses PowerCLI)
                        } elseif ($ModuleId -eq 'VMware.Rightsizing') {
                            $Writer.WriteLine("VERBOSE: Using VM Rightsizing script (isolated process)")
                            if (-not (Get-Module -ListAvailable -Name 'ImportExcel' -ErrorAction SilentlyContinue)) {
                                $Writer.WriteLine("VERBOSE: Installing ImportExcel...")
                                Install-Module -Name ImportExcel -Repository PSGallery -Force -Scope AllUsers -AcceptLicense
                            }
                            $DaysBack     = if ($Payload.options.daysBack)     { [int]$Payload.options.daysBack }     else { 30 }
                            $IntervalMins = if ($Payload.options.intervalMins) { [int]$Payload.options.intervalMins } else { 30 }
                            $ExportFmt    = if ($Formats -match 'Excel') { 'Both' } else { 'HTML' }
                            # Save credentials to temp file to avoid heredoc interpolation issues
                            $TmpCred = [System.IO.Path]::GetTempFileName() + '.xml'
                            $Creds | Export-Clixml -Path $TmpCred
                            $TmpScript = [System.IO.Path]::GetTempFileName() + '.ps1'
                            @"
`$cred = Import-Clixml '$TmpCred'
& '/app/reports/Get-VMRightsizing.ps1' -vCenter '$Target' -Credential `$cred -OutputPath '$OutputPath/' -ExportFormat '$ExportFmt' -DaysBack $DaysBack -IntervalMins $IntervalMins
Remove-Item '$TmpCred' -Force -ErrorAction SilentlyContinue
"@ | Set-Content -Path $TmpScript -Encoding UTF8
                            & pwsh -NonInteractive -NoProfile -File $TmpScript *>&1 | ForEach-Object { $Writer.WriteLine($_.ToString()) }
                            Remove-Item $TmpScript -Force -ErrorAction SilentlyContinue
                            $Writer.WriteLine("::DONE::$JobId")

                        # HPE Storage Report — HPE 3PAR/Primera/Alletra (child process)
                        } elseif ($ModuleId -eq 'HPE.Storage') {
                            $Writer.WriteLine("VERBOSE: Using HPE Storage Report script (isolated process)")
                            $ToolkitPath = '/opt/HPEStoragePowerShellToolkit'
                            if (-not (Test-Path "$ToolkitPath/HPEStorage.psd1")) {
                                $Writer.WriteLine("VERBOSE: Downloading HPEStoragePowerShellToolkit from GitHub...")
                                $ZipUrl  = 'https://github.com/HewlettPackard/HPEStoragePowerShellToolkit/archive/refs/heads/master.zip'
                                $ZipFile = '/tmp/HPEStorageToolkit.zip'
                                $ExtractBase = '/tmp/HPEStorageToolkitExtract'
                                try {
                                    # Try git first (available after worker rebuild)
                                    if (Get-Command git -ErrorAction SilentlyContinue) {
                                        & git clone https://github.com/HewlettPackard/HPEStoragePowerShellToolkit $ToolkitPath 2>&1 |
                                            ForEach-Object { $Writer.WriteLine($_.ToString()) }
                                    } else {
                                        # Fallback: wget + unzip
                                        $Writer.WriteLine("VERBOSE: git not found, using wget fallback...")
                                        & wget -q -O $ZipFile $ZipUrl
                                        & unzip -q $ZipFile -d $ExtractBase
                                        $Extracted = Get-ChildItem $ExtractBase -Directory | Select-Object -First 1
                                        Move-Item $Extracted.FullName $ToolkitPath
                                        Remove-Item $ZipFile, $ExtractBase -Force -Recurse -ErrorAction SilentlyContinue
                                    }
                                    $Writer.WriteLine("VERBOSE: HPEStoragePowerShellToolkit ready at $ToolkitPath")
                                } catch {
                                    $Writer.WriteLine("ERROR: Failed to download HPEStoragePowerShellToolkit: $_")
                                    throw
                                }
                            }
                            if (-not (Get-Module -ListAvailable -Name 'Posh-SSH' -ErrorAction SilentlyContinue)) {
                                $Writer.WriteLine("VERBOSE: Installing Posh-SSH...")
                                Install-Module -Name Posh-SSH -Repository PSGallery -Force -Scope AllUsers -AcceptLicense
                            }
                            $ArrayType = if ($Payload.options.arrayType)         { $Payload.options.arrayType }         else { '3par' }
                            $PerfMins  = if ($Payload.options.perfSampleMinutes) { [int]$Payload.options.perfSampleMinutes } else { 60 }
                            $OutFmt    = if ($Formats -match 'CSV') { 'Both' } else { 'HTML' }
                            $TmpCred2 = [System.IO.Path]::GetTempFileName() + '.xml'
                            $Creds | Export-Clixml -Path $TmpCred2
                            $TmpScript2 = [System.IO.Path]::GetTempFileName() + '.ps1'
                            @"
`$cred = Import-Clixml '$TmpCred2'
& '/app/reports/HPE-Storage-Report.ps1' -StorageIP '$Target' -ArrayType '$ArrayType' -ModulePath '$ToolkitPath/HPEStorage.psd1' -ReportPath '$OutputPath' -OutputFormat '$OutFmt' -PerfSampleMinutes $PerfMins -Credential `$cred
Remove-Item '$TmpCred2' -Force -ErrorAction SilentlyContinue
"@ | Set-Content -Path $TmpScript2 -Encoding UTF8
                            & pwsh -NonInteractive -NoProfile -File $TmpScript2 *>&1 | ForEach-Object { $Writer.WriteLine($_.ToString()) }
                            Remove-Item $TmpScript2 -Force -ErrorAction SilentlyContinue
                            $Writer.WriteLine("::DONE::$JobId")

                        # HPE OneView uses a custom script (no AsBuiltReport module available)
                        # IMPORTANT: Must run in a child pwsh process to avoid .NET assembly
                        # conflicts when HPEOneView module is loaded multiple times in same session
                        } elseif ($ModuleId -eq 'HPE.OneView') {
                            $Script = '/app/reports/Invoke-HPEOneViewReport.ps1'
                            $Writer.WriteLine("VERBOSE: Using custom HPE OneView report script (isolated process)")
                            $PwshArgs = @(
                                '-NonInteractive'
                                '-NoProfile'
                                '-File', $Script
                                '-Target', $Target
                                '-Username', $Username
                                '-Password', $Password
                                '-OutputPath', $OutputPath
                                '-JobId', $JobId
                            )
                            & pwsh @PwshArgs *>&1 |
                                ForEach-Object { $Writer.WriteLine($_.ToString()) }
                        } else {
                            $Params = @{
                                Report                = $ModuleId
                                Target                = $Target
                                Credential            = $Creds
                                OutputFolderPath      = $OutputPath
                                Format                = $Formats
                                AsBuiltConfigFilePath = $BaseConfigFile
                                ReportConfigFilePath  = $BaseConfigFile
                                Verbose               = $true
                            }
                            if ((Test-Path $ConfigPath) -and ($ConfigPath -ne $BaseConfigFile)) {
                                $Params['ReportConfigFilePath'] = $ConfigPath
                            }

                            $Writer.WriteLine("VERBOSE: Running New-AsBuiltReport with params:")
                            $Params.GetEnumerator() | Where-Object { $_.Key -ne 'Credential' } | ForEach-Object {
                                $Writer.WriteLine("VERBOSE:   $($_.Key) = $($_.Value)")
                            }

                            New-AsBuiltReport @Params *>&1 | ForEach-Object { $Writer.WriteLine($_.ToString()) }
                        }

                        $Writer.WriteLine("::DONE::$JobId")
                    } catch {
                        $Writer.WriteLine("ERROR: $($_.Exception.Message)")
                        $Writer.WriteLine("ERROR STACK: $($_.ScriptStackTrace)")
                    }
                }
            }

            default {
                Write-Host "[Worker] 404 - no route for '$ReqPath'"
                Send-Json $Context @{ error = "Not found: $ReqPath" } 404
            }
        }

    } catch [System.Net.HttpListenerException] {
        Write-Host "[Worker] Listener stopped."
        break
    } catch {
        Write-Host "[Worker] Unhandled error: $_"
    }
}
