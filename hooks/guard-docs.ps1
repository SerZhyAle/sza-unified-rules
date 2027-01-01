<#
guard-docs.ps1 - Claude Code PreToolUse hook (Edit, Write, Bash, PowerShell, FileDO write_text and replace_text), shipped
by the sza plugin.

Refuses to change a project's published documentation, or to run its picture scripts, before release preparation
reaches window-freeze (TASK-FLOW 0.82 section 57 item E, CANONR-0716). The project names those paths in
.sza-profile.json (publishedDocs); a project that names nothing is never touched. prefilter-docs.sh starts it only
when the payload mentions a declared entry. Escape hatch: SZA_HOOKS_OFF=1. Fails open on any parse or IO error.

Exit codes (DEVELOPMENT.md section 15): 0 allow; 2 refuse, reason on stderr.
#>
if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { exit 0 }

function Find-ProfileRoot([string] $Start) {
    $d = $Start
    while ($d) {
        # native-guard: runs before the library is loaded
        if (Test-Path -LiteralPath (Join-Path $d '.sza-profile.json') -PathType Leaf) { return $d }
        $d = [IO.Path]::GetDirectoryName($d)
    }
    return $null
}

try {
    . (Join-Path $PSScriptRoot 'lib/payload-targets.ps1')
    $payload = Read-SzaHookPayload | ConvertFrom-Json
    $tool = [string]$payload.tool_name
    $command = [string]$payload.tool_input.command
    $cwd = if ($payload.PSObject.Properties['cwd'] -and $payload.cwd) { [string]$payload.cwd }
    elseif ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).Path }

    # The target files by repository; a command is judged once, from the session's folder.
    $repos = [ordered]@{}
    if ($tool -in (@('Edit', 'Write') + $SzaFileDoTextTools)) {
        $command = ''
        foreach ($target in @(Get-SzaPayloadTargets -Tool $tool -ToolInput $payload.tool_input -BaseDir $cwd)) {
            $path = [IO.Path]::GetFullPath($target.path)
            $root = Find-ProfileRoot ([IO.Path]::GetDirectoryName($path))
            if ($root) { $repos[$root] = @($repos[$root]) + $path }
        }
    }
    elseif ($command) {
        $root = Find-ProfileRoot $cwd
        if ($root) { $repos[$root] = @() }
    }

    :repo foreach ($root in @($repos.Keys)) {
        $env:SZA_PROJECT_ROOT = $root
        $harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness'
        $fdCli = Join-Path $harness 'lib/filedo-cli.ps1'
        $script:HasFileDoCli = [IO.File]::Exists($fdCli) # native-guard: probes for the library before it is loaded
        if ($script:HasFileDoCli) { . $fdCli }
        . (Join-Path $harness '_profile.ps1') # loaded per repository: it resets the profile it holds
        . (Join-Path $harness 'spec_catalog/_published-docs.ps1')
        if (-not (Test-PublishedDocsAdopted)) { continue }

        $hit = $null
        if ($command) { $hit = Find-PublishedDocsCommandHit -Command $command -Root $root }
        foreach ($path in @($repos[$root] | Where-Object { $_ })) {
            $rel = ConvertTo-ReleaseNoteRelativePath -Path $path -Root $root
            if (Test-PublishedDocPath $rel) { $hit = $rel; break }
        }
        if (-not $hit) { continue }
        $opening = Get-PublishedDocsOpening
        if ($opening.open) { continue }

        # The owner's word covers one ticket: the pass's own ticket, else a ticket now In Progress.
        $state = Read-ReleasePrepState -SpecsDir (Get-SzaPath 'specsDir')
        foreach ($a in @($state.docsAllowed)) {
            $id = [string](Get-ReleasePrepProp $a 'id' '')
            if (-not $id) { continue }
            if ($env:SZA_PASS_TICKET) { if ($env:SZA_PASS_TICKET -ieq $id) { continue repo }; continue }
            $journal = Get-SzaPath 'journal'
            if (-not [IO.File]::Exists($journal)) { continue } # native-guard: hook hot path, the wrapper costs about 21 ms per call
            $journalLines = if ($script:HasFileDoCli) {
                $WarningPreference = 'SilentlyContinue'
                Get-SzaFileDoTextLines -Path $journal
            } else { [IO.File]::ReadLines($journal) }
            foreach ($line in $journalLines) {
                if (-not $line.Trim()) { continue }
                $rec = $line | ConvertFrom-Json
                if ($rec.id -ieq $id -and $rec.status -ceq 'In Progress') { continue repo }
            }
        }
        [Console]::Error.WriteLine("REFUSED (sza published documentation): '$hit' is published documentation of this project and $($opening.why). $(Get-PublishedDocsAdvice) TASK-FLOW section 57 item E.")
        exit 2
    }
    exit 0
}
catch {
    exit 0
}
