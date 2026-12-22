# The one test of HARNESS-PROFILE rule 22 (CANONR-0688): a repository whose files include compiled sources
# declares commands.compileCheck, or writes why not in commands.compileCheckSkipReason. Shared by
# check-compliance.ps1 (SZA-PROF01) and the portfolio doctor. Reads only what it is given; runs nothing.

function Get-SzaCompiledSource {
    # The first compiled source among repo-relative paths, or $null. Vendored, built and sample trees do not count.
    param([AllowEmptyCollection()][AllowNull()][string[]]$Files)
    foreach ($f in $Files) {
        if ($f -notmatch '\.(cs|vb|go|kt|java|rs|c|cc|cpp|swift)$') { continue }
        if ($f -match '(^|/)(node_modules|vendor|third_party|bin|obj|dist|testdata|fixtures|templates)/') { continue }
        return $f
    }
    return $null
}

function Test-SzaCompileCheckDeclared {
    # $true when the parsed profile carries the command or the written reason.
    param($ProfileData)
    if ($null -eq $ProfileData) { return $false }
    $commands = if ($ProfileData -is [Collections.IDictionary]) {
        if ($ProfileData.Contains('commands')) { $ProfileData['commands'] } else { $null }
    } elseif ($null -ne $ProfileData.PSObject.Properties['commands']) {
        $ProfileData.commands
    } else {
        $null
    }
    if ($null -eq $commands) { return $false }
    foreach ($key in @('compileCheck', 'compileCheckSkipReason')) {
        $val = if ($commands -is [Collections.IDictionary]) {
            if ($commands.Contains($key)) { $commands[$key] } else { $null }
        } elseif ($null -ne $commands.PSObject.Properties[$key]) {
            $commands.$key
        } else {
            $null
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$val)) { return $true }
    }
    return $false
}
