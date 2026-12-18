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
# ── Request handler (runs inline for quick endpoints, on a thread for long jobs) ─
$Handler = {
    param($Context)
    try {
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
                # VM Rightsizing (custom script; needs PowerCLI)
                if ((Test-Path '/app/reports/Get-VMRightsizing.ps1') -and
                    ((Get-Module -ListAvailable -Name 'VMware.PowerCLI','VCF.PowerCLI' -ErrorAction SilentlyContinue))) {
                    $ModuleList += 'VMware.Rightsizing'
                    $Versions['VMware.Rightsizing'] = 'custom'
                }
                # HPE Storage Report (custom script; needs HPEStoragePowerShellToolkit + Posh-SSH)
                $HpeTk = @('/opt/HPEStoragePowerShellToolkit','/etc/asbuiltreport/HPEStoragePowerShellToolkit') |
                         Where-Object { Test-Path (Join-Path $_ 'HPEStorage.psd1') } | Select-Object -First 1
                if ((Test-Path '/app/reports/HPE-Storage-Report.ps1') -and $HpeTk -and
                    (Get-Module -ListAvailable -Name 'Posh-SSH' -ErrorAction SilentlyContinue)) {
                    $ModuleList += 'HPE.Storage'
                    $Versions['HPE.Storage'] = 'custom'
                }
                # RVTools replica script
                if (Test-Path '/app/reports/Get-RVToolsReport.ps1') {
                    $ModuleList += 'VMware.RVTools'
                    $Versions['VMware.RVTools'] = 'v2.0'
                }
                # Force $ModuleList to always serialize as JSON array, even if 0 or 1 element
                Send-Json $Context @{ modules = [array]$ModuleList; versions = $Versions }
            }

            '/install' {
                $Payload  = Read-Body $Context
                $ModuleId = $Payload.moduleId

                # Custom scripts — no PSGallery install needed
                if ($ModuleId -eq 'HPE.OneView' -or $ModuleId -eq 'VMware.RVTools') {
                    Send-Stream $Context {
                        param($Writer)
                        $scriptMap = @{ 'HPE.OneView' = 'Invoke-HPEOneViewReport.ps1'; 'VMware.RVTools' = 'Get-RVToolsReport.ps1' }
                        $scriptFile = "/app/reports/$($scriptMap[$ModuleId])"
                        if (Test-Path $scriptFile) {
                            $Writer.WriteLine("$ModuleId uses a custom built-in script — no install needed.")
                            $Writer.WriteLine("SUCCESS: $ModuleId is ready to use.")
                        } else {
                            $Writer.WriteLine("ERROR: Script not found at $scriptFile")
                        }
                    }
                } elseif ($ModuleId -in @('VMware.Rightsizing','HPE.Storage')) {
                    Send-Stream $Context {
                        param($Writer)
                        try {
                            if ($ModuleId -eq 'VMware.Rightsizing') {
                                if (-not (Get-Module -ListAvailable -Name 'ImportExcel' -ErrorAction SilentlyContinue)) {
                                    $Writer.WriteLine("Installing ImportExcel (Excel export)...")
                                    Install-Module -Name ImportExcel -Repository PSGallery -Force -Scope AllUsers -AcceptLicense -ErrorAction Stop
                                }
                                if (-not (Get-Module -ListAvailable -Name 'VMware.PowerCLI','VCF.PowerCLI' -ErrorAction SilentlyContinue)) {
                                    throw "PowerCLI is not installed in the worker image."
                                }
                                $Writer.WriteLine("SUCCESS: $ModuleId is ready to use.")
                            } else {
                                $Dir = '/etc/asbuiltreport/HPEStoragePowerShellToolkit'
                                $Have = @('/opt/HPEStoragePowerShellToolkit',$Dir) | Where-Object { Test-Path (Join-Path $_ 'HPEStorage.psd1') } | Select-Object -First 1
                                if (-not $Have) {
                                    $Writer.WriteLine("Downloading HPEStoragePowerShellToolkit...")
                                    if (Get-Command git -ErrorAction SilentlyContinue) {
                                        & git clone --depth 1 https://github.com/HewlettPackard/HPEStoragePowerShellToolkit $Dir 2>&1 | ForEach-Object { $Writer.WriteLine($_.ToString()) }
                                    } else {
                                        $Zip = '/tmp/hpe-toolkit.zip'; $Ok = $false
                                        foreach ($b in 'main','master') {
                                            try { Invoke-WebRequest "https://github.com/HewlettPackard/HPEStoragePowerShellToolkit/archive/refs/heads/$b.zip" -OutFile $Zip -ErrorAction Stop; $Ok = $true; break } catch {}
                                        }
                                        if (-not $Ok) { throw "Could not download the toolkit from GitHub." }
                                        Expand-Archive $Zip -DestinationPath /tmp/hpe-toolkit -Force
                                        Move-Item (Get-ChildItem /tmp/hpe-toolkit -Directory | Select-Object -First 1).FullName $Dir -Force
                                    }
                                    if (-not (Test-Path (Join-Path $Dir 'HPEStorage.psd1'))) { throw "HPEStorage.psd1 not found after download." }
                                    # Upstream toolkit bugs (typo, trailing comma, Windows path separators) - patch for Linux
                                    & sh /app/reports/patch-hpe-toolkit.sh $Dir 2>&1 | ForEach-Object { $Writer.WriteLine($_.ToString()) }
                                }
                                if (-not (Get-Module -ListAvailable -Name 'Posh-SSH' -ErrorAction SilentlyContinue)) {
                                    $Writer.WriteLine("Installing Posh-SSH...")
                                    Install-Module -Name Posh-SSH -Repository PSGallery -Force -Scope AllUsers -AcceptLicense -ErrorAction Stop
                                }
                                $Writer.WriteLine("SUCCESS: $ModuleId is ready to use.")
                            }
                        } catch {
                            $Writer.WriteLine("ERROR: $($_.Exception.Message)")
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

                        # Veeam PS module is imported inside the isolated child process (Invoke-AsBuiltReportJob.ps1);
                        # loading it here would pollute this long-lived session.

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

                        # RVTools replica — custom Excel export script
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

                        # HPE OneView uses a custom script (no AsBuiltReport module available)
                        # IMPORTANT: Must run in a child pwsh process to avoid .NET assembly
                        # conflicts when HPEOneView module is loaded multiple times in same session
                        } elseif ($ModuleId -in @('VMware.Rightsizing','HPE.Storage')) {
                            $Writer.WriteLine("VERBOSE: Using built-in report script for $ModuleId (isolated process)")
                            $CredFile = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "abr-cred-$JobId.json")
                            @{ u = $Username; p = $Password; o = $Payload.options } | ConvertTo-Json -Depth 5 -Compress | Set-Content -Path $CredFile -Encoding UTF8
                            & chmod 600 $CredFile
                            $PwshArgs = @(
                                '-NonInteractive', '-NoProfile',
                                '-File', '/app/reports/Invoke-CustomReportJob.ps1',
                                '-Report', $ModuleId,
                                '-Target', $Target,
                                '-OutputPath', $OutputPath,
                                '-Formats', $Formats,
                                '-CredFile', $CredFile
                            )
                            try {
                                & pwsh @PwshArgs *>&1 | ForEach-Object { $Writer.WriteLine($_.ToString()) }
                            } finally {
                                Remove-Item $CredFile -Force -ErrorAction SilentlyContinue
                            }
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

                            # Run in an isolated child pwsh: the long-lived worker session breaks
                            # PowerCLI's connection (assembly/runspace state), a fresh process works.
                            # Per-job private credential file (env vars would be shared between concurrent jobs)
                            $CredFile = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "abr-cred-$JobId.json")
                            @{ u = $Username; p = $Password } | ConvertTo-Json -Compress | Set-Content -Path $CredFile -Encoding UTF8
                            & chmod 600 $CredFile
                            $PwshArgs = @(
                                '-NonInteractive', '-NoProfile',
                                '-File', '/app/reports/Invoke-AsBuiltReportJob.ps1',
                                '-Report', $ModuleId,
                                '-Target', $Target,
                                '-OutputFolderPath', $OutputPath,
                                '-Format', $Formats,
                                '-BaseConfigFile', $BaseConfigFile,
                                '-ReportConfigFile', $Params['ReportConfigFilePath'],
                                '-CredFile', $CredFile
                            )
                            try {
                                & pwsh @PwshArgs *>&1 | ForEach-Object { $Writer.WriteLine($_.ToString()) }
                            } finally {
                                Remove-Item $CredFile -Force -ErrorAction SilentlyContinue
                            }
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

    } catch {
        Write-Host "[Worker] Unhandled error: $_"
        try { $Context.Response.StatusCode = 500; $Context.Response.Close() } catch {}
    }
}

# Long-running endpoints run on their own thread so /health and /installed-modules
# stay responsive while a report is being generated.
$HeavyPaths  = @('/run-report', '/install')
$HandlerText = $Handler.ToString()
$FuncText    = @{
    'Send-Json'   = ${function:Send-Json}.ToString()
    'Read-Body'   = ${function:Read-Body}.ToString()
    'Send-Stream' = ${function:Send-Stream}.ToString()
}
$CanThread = [bool](Get-Command Start-ThreadJob -ErrorAction SilentlyContinue)
if (-not $CanThread) { Write-Host "[Worker] Start-ThreadJob unavailable - running jobs inline" }

# ── Main loop ─────────────────────────────────────────────────────────────────
while ($Listener.IsListening) {
    try {
        $Context = $Listener.GetContext()
        $ReqPath = $Context.Request.Url.AbsolutePath.TrimEnd('/')

        if ($CanThread -and ($HeavyPaths -contains $ReqPath)) {
            Get-Job -State Completed, Failed, Stopped -ErrorAction SilentlyContinue |
                Where-Object { $_.PSJobTypeName -eq 'ThreadJob' } | Remove-Job -Force -ErrorAction SilentlyContinue
            Start-ThreadJob -ThrottleLimit 8 -ArgumentList $Context, $HandlerText, $FuncText -ScriptBlock {
                param($Ctx, $HText, $Funcs)
                foreach ($k in $Funcs.Keys) {
                    Set-Item -Path "function:global:$k" -Value ([scriptblock]::Create($Funcs[$k]))
                }
                & ([scriptblock]::Create($HText)) $Ctx *>&1 |
                    ForEach-Object { [Console]::Out.WriteLine($_.ToString()) }
            } | Out-Null
        } else {
            & $Handler $Context
        }

    } catch [System.Net.HttpListenerException] {
        Write-Host "[Worker] Listener stopped."
        break
    } catch {
        Write-Host "[Worker] Unhandled error: $_"
    }
}
