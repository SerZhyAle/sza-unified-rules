# Attachment support shared by plain and catalog-backed draft capture.
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoFileTime)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Resolve-DraftAttachments([string] $Attach) {
    $paths = [Collections.Generic.List[string]]::new()
    foreach ($part in ($Attach -split ';')) {
        if ([string]::IsNullOrWhiteSpace($part)) { continue }
        $path = [IO.Path]::GetFullPath($part.Trim())
        if ([IO.Directory]::Exists($path)) { throw "attachment '$path' is a folder; attach the files inside it" } # native-guard: loop site, a wrapper call costs about 21 ms per pass
        if (-not [IO.File]::Exists($path)) { throw "attachment '$path' does not exist" } # native-guard: loop site, a wrapper call costs about 21 ms per pass
        foreach ($seen in $paths) {
            if ([string]::Equals($seen, $path, [StringComparison]::OrdinalIgnoreCase)) { throw "attachment '$path' is given twice" }
        }
        try {
            # native-guard: readability probe under a share mode, no FileDO operation (filedo:FILEDO-1081)
            $stream = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            $stream.Dispose()
        }
        catch { throw "attachment '$path' cannot be read: $($_.Exception.Message)" }
        $paths.Add($path)
    }
    return $paths.ToArray()
}

function Copy-DraftAttachments([string[]] $Paths, [string] $SpecPath, [string] $Newline) {
    if (-not $Paths.Count) { return '' }
    $parent = [IO.Path]::GetDirectoryName($SpecPath)
    $ticketFolder = [IO.Path]::GetFileNameWithoutExtension($SpecPath)
    $dir = Join-Path (Join-Path $parent $ticketFolder) 'attachments'
    New-SzaFileDoDirectory -Path $dir -Permanent
    $links = [Collections.Generic.List[string]]::new()
    foreach ($path in $Paths) {
        $base = [IO.Path]::GetFileName($path)
        $n = 1
        do {
            $name = '{0:D2}__{1}' -f $n, $base
            $destination = Join-Path $dir $name
            $n++
        } while ([IO.File]::Exists($destination)) # native-guard: loop site, a wrapper call costs about 21 ms per pass
        try { Copy-SzaFileDoItem -Source $path -Destination $destination -Permanent }
        catch { throw "could not copy '$path' to '$destination': $($_.Exception.Message)" }
        $label = $base.Replace('\', '\\').Replace('[', '\[').Replace(']', '\]')
        $url = [uri]::EscapeDataString($ticketFolder) + '/attachments/' + [uri]::EscapeDataString($name)
        $links.Add("- [$label]($url)")
    }
    return $Newline + $Newline + '**Attachments:**' + $Newline + ($links -join $Newline) + $Newline
}

# The request text goes into a ticket once. A template with a second {{TEXT}} token (section 0 plus a second block)
# gets a pointer there instead of a second copy. The later tokens are replaced first, so a token inside the text
# itself is never expanded or removed.
function Add-DraftOwnerText([string] $Body, [string] $Value) {
    $token = '{{TEXT}}'
    $at = $Body.IndexOf($token, [StringComparison]::Ordinal)
    if ($at -lt 0) { return $Body }
    $tail = $Body.Substring($at + $token.Length)
    if ($tail.Contains($token)) {
        Write-Host 'capture-draft: the ticket template has more than one {{TEXT}} token; the request text is written once, at the first' -ForegroundColor Yellow
        $tail = $tail.Replace($token, '(The request text stands once, above.)')
    }
    return $Body.Substring(0, $at) + $Value + $tail
}

# A project-owned capture script that takes no -Attach: the ticket it wrote gets the files afterwards, linked right
# after the first verbatim copy of the request text, so the text itself is never touched.
function Add-DraftAttachmentLinks([string[]] $Paths, [string] $SpecPath, [string] $RequestText) {
    if (-not $Paths.Count) { return }
    if (-not (Test-SzaFileDoPath -Path $SpecPath -PathType Leaf -DotNet)) { throw "the spec file $SpecPath does not exist" }
    $body = Get-SzaFileDoText -Path $SpecPath -PreserveEol
    $request = $RequestText.TrimEnd()
    $at = if ($request) { $body.IndexOf($request, [StringComparison]::Ordinal) } else { -1 }
    if ($at -lt 0) { throw "the request text was not found verbatim in $SpecPath, so the links have no place in section 0" }
    $eol = if ($body.Contains("`r`n")) { "`r`n" } else { "`n" }
    $block = Copy-DraftAttachments -Paths $Paths -SpecPath $SpecPath -Newline $eol
    $end = $at + $request.Length
    Set-SzaFileDoText -Path $SpecPath -Content ($body.Substring(0, $end) + $block.TrimEnd() + $body.Substring($end)) -Replace
}
