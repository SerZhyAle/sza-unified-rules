# Local evidence for repository file recovery. Dot-source alongside the catalog helpers.
function Test-DamagedFileDoAction {
    param([string]$Text)
    $action = $Text -replace '^\s*(?:-\s*)?(?:\*\*)?DO:(?:\*\*)?\s*', ''
    if ($action -match '^\s*(Q|APPROVE):| - (done|dropped) \d{4}-\d\d-\d\d') { return $false }
    if ($action -match '\b(cash|funds|fees?|personal data|mobile data|accounts?|sign[ -]?in|log[ -]?in|credentials?|consoles?|stores?|releases?|switch(es)?|money|payments?|billing|phones?|devices?|user data|purchases?|subscriptions?|passwords?|publish|upload|deploy|approve)\b') {
        return $false
    }
    return ($action -match '\b(restore|revert|recover|repair)\b' -and
        $action -match '\b(damaged|corrupt(ed)?|garbled|mangled|broken|overwritten|clobbered)\b' -and
        $action -match '\b(files?|sources?|scripts?|repo(sitory)?|code)\b|[\w-]+\.[\w]{1,12}\b')
}

function Resolve-DamagedFilePath {
    param([string]$RepoRoot, [string]$Name)
    $root = [IO.Path]::GetFullPath($RepoRoot).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    $path = [IO.Path]::GetFullPath([IO.Path]::Combine($root, ($Name -replace '[\\/]', [IO.Path]::DirectorySeparatorChar)))
    $comparison = if ($env:OS -eq 'Windows_NT') { 'OrdinalIgnoreCase' } else { 'Ordinal' }
    if ($path.StartsWith($root, $comparison)) { return $path.Substring($root.Length).Replace('\','/') }
}

function Get-DamagedFileDoPaths {
    param([string]$RepoRoot, [string[]]$Texts)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pattern = '(?:[\x60"''](?<quoted>[^"''\x60\r\n]+)[\x60"'']|(?<bare>[^\s,;()\[\]{}<>"''\x60]+))'
    foreach ($line in $Texts) {
        if ($line -match '^\s*(?:-\s+)?(?:\*\*)?(?:Q|APPROVE):') { continue }
        foreach ($token in [regex]::Matches($line, $pattern)) {
            $name = $token.Value.Trim([char[]]@(39,34,96,42)).TrimEnd('.',',',':')
            if ($name -match '://|^[/\\]{2}' -or $name -notmatch '[\w-]+\.[\w-]+$') { continue }
            try { $relative = Resolve-DamagedFilePath $RepoRoot $name } catch { continue }
            if ($relative -and $seen.Add($relative)) { $relative }
        }
    }
}

function Invoke-DamagedFileCompile {
    param([string]$RepoRoot, [string]$CompileCommand, [int]$CompileTimeoutSeconds)
    if ($env:SZA_DAMAGED_BLOCKS_STUB) {
        $raw = $env:SZA_DAMAGED_BLOCKS_STUB
        if ([IO.File]::Exists($raw)) { $raw = [IO.File]::ReadAllText($raw) }
        $stub = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($stub.PSObject.Properties['compile']) { $stub = $stub.compile }
        if ($stub -is [int] -or $stub -is [long]) { return $stub }
        if ($stub.PSObject.Properties['timedOut']?.Value) { return }
        if ($null -eq $stub.exitCode) { throw 'Missing stub exitCode' }
        $exitCode = 0
        if (![int]::TryParse([string]$stub.exitCode, [ref]$exitCode)) { throw 'Invalid stub exitCode' }
        return $exitCode
    }
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = 'pwsh'
    $start.WorkingDirectory = $RepoRoot
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $scriptText = $CompileCommand + [Environment]::NewLine + 'if (-not $?) { exit 1 }; exit $LASTEXITCODE'
    foreach ($arg in @('-NoProfile','-NonInteractive','-EncodedCommand',[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($scriptText)))) {
        $start.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
        $stderr = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
        if (-not $process.WaitForExit($CompileTimeoutSeconds * 1000)) {
            $process.Kill($true)
            $process.WaitForExit()
            return
        }
        return $process.ExitCode
    } finally { $process.Dispose() }
}

function Test-DamagedFileDiskState {
    param([string]$RepoRoot, [string[]]$Paths, [string]$CompileCommand, [switch]$NoCompile, [switch]$RequireCompile,
          [ValidateRange(1,3600)][int]$CompileTimeoutSeconds = 120)
    $result = [pscustomobject]@{ state = 'unverified'; evidence = 'no-proof' }
    $names = @()
    foreach ($name in $Paths) {
        $result.state = 'still-damaged'
        $result.evidence = "invalid-file: $name"
        try {
            $relative = Resolve-DamagedFilePath $RepoRoot $name
            if (!$relative) { return $result }
            $file = Join-Path $RepoRoot $relative
            if (![IO.File]::Exists($file)) { return $result }
            $current = $RepoRoot
            foreach ($part in $relative.Split('/')) {
                $current = Join-Path $current $part
                if ([IO.File]::GetAttributes($current) -band [IO.FileAttributes]::ReparsePoint) { return $result }
            }
            $body = [IO.File]::ReadAllText($file)
            if (!$body.Length -or $body.Contains([char]0) -or $body.Contains([char]0xfffd)) { return $result }
            switch ([IO.Path]::GetExtension($file)) {
                '.ps1' {
                    $errors = $null
                    $null = [Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errors)
                    if ($errors.Count) { return $result }
                }
                '.json' {
                    if (!$body.Trim()) { return $result }
                    $null = ConvertFrom-Json -InputObject $body -ErrorAction Stop
                }
                { $_ -in '.xml','.xaml','.csproj','.vbproj','.props','.targets' } { $null = [xml]$body }
            }
            $names += $relative
        } catch { return $result }
    }
    $result.state = 'unverified'
    $result.evidence = 'no-proof'
    if (!$RequireCompile -and $names.Count -and (Get-Command git -CommandType Application -ErrorAction Ignore) -and (Test-Path -LiteralPath (Join-Path $RepoRoot '.git'))) {
        $tracked = & git -C $RepoRoot --literal-pathspecs ls-files --error-unmatch -- @names 2>$null
        if ($LASTEXITCODE -eq 0 -and @($tracked).Count -eq $names.Count) {
            $changes = & git -C $RepoRoot --literal-pathspecs status --porcelain -- @names 2>$null
            if ($LASTEXITCODE -eq 0 -and !$changes) {
                $result.state = 'whole'
                $result.evidence = 'clean-vs-head'
                return $result
            }
        }
    }
    if ($NoCompile -or [string]::IsNullOrWhiteSpace($CompileCommand)) { return $result }
    try { $code = Invoke-DamagedFileCompile $RepoRoot $CompileCommand $CompileTimeoutSeconds }
    catch { $result.evidence = 'compile-unavailable'; return $result }
    if ($null -eq $code) { $result.evidence = 'compile-timeout' }
    elseif ($code -eq 0) { $result.state = 'whole'; $result.evidence = 'compile-pass' }
    else { $result.state = 'still-damaged'; $result.evidence = 'compile-failed' }
    return $result
}

function Resolve-DamagedFileDoSpec {
    param([string]$File, [Alias("Actions","Texts")][string[]]$DoTexts, [string]$Date = (Get-Date -Format yyyy-MM-dd), [string]$Evidence,
          [switch]$Preview, [switch]$DiskNote)
    if (!(Get-Command Set-SzaFileDoTextAtomic -ErrorAction Ignore)) {
        . (Join-Path $PSScriptRoot '../lib/filedo-cli.ps1')
    }
    $doc = Get-SzaFileDoTextExact -Path $File
    $original = $doc.Text
    $nl = if ($original.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = [Collections.Generic.List[string]]::new()
    $lines.AddRange([string[]]($original -split '\r?\n'))
    $pending = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($action in $DoTexts) {
        $flat = ($action -replace '^\s*(?:-\s*)?(?:\*\*)?DO:(?:\*\*)?\s*','' -replace '\s+',' ').Trim()
        if (Test-DamagedFileDoAction $flat) { [void]$pending.Add($flat) }
    }
    $matched = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $suffix = " - done $Date" + ": verified whole on disk ($Evidence)"
    $level = 0
    $insert = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line -match '^(#{1,6})\s+') {
            if ($Matches[1].Length -le $level) { $level = 0 }
            if ($line -match '^(#{2,4})\s+(?:[\d.]+\s+)?Owner inputs\b') { $level = $Matches[1].Length }
        }
        if (!$level) { continue }
        $insert = $i + 1
        if ($line -cmatch '^\s*-\s+\*\*DO:\*\*\s*(.*?)\s*$') {
            $key = ($Matches[1] -replace '\s+',' ').Trim()
            if ($pending.Contains($key)) {
                $lines[$i] = $line.TrimEnd() + $suffix
                [void]$matched.Add($key)
            }
        }
    }
    if ($pending.Count) {
        if ($insert -lt 0) {
            $lines.Add('')
            $lines.Add('### Owner inputs')
            $insert = $lines.Count
        }
        foreach ($action in $pending) {
            if (!$matched.Contains($action)) {
                $lines.Insert($insert++, "- **DO:** $action$suffix")
            }
        }
        if ($DiskNote) { $lines.AddRange([string[]]@('', "### Disk re-check ($Date)", '', "Verified whole on disk ($Evidence).", '')) }
    }
    $updated = $lines -join $nl
    if (!$Preview -and $updated -cne $original) {
        Set-SzaFileDoTextAtomic -Path $File -Content $updated -Bom:$doc.HasBom
    }
    return $updated
}
