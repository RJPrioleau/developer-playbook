[CmdletBinding()]
param(
    [Parameter()]
    [string]$ProjectPath,
    [string]$PythonVersionPattern
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$script:Counts = @{ Pass = 0; Warn = 0; Fail = 0 }

function Write-Result {
    param(
        [Parameter(Mandatory)]
        [ValidateSet("PASS", "WARN", "FAIL", "INFO")]
        [string]$Level,
        [Parameter(Mandatory)]
        [string]$Message,
        [string]$NextStep
    )

    if ($Level -ne "INFO") {
        $key = $Level.Substring(0, 1) + $Level.Substring(1).ToLowerInvariant()
        $script:Counts[$key]++
    }
    Write-Host ("[{0}] {1}" -f $Level, $Message)
    if ($NextStep) {
        Write-Host ("       Next: {0}" -f $NextStep)
    }
}

function Get-ApplicationPath {
    param([Parameter(Mandatory)][string]$Name)

    $command = Get-Command -Name $Name -ErrorAction SilentlyContinue
    if ($command -and $command.CommandType -eq "Application") { return $command.Source }
    return $null
}

function Invoke-CapturedCommand {
    param(
        [Parameter(Mandatory)][string]$Executable,
        [string[]]$Arguments = @()
    )

    try {
        $PSNativeCommandUseErrorActionPreference = $false
        $output = & $Executable @Arguments 2>&1
        return [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Output = (($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine).Trim()
        }
    }
    catch {
        return [pscustomobject]@{ ExitCode = 1; Output = $_.Exception.Message }
    }
}

function Get-NormalizedPath {
    param([Parameter(Mandatory)][string]$Path)

    $expanded = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))
    try {
        return [System.IO.Path]::GetFullPath($expanded).TrimEnd('\').ToLowerInvariant()
    }
    catch {
        return $expanded.TrimEnd('\').ToLowerInvariant()
    }
}

function Test-WindowsEnvironment {
    Write-Host ""
    Write-Host "=== Phase 1 - Machine Validation ==="
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        Write-Result FAIL "Run the audit on a Windows 11 workstation."
        return
    }
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    if ($os.ProductType -ne 1 -or $os.Caption -notmatch '\bWindows 11\b') {
        Write-Result FAIL "Windows 11 is required. Detected: $($os.Caption)"
        return
    }
    $runtime = [Runtime.InteropServices.RuntimeInformation]
    Write-Result PASS "$($os.Caption), OS architecture $($runtime::OSArchitecture), shell architecture $($runtime::ProcessArchitecture)."
}

function Test-PowerShell {
    Write-Result INFO "Current host: $($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion)"
    $pwshPath = Get-ApplicationPath "pwsh"
    if ($pwshPath) {
        $version = Invoke-CapturedCommand $pwshPath @("--version")
        if ($version.ExitCode -eq 0 -and $version.Output -match "^PowerShell (?:[7-9]|[1-9]\d+)\.") {
            Write-Result PASS "PowerShell 7 is available: $($version.Output) at $pwshPath"
        }
        else {
            Write-Result FAIL "pwsh was found but did not run successfully." -NextStep "Run: pwsh --version"
        }
    }
    else {
        Write-Result FAIL "PowerShell 7 is not available through pwsh." `
            -NextStep "Review the PowerShell section in docs\WORKSTATION_SETUP.md."
    }

    $windowsPowerShell = Get-ApplicationPath "powershell"
    if ($windowsPowerShell) {
        Write-Result INFO "Windows PowerShell is at $windowsPowerShell. powershell.exe and pwsh.exe are different products."
    }
    if ($PSVersionTable.PSEdition -eq "Desktop") {
        Write-Result FAIL "The audit requires PowerShell 7." `
            -NextStep "Open a fresh PowerShell 7 session with pwsh and run the audit again."
    }
    elseif ($PSVersionTable.PSVersion.Major -ge 7) {
        Write-Result PASS "The audit is running under PowerShell 7 or newer."
    }
    else {
        Write-Result FAIL "The current PowerShell host is older than version 7."
    }
}

function Get-PythonDetails {
    $pythonPath = Get-ApplicationPath "python"
    if (-not $pythonPath) {
        Write-Result FAIL "The python command must resolve to a Python application." -NextStep "Run: Get-Command python"
        return
    }

    # Prevent Python Install Manager from installing a runtime during the probe.
    $previousSetting = [Environment]::GetEnvironmentVariable("PYTHON_MANAGER_AUTOMATIC_INSTALL", "Process")
    try {
        [Environment]::SetEnvironmentVariable("PYTHON_MANAGER_AUTOMATIC_INSTALL", "false", "Process")
        $probe = Invoke-CapturedCommand $pythonPath @("-I", "-B", "-c",
            "import json, platform, sys; print(json.dumps(dict(version=sys.version.split()[0], architecture=platform.machine(), executable=sys.executable, release=sys.version_info.releaselevel)))")
    }
    finally {
        [Environment]::SetEnvironmentVariable("PYTHON_MANAGER_AUTOMATIC_INSTALL", $previousSetting, "Process")
    }

    if ($probe.ExitCode -ne 0 -or $probe.Output -notmatch '^\{.+\}$') {
        Write-Result FAIL "The resolved Python command did not return interpreter details." -NextStep "Check Python installation and command resolution in docs\WORKSTATION_SETUP.md."
        return
    }
    $python = $probe.Output | ConvertFrom-Json
    if ($python.version -notmatch '^3\.\d+\.\d+' -or -not [IO.Path]::IsPathFullyQualified($python.executable) -or
        -not (Test-Path -LiteralPath $python.executable -PathType Leaf)) {
        Write-Result FAIL "The Python probe did not identify a usable Python 3 executable."
        return
    }
    Write-Result PASS "Python $($python.version) ($($python.architecture)) runs from $($python.executable)."
    if ($python.release -ne "final") {
        Write-Result WARN "The active Python is a prerelease. Check whether the project supports it."
    }

    $pip = Invoke-CapturedCommand $python.executable @("-B", "-m", "pip", "--version")
    if ($pip.ExitCode -eq 0 -and $pip.Output -match '^pip \S+ from ') {
        Write-Result PASS "The active interpreter can run pip."
    }
    else {
        Write-Result FAIL "The active interpreter could not run pip." -NextStep "Run: python -m pip --version"
    }
    if (-not $ProjectPath) {
        Write-Result INFO "Confirm upstream support for this Python version at https://devguide.python.org/versions/."
    }
    return $python
}

function Test-PathScope {
    param([Parameter(Mandatory)][ValidateSet("User", "Machine")][string]$Scope)

    $raw = [Environment]::GetEnvironmentVariable("Path", $Scope)
    if ($null -eq $raw) {
        Write-Result WARN "$Scope PATH is not defined."
        return
    }
    $entries = @($raw -split ";")
    $quoteCount = @($raw.ToCharArray() | Where-Object { $_ -eq '"' }).Count
    $malformedQuotedEntry = $entries | Where-Object {
        @($_.ToCharArray() | Where-Object { $_ -eq '"' }).Count % 2 -ne 0
    }
    if ($quoteCount % 2 -ne 0 -or $malformedQuotedEntry) {
        Write-Result FAIL "$Scope PATH contains unmatched quotation marks." `
            -NextStep "Inspect the $Scope PATH without editing it."
    }
    else {
        Write-Result PASS "$Scope PATH has balanced quotation marks."
    }

    if ($entries | Where-Object { [string]::IsNullOrWhiteSpace($_) }) {
        Write-Result WARN "$Scope PATH contains an empty entry."
    }
    $seen = @{}
    foreach ($entry in ($entries | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
        $normalized = Get-NormalizedPath $entry
        if ($seen.ContainsKey($normalized)) {
            Write-Result WARN "$Scope PATH contains a duplicate entry: $entry"
        }
        else {
            $seen[$normalized] = $true
        }
        $expanded = [Environment]::ExpandEnvironmentVariables($entry.Trim().Trim('"'))
        try {
            $entryExists = Test-Path -LiteralPath $expanded -ErrorAction Stop
            if (-not $entryExists) {
                Write-Result WARN "$Scope PATH entry does not exist: $entry" `
                    -NextStep "Confirm whether related software was uninstalled before changing PATH."
            }
        }
        catch {
            Write-Result WARN "$Scope PATH entry could not be inspected: $entry" `
                -NextStep "Review its permissions and existence without changing PATH."
        }
        if ($Scope -eq "Machine" -and $expanded -like "$env:USERPROFILE*") {
            Write-Result WARN "Machine PATH contains a user-profile path: $entry" `
                -NextStep "Confirm whether this belongs in User PATH instead."
        }
    }
}

function Test-PathIntegrity {
    Test-PathScope "User"
    Test-PathScope "Machine"
}

function Test-Git {
    $gitPath = Get-ApplicationPath "git"
    if (-not $gitPath) {
        Write-Result FAIL "Git is unavailable." -NextStep "Review docs\WORKSTATION_SETUP.md."
        return
    }
    $version = Invoke-CapturedCommand $gitPath @("--version")
    if ($version.ExitCode -ne 0 -or $version.Output -notmatch '^git version ') {
        Write-Result FAIL "The resolved Git command did not report a version." -NextStep "Run: git --version"
        return
    }
    Write-Result PASS "$($version.Output) at $gitPath"
    $lfs = Invoke-CapturedCommand $gitPath @("lfs", "version")
    if ($lfs.ExitCode -eq 0) {
        Write-Result PASS "Git LFS is available: $($lfs.Output)"
    }
    else {
        Write-Result INFO "Optional Git LFS is unavailable." -NextStep "Review the Git LFS section in docs\WORKSTATION_SETUP.md."
    }
    foreach ($key in @("user.name", "user.email")) {
        $value = Invoke-CapturedCommand $gitPath @("config", "--global", "--get", $key)
        if ($value.ExitCode -eq 0 -and $value.Output) {
            Write-Result PASS "Global Git $key is configured: $($value.Output)"
        }
        else {
            Write-Result WARN "Global Git $key is not configured." -NextStep "Review Git identity before creating commits."
        }
    }
}

function Test-GitHubCli {
    $ghPath = Get-ApplicationPath "gh"
    if (-not $ghPath) {
        Write-Result INFO "Optional GitHub CLI is unavailable. Repository access through gh was not checked."
        return
    }
    $version = Invoke-CapturedCommand $ghPath @("--version")
    if ($version.ExitCode -ne 0 -or $version.Output -notmatch '^gh version ') {
        Write-Result WARN "GitHub CLI was found but did not report a version."
        return
    }
    Write-Result PASS "$(($version.Output -split '\r?\n')[0]) at $ghPath"
    $auth = Invoke-CapturedCommand $ghPath @("auth", "status", "--hostname", "github.com")
    if ($auth.ExitCode -ne 0) {
        Write-Result WARN "GitHub CLI authentication could not be confirmed." -NextStep "Run: gh auth status --hostname github.com"
        return
    }
    $access = Invoke-CapturedCommand $ghPath @("repo", "list", "--limit", "1", "--json", "nameWithOwner")
    if ($access.ExitCode -eq 0 -and $access.Output -match '^\[.*\]$') {
        Write-Result PASS "GitHub CLI authenticated and completed a repository-list request."
    }
    else {
        Write-Result WARN "GitHub CLI repository access could not be verified." -NextStep "Run: gh repo list --limit 1"
    }
}

function Find-PyCharm {
    $commandPath = Get-ApplicationPath "pycharm64.exe"
    if ($commandPath) { return $commandPath }
    $roots = @(
        (Join-Path $env:LOCALAPPDATA "Programs\PyCharm"),
        (Join-Path $env:LOCALAPPDATA "JetBrains\Toolbox\apps"),
        (Join-Path $env:ProgramFiles "JetBrains")
    )
    foreach ($root in $roots) {
        if (Test-Path -LiteralPath $root) {
            $match = Get-ChildItem -LiteralPath $root -Filter "pycharm64.exe" -File -Recurse -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if ($match) { return $match.FullName }
        }
    }
    return $null
}

function Test-PyCharm {
    $path = Find-PyCharm
    if (-not $path) {
        Write-Result INFO "Optional PyCharm was not detected." -NextStep "Confirm its installation and launcher location."
        return
    }
    $version = (Get-Item -LiteralPath $path).VersionInfo.ProductVersion
    if ($version) {
        Write-Result INFO "PyCharm $version detected at $path"
    }
    else {
        Write-Result INFO "PyCharm detected at $path"
    }
    Write-Result INFO "The script cannot prove which shell an open PyCharm tab uses. Run `$PSVersionTable.PSVersion in a new tab."
}

function Test-Workspace {
    Write-Host ""
    Write-Host "=== Phase 2 - Workspace Validation ==="
    $workspace = Join-Path $env:USERPROFILE "Development\Personal"
    if (Test-Path -LiteralPath $workspace -PathType Container) {
        Write-Result PASS "Standard workspace exists: $workspace"
    }
    else {
        Write-Result FAIL "Standard workspace is missing or is not a directory: $workspace" -NextStep "Review docs\WORKSTATION_SETUP.md. Leave existing repositories in place."
    }
}

function Test-Project {
    param($Python)

    Write-Host "`n=== Phase 3 - Project Validation ==="
    if (-not $ProjectPath) {
        Write-Result INFO "Project validation skipped because -ProjectPath was not supplied."
        return
    }
    if (-not (Test-Path -LiteralPath $ProjectPath)) {
        Write-Result FAIL "Project path does not exist: $ProjectPath"
        return
    }
    $item = Get-Item -LiteralPath $ProjectPath
    if (-not $item.PSIsContainer) {
        Write-Result FAIL "Project path is not a directory: $ProjectPath"
        return
    }
    $project = $item.FullName
    Write-Result PASS "Project directory exists: $project"

    $gitPath = Get-ApplicationPath "git"
    if ($gitPath) {
        $root = Invoke-CapturedCommand $gitPath @("-C", $project, "rev-parse", "--show-toplevel")
        if ($root.ExitCode -eq 0 -and (Get-NormalizedPath $root.Output) -eq (Get-NormalizedPath $project)) {
            Write-Result PASS "Project directory is the root of a Git working tree."
            $branch = Invoke-CapturedCommand $gitPath @("-C", $project, "branch", "--show-current")
            if ($branch.ExitCode -ne 0) {
                Write-Result WARN "Git could not determine the current branch."
            }
            elseif ($branch.Output) {
                Write-Result INFO "Current branch: $($branch.Output)"
            }
            else {
                Write-Result INFO "No named branch is checked out."
            }
            $status = Invoke-CapturedCommand $gitPath @("--no-optional-locks", "-C", $project, "status", "--short")
            if ($status.ExitCode -ne 0) {
                Write-Result FAIL "Git could not determine the project working-tree status."
            }
            elseif ($status.Output) {
                Write-Result WARN "Working tree contains changes; this is not a machine failure."
                ($status.Output -split '\r?\n') | ForEach-Object { Write-Host "       $_" }
            }
            else {
                Write-Result PASS "Project working tree is clean."
            }
            $remotes = Invoke-CapturedCommand $gitPath @("-C", $project, "remote", "-v")
            if ($remotes.ExitCode -ne 0) {
                Write-Result WARN "Git could not list the project remotes."
            }
            elseif ($remotes.Output) {
                Write-Result INFO "Configured remotes (not contacted):"
                ($remotes.Output -split '\r?\n') | ForEach-Object { Write-Host "       $_" }
            }
            else {
                Write-Result WARN "Project has no configured Git remotes."
            }
        }
        else {
            Write-Result WARN "Project directory is not a Git working-tree root."
        }
    }

    if (-not $Python) {
        Write-Result FAIL "Project interpreter validation requires a working Python command."
        return
    }

    $relative = [IO.Path]::GetRelativePath($project, $Python.executable)
    if ([IO.Path]::IsPathRooted($relative) -or $relative -eq ".." -or $relative.StartsWith("..\")) {
        Write-Result FAIL "The active Python executable is outside the project directory." -NextStep "Activate the intended project-local environment and rerun this check."
    }
    else {
        Write-Result PASS "The active Python executable is inside the project directory: $relative"
    }

    if (-not $PythonVersionPattern) {
        Write-Result FAIL "Project mode requires -PythonVersionPattern from the project's documented Python requirement."
        return
    }
    $requirement = [regex]::new("\A(?:$PythonVersionPattern)\z", [Text.RegularExpressions.RegexOptions]::None, [TimeSpan]::FromSeconds(1))
    if ($requirement.IsMatch($Python.version)) {
        Write-Result PASS "Python $($Python.version) matches the supplied project requirement: $PythonVersionPattern"
    }
    else {
        Write-Result FAIL "Python $($Python.version) does not match the supplied project requirement: $PythonVersionPattern"
    }
}

function Write-Summary {
    Write-Host "`n=== Summary ==="
    Write-Host "Passed checks : $($script:Counts.Pass)"
    Write-Host "Warnings      : $($script:Counts.Warn)"
    Write-Host "Failed checks : $($script:Counts.Fail)"
    if ($script:Counts.Fail -gt 0) {
        Write-Host "Overall status: FAIL"
        return 1
    }
    if ($script:Counts.Warn -gt 0) {
        Write-Host "Overall status: PASS WITH WARNINGS"
        return 0
    }
    Write-Host "Overall status: PASS"
    return 0
}

Write-Host "Developer Workstation Audit"
Write-Host "Read-only verification. The summary covers automated checks."
if ($PythonVersionPattern -and -not $ProjectPath) {
    Write-Result FAIL "-PythonVersionPattern requires -ProjectPath."
}
else {
    try {
        Test-WindowsEnvironment
        Test-PowerShell
        if ($script:Counts.Fail -eq 0) {
            $python = Get-PythonDetails
            Test-PathIntegrity
            Test-Git
            Test-GitHubCli
            Test-PyCharm
            Test-Workspace
            Test-Project -Python $python
        }
    }
    catch {
        Write-Result FAIL "Audit could not complete: $($_.Exception.Message)"
    }
}
$exitCode = Write-Summary
exit $exitCode
