# TASK-FLOW 0.104 section 79 item C: the first write of a project that is one registry row (a `prefix`, no profile)
# creates the three ledger files and the ticket template, each only when absent. Nothing else: the stamp, the profile
# and the rule files come from the init scripts. Dot-sourced by insert.ps1 and capture-draft.ps1, after _profile.ps1.

function Initialize-SzaRowTicketFiles {
    $root = Get-SzaProjectRoot
    if ([IO.File]::Exists((Join-Path $root '.sza-profile.json'))) { return }
    if ($null -eq (Get-SzaRegistryRow -Path $root)) { return }
    $specs = Get-SzaPath 'specsDir'
    [void][IO.Directory]::CreateDirectory($specs)
    foreach ($key in 'journal', 'journalArchive', 'burnedIds') {
        $file = Get-SzaPath $key
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
        # CreateNew: two first writes at once never empty a ledger the other one has begun.
        try { ([IO.FileStream]::new($file, [IO.FileMode]::CreateNew)).Dispose() }
        catch [IO.IOException] { if (-not [IO.File]::Exists($file)) { throw } }
    }
    $template = Join-Path $specs 'TICKET_TEMPLATE.md'
    $source = Join-Path (Split-Path -Parent $PSScriptRoot) 'scaffold/templates/ticket-template.md'
    if (-not [IO.File]::Exists($template) -and [IO.File]::Exists($source)) {
        try { [IO.File]::Copy($source, $template, $false) }
        catch [IO.IOException] { if (-not [IO.File]::Exists($template)) { throw } }
    }
}
