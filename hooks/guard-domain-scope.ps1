<#
guard-domain-scope.ps1 - PreToolUse hook (Edit|Write; edit_file|write_file via agy-hook.cjs).

Refuses edits outside the pass's declared code domains when SZA_PASS_ALLOWED_DOMAINS is non-empty
(TASK-FLOW section 64 item E). Inert in ordinary sessions where the variable is unset or empty; the
bash pre-filter in hooks.json skips spawning pwsh entirely when unset.

Escape hatch: SZA_HOOKS_OFF=1. Fails open on any parse, path, IO or resolver error.
On exit 2, appends a refusal marker JSONL line to <tempDir>/<SZA_PASS_TICKET>/domain-drift.jsonl
when SZA_PASS_TICKET is set; marker write failures never alter the verdict.

Exit codes (DEVELOPMENT.md section 15): 0 allow; 2 refuse, reason on stderr.
#>
if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { exit 0 }
$rawAllowed = [string]$env:SZA_PASS_ALLOWED_DOMAINS
if ([string]::IsNullOrWhiteSpace($rawAllowed)) { exit 0 }

function Find-ProfileRoot([string]$Start) {
    $d = $Start
    while ($d) {
        if (Test-Path -LiteralPath (Join-Path $d '.sza-profile.json') -PathType Leaf) { return $d }
        $d = [IO.Path]::GetDirectoryName($d)
    }
    return $null
}

function Get-RepoTempDir([string]$RepoRoot) {
    $tempRel = 'temp'
    try {
        $profilePath = Join-Path $RepoRoot '.sza-profile.json'
        $cfg = Get-Content -Raw -LiteralPath $profilePath -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($cfg.PSObject.Properties['paths'] -and $cfg.paths -and
            $cfg.paths.PSObject.Properties['tempDir'] -and
            -not [string]::IsNullOrWhiteSpace([string]$cfg.paths.tempDir)) {
            $tempRel = [string]$cfg.paths.tempDir
        }
    } catch { }
    if ([IO.Path]::IsPathRooted($tempRel)) { return $tempRel }
    return (Join-Path $RepoRoot $tempRel)
}

try {
    $allowedDomains = @($rawAllowed -split '[,;\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($allowedDomains.Count -eq 0) { exit 0 }

    $rawInput = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($rawInput)) { exit 0 }
    $payload = $rawInput | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $payload) { exit 0 }

    $path = ''
    if ($null -ne $payload.PSObject.Properties['toolCall'] -and $null -ne $payload.toolCall) {
        $toolName = if ($null -ne $payload.toolCall.PSObject.Properties['name']) { [string]$payload.toolCall.name } else { '' }
        if ($toolName -and $toolName -notin @('edit_file', 'write_file')) { exit 0 }
        $argsObj = if ($null -ne $payload.toolCall.PSObject.Properties['args']) { $payload.toolCall.args } else { $null }
        if ($null -ne $argsObj -and $null -ne $argsObj.PSObject.Properties['Path']) { $path = [string]$argsObj.Path }
    } elseif ($null -ne $payload.PSObject.Properties['tool_input'] -and $null -ne $payload.tool_input) {
        $toolName = if ($null -ne $payload.PSObject.Properties['tool_name']) { [string]$payload.tool_name } else { '' }
        if ($toolName -and $toolName -notin @('Edit', 'Write')) { exit 0 }
        if ($null -ne $payload.tool_input.PSObject.Properties['file_path']) { $path = [string]$payload.tool_input.file_path }
    } else {
        exit 0
    }
    if ([string]::IsNullOrWhiteSpace($path)) { exit 0 }

    if (-not [IO.Path]::IsPathRooted($path)) {
        $baseDir = if ($null -ne $payload.PSObject.Properties['cwd'] -and $payload.cwd) { [string]$payload.cwd }
            elseif (-not [string]::IsNullOrWhiteSpace($env:SZA_PROJECT_ROOT)) { $env:SZA_PROJECT_ROOT }
            elseif (-not [string]::IsNullOrWhiteSpace($env:CLAUDE_PROJECT_DIR)) { $env:CLAUDE_PROJECT_DIR }
            else { (Get-Location).Path }
        $path = Join-Path $baseDir $path
    }

    $root = if (-not [string]::IsNullOrWhiteSpace($env:SZA_PROJECT_ROOT)) {
        $env:SZA_PROJECT_ROOT
    } else {
        Find-ProfileRoot ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($path)))
    }
    if (-not $root) { exit 0 }

    $prevWarning = $WarningPreference
    $prevRoot = $env:SZA_PROJECT_ROOT
    $verdicts = @()
    try {
        $WarningPreference = 'SilentlyContinue'
        $env:SZA_PROJECT_ROOT = $root
        $ticketDomains = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/locks/ticket-domains.ps1'
        if (-not (Get-Command Get-SzaPathScopeVerdict -CommandType Function -ErrorAction SilentlyContinue)) {
            . $ticketDomains
        }
        $verdicts = @(Get-SzaPathScopeVerdict -RepoPath $root -Path @($path) -AllowedDomains $allowedDomains)
    } finally {
        $WarningPreference = $prevWarning
        if ($null -eq $prevRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue }
        else { $env:SZA_PROJECT_ROOT = $prevRoot }
    }
    if ($verdicts.Count -eq 0) { exit 0 }
    $verdict = $verdicts[0]
    if ($verdict.allowed) { exit 0 }

    $domainsText = (@($verdict.domains) -join ', ')
    $allowedText = ($allowedDomains -join ', ')
    $widenTo = if ($verdict.why -eq 'sharedExcluded') { 'Code' } else { "include $domainsText" }
    $msg = if ($verdict.why -eq 'sharedExcluded') {
        "REFUSED (sza domain scope): '$($verdict.path)' is a shared-excluded path (domains: $domainsText; allowed: $allowedText). Widen **Domains:** in the spec header to $widenTo, leave the ticket In Progress or Partial, and end this pass cleanly for a neutral drift-requeue."
    } else {
        "REFUSED (sza domain scope): '$($verdict.path)' requires domains [$domainsText] outside allowed [$allowedText]. Widen **Domains:** in the spec header to $widenTo, leave the ticket In Progress or Partial, and end this pass cleanly for a neutral drift-requeue."
    }

    $ticket = [string]$env:SZA_PASS_TICKET
    if (-not [string]::IsNullOrWhiteSpace($ticket) -and $ticket -notmatch '[\\/]' -and $ticket -notin @('.', '..')) {
        try {
            $markerDir = Join-Path (Get-RepoTempDir $root) $ticket
            [void][IO.Directory]::CreateDirectory($markerDir)
            $markerPath = Join-Path $markerDir 'domain-drift.jsonl'
            $line = [ordered]@{
                ticket  = $ticket
                at      = [DateTime]::UtcNow.ToString('o')
                path    = [string]$verdict.path
                domains = [string[]]@($verdict.domains)
                why     = [string]$verdict.why
                allowed = [string[]]@($allowedDomains)
            } | ConvertTo-Json -Compress -Depth 4
            [IO.File]::AppendAllText($markerPath, $line + "`n", [Text.UTF8Encoding]::new($false))
        } catch { }
    }

    [Console]::Error.WriteLine($msg)
    exit 2
} catch {
    exit 0
}
