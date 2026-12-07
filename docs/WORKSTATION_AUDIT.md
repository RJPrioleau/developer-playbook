# Windows Workstation Audit

## Purpose

The script reports local evidence for the [workstation standard](WORKSTATION_SETUP.md) and can compare the active interpreter with a supplied project version requirement. Use the manual checks below to confirm upstream support, editor configuration, and project behavior.

> Never assume a configuration change took effect. Verify it immediately in a fresh session.

Use this repair methodology:

1. Observe.
2. Verify.
3. Change one thing only when repairing.
4. Open a fresh terminal or application session.
5. Verify again.
6. Continue only after the result passes.

The script performs read-only checks. It disables Python Install Manager's automatic runtime installation for the interpreter probe and restores the process setting afterward.

## Run the Audit

Open PowerShell 7 in the Developer Playbook repository and run:

```powershell
.\verify-workstation.ps1
```

To check a project-local interpreter and its version, see [Project Validation](#phase-3---project-validation).

PowerShell may block locally downloaded scripts under the current execution policy. Inspect the
policy before changing anything:

```powershell
Get-ExecutionPolicy -List
```

For a one-session run, use a process-scoped policy only when local policy permits it:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\verify-workstation.ps1
```

Do not weaken a machine-wide policy merely to run the audit. On a managed computer, follow the
organization's policy.

## Result Meanings

- `[PASS]` records a condition the script actually observed.
- `[WARN]` flags evidence that needs review, such as failed access through the optional GitHub CLI or an uncommitted project change.
- `[FAIL]` means an automated requirement failed or the check could not complete.
- `[INFO]` reports optional tools, manual checks, and other context.

Exit code `0` means `PASS` or `PASS WITH WARNINGS` for the automated checks. Exit code `1` means `FAIL`. Confirm Python release support and other applicable manual checks separately.

## Audit Phases

### Phase 1 - Machine Validation

The audit requires Windows 11, PowerShell 7, a functional Python 3 interpreter with its `pip` module, and working Git. It reports the OS, PowerShell process, and Python architectures. A fresh standalone terminal without a project environment gives the workstation result. An activated terminal gives evidence about that environment.

The script inspects User and Machine PATH for malformed quotes, duplicate or empty entries, and missing directories. Git LFS, GitHub CLI, and PyCharm are optional. PyCharm detection reports the launcher it found. GitHub CLI authentication and repository listing are checked when `gh` is installed, independently of the workspace check. A successful list request establishes account-level API access. Verify specific repositories or Git transport separately when needed.

### Phase 2 - Workspace Validation

The standard workspace at `$env:USERPROFILE\Development\Personal` must exist as a directory. Existing repositories can stay elsewhere.

### Phase 3 - Project Validation

Activate the project's intended environment in a fresh PowerShell 7 terminal. From the Playbook root, pass the project root and the version rule from that project's documentation or metadata. This example assumes the project documents Python 3.13, any stable patch release:

```powershell
$projectPath = Join-Path $env:USERPROFILE 'Development\Personal\example-project'
.\verify-workstation.ps1 -ProjectPath $projectPath -PythonVersionPattern '3\.13\.\d+'
$LASTEXITCODE
```

`-PythonVersionPattern` matches the entire reported version. For an exact documented version such as 3.13.17, use `'3\.13\.17'`. If a project supports stable releases in both 3.13 and 3.14, use `'3\.(13|14)\.\d+'`. Project mode requires an explicit rule because projects vary. For complex requirements, cross-check the interpreter using the project's own tooling.

Project mode fails if the reported executable path is outside the supplied root or its version fails the supplied rule. It reports Git status and configured remotes without contacting the project's remote. If a project intentionally uses an external environment, verify the path and version using its own workflow. Use workstation mode for the Playbook.

## Manual Checks

Complete the applicable checks after the automated audit:

- Compare the reported Python release with the [upstream support table](https://devguide.python.org/versions/) and the architecture with your intended setup.
- In a **new** PyCharm terminal tab, run `$PSVersionTable.PSVersion` and confirm it is PowerShell
  7. Changing PyCharm's shell setting does not convert an already-open terminal.
- Open a known project in PyCharm and confirm its intended virtual environment activates.
- Confirm the project can run its own smoke check or test command.
- Confirm GitHub access against a repository you are authorized to use when network access is
  available. Use the configured Git transport when verifying that repository.
- Review PATH warnings in context. An absent directory can be a harmless remnant of uninstalled
  software, while an unexpected user-profile entry in Machine PATH requires investigation.

## Interpret and Investigate Results

Start with the first failure, because later checks may depend on it. Read the next-step text
printed beside that result, run the suggested inspection command, and gather evidence before
repairing anything. A warning should be reviewed but does not by itself mean the machine is
unusable.

After a repair:

1. Close the affected terminal or application.
2. Open a fresh session.
3. Run the focused verification command.
4. Run the full audit again.

Do not make several speculative changes between audit runs. A single change followed by fresh
verification preserves the evidence needed to understand the cause.

## Project-Level Smoke Check

Run the project's documented verification command from its repository root with the intended
virtual environment active. Examples include a test suite, framework health check, or a safe
application startup. The workstation audit cannot choose this command because each repository
defines its own contract.

Record the repository path and branch, active Python executable, exact command, exit code, and
relevant output.

## Request Troubleshooting Help

Capture the audit without changing its readable console output:

```powershell
.\verify-workstation.ps1 *>&1 |
    Tee-Object -FilePath ".\workstation-audit.txt"
```

For project mode, use the project path and version rule from the earlier example:

```powershell
.\verify-workstation.ps1 -ProjectPath $projectPath -PythonVersionPattern '3\.13\.\d+' *>&1 |
    Tee-Object -FilePath ".\workstation-audit.txt"
```

Review the file before sharing it. Include the failing result, exact command, what changed
immediately before the problem, and whether it was reproduced in a fresh terminal. The script
avoids unrelated environment variables and secrets, but output can include configured Git
identity, executable paths, project paths, branches, and remote URLs.
