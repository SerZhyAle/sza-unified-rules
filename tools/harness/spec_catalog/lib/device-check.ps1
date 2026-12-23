if (-not (Test-Path -LiteralPath 'Function:\Set-FileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}

function Get-SpecDeviceCheck {
    param([Parameter(Mandatory)][string] $Path)

    foreach ($line in @(Get-FileDoTextLines -Path $Path)) {
        if ($line -cmatch '^\*\*Device check:\*\*\s*(\S.*)$') {
            $Matches[1].TrimEnd()
        }
    }
}
