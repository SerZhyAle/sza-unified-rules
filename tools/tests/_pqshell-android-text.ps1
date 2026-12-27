# Shared by the pqshell-android-*.tests.ps1 static guards. User-visible text lives in string resources, so a
# guard that asserts wording reads the Kotlin source with each R.string reference followed by its Russian value.
$script:PqRussianStrings = $null

function Expand-PqKotlinText([string]$Source) {
    if ($null -eq $script:PqRussianStrings) {
        $path = Join-Path $PSScriptRoot '..\harness\portfolio\android\app\src\main\res\values-ru\strings.xml'
        $map = @{}
        foreach ($node in @(([xml][IO.File]::ReadAllText($path)).resources.string)) {
            $map[[string]$node.name] = ([string]$node.InnerText).Replace("\'", "'").Replace('\"', '"')
        }
        $script:PqRussianStrings = $map
    }
    return [regex]::Replace($Source, 'R\.string\.(\w+)', {
            param($m)
            $key = $m.Groups[1].Value
            if ($script:PqRussianStrings.ContainsKey($key)) { return "$($m.Value) `"$($script:PqRussianStrings[$key])`"" }
            return $m.Value
        })
}
