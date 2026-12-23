if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}

function Get-SpecDeviceCheck {
    param([Parameter(Mandatory)][string] $Path)

    foreach ($line in @(Get-SzaFileDoTextLines -Path $Path)) {
        if ($line -cmatch '^\*\*Device check:\*\*\s*(\S.*)$') {
            $Matches[1].TrimEnd()
        }
    }
}
