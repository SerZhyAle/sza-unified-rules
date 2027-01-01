#requires -Version 7.0
<#
.SYNOPSIS
    Cases for CTR-SCHEME: tools/lib/flow-scheme.ps1 over a scratch scheme folder (CANONR-1551).

.DESCRIPTION
    A minimal scheme and its three registries are written to a scratch folder; one accepted and several refused
    variants run over it. Nothing outside the scratch folder is written.
#>
Set-StrictMode -Off
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/flow-scheme.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('flow-scheme-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$run = 0; $failed = 0

$good = '{"format":"sza-workflow-scheme","schemaVersion":1,"id":"t","version":"1.0","categories":["todo"],' +
    '"actors":{"owner":{}},"statuses":[{"id":"Draft","category":"todo"}],"sets":{"a":["Draft"]},' +
    '"transitions":[{"id":"r","from":"*","to":"@a","actors":["owner"],"requires":[{"kind":"gate","gate":"g"},' +
    '{"kind":"link","type":"l"},{"kind":"attr","field":"f"}]}]}'

function Test-Case([string] $Name, [string] $Old, [string] $New, [string] $Expect, [string] $LinkPattern = '^x(.*)$', [switch] $StaleHistory) {
    $script:run++
    $dir = Join-Path $scratch "$script:run"
    $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'history'))
    $text = if ($Old) { $good.Replace($Old, $New) } else { $good }
    [IO.File]::WriteAllText((Join-Path $dir 't.scheme.json'), $text)
    [IO.File]::WriteAllText((Join-Path $dir 'history/t@1.0.json'), $(if ($StaleHistory) { "$text " } else { $text }))
    [IO.File]::WriteAllText((Join-Path $dir 'fields.registry.json'), '{"format":"sza-field-registry","schemaVersion":1,"fields":[{"id":"f"}]}')
    [IO.File]::WriteAllText((Join-Path $dir 'links.registry.json'), (@{ format = 'sza-link-registry'; schemaVersion = 1; links = @(@{ id = 'l'; patterns = @($LinkPattern) }) } | ConvertTo-Json -Depth 4))
    [IO.File]::WriteAllText((Join-Path $dir 'gates.registry.json'), '{"format":"sza-gate-registry","schemaVersion":1,"gates":[{"id":"g"}]}')
    $messages = @(Test-SzaFlowScheme -SchemeDir $dir | ForEach-Object message) -join '; '
    $ok = if ($Expect) { $messages -like "*$Expect*" } else { -not $messages }
    if ($ok) { "CASE  $Name ... PASS" } else { $script:failed++; "CASE  $Name ... FAIL: $messages" }
}

try {
    Test-Case 'a consistent scheme passes' '' '' ''
    Test-Case 'unknown format version' '"schemaVersion":1,"id"' '"schemaVersion":2,"id"' 'unknown schemaVersion'
    Test-Case 'unknown status' '"to":"@a"' '"to":"Gone"' "unknown status or set 'Gone'"
    Test-Case 'unknown set' '"to":"@a"' '"to":"@b"' "unknown status or set '@b'"
    Test-Case 'unknown gate' '"gate":"g"' '"gate":"h"' "unknown gate 'h'"
    Test-Case 'unknown link type' '"type":"l"' '"type":"m"' "unknown link type 'm'"
    Test-Case 'unknown field' '"field":"f"' '"field":"z"' "unknown field 'z'"
    Test-Case 'unknown actor' '"actors":["owner"]' '"actors":["ghost"]' "unknown actor 'ghost'"
    Test-Case 'duplicate rule id' '"transitions":[' '"transitions":[{"id":"r","from":"*","to":"*"},' "duplicate transitions id 'r'"
    Test-Case 'pattern that does not compile' '' '' 'does not compile' -LinkPattern '('
    Test-Case 'rewritten history' '' '' 'never rewritten' -StaleHistory
}
finally {
    if ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}

"flow-scheme.tests: $($run - $failed)/$run passed"
if ($failed) { exit 1 }
exit 0
