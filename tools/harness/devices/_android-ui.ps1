#requires -Version 7.0
<#
.SYNOPSIS
    UI tree parsing, display shape / clip checking, frame analysis, and step-instead-of-pause settling.

.DESCRIPTION
    Dot-sourced library. Defines pure UI helpers plus bounded screen-settling helpers taking an adb path
    and device id (or an AdbRunner scriptblock for unit tests). Contains no product-specific literals.
#>

if (-not (Test-Path -LiteralPath 'Function:\Resolve-SzaFileDoCli')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Remove-AndroidInvisibleChars {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '' }
    return ($Value -replace '[\u200B\u200C\u200D\uFEFF\u00AD]', '')
}

function Add-AndroidUiNodesRecursive {
    param($Parent, [bool]$AncestorScrollable, $Acc)
    foreach ($child in $Parent.ChildNodes) {
        if ($child.NodeType -ne [System.Xml.XmlNodeType]::Element) { continue }
        $bounds = $child.GetAttribute('bounds')
        $m = [regex]::Match($bounds, '^\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]$')
        if ($m.Success) {
            $nodeText = $child.GetAttribute('text')
            $nodeDesc = $child.GetAttribute('content-desc')
            $nodeId   = $child.GetAttribute('resource-id')
            $isFocused = ($child.GetAttribute('focused') -eq 'true')
            if ($nodeText -or $nodeDesc -or $nodeId -or $isFocused) {
                $x1 = [int]$m.Groups[1].Value; $y1 = [int]$m.Groups[2].Value
                $x2 = [int]$m.Groups[3].Value; $y2 = [int]$m.Groups[4].Value
                $idSep = $nodeId.IndexOf(':id/')
                $Acc.Add([ordered]@{
                    label          = if ($nodeText) { $nodeText } elseif ($nodeDesc) { $nodeDesc } else { '' }
                    source         = if ($nodeText) { 'text' } elseif ($nodeDesc) { 'desc' } elseif ($nodeId) { 'id' } else { 'focused' }
                    labelled       = [bool]($nodeText -or $nodeDesc)
                    text           = $nodeText
                    desc           = $nodeDesc
                    resId          = $nodeId
                    resIdShort     = if ($idSep -ge 0) { $nodeId.Substring($idSep + 4) } else { '' }
                    class          = $child.GetAttribute('class')
                    leaf           = ($child.SelectNodes('node').Count -eq 0)
                    clickable      = ($child.GetAttribute('clickable') -eq 'true')
                    enabled        = ($child.GetAttribute('enabled') -ne 'false')
                    checkable      = ($child.GetAttribute('checkable') -eq 'true')
                    checked        = ($child.GetAttribute('checked') -eq 'true')
                    selected       = ($child.GetAttribute('selected') -eq 'true')
                    focused        = $isFocused
                    x1 = $x1; y1 = $y1; x2 = $x2; y2 = $y2
                    tapX           = [int](($x1 + $x2) / 2)
                    tapY           = [int](($y1 + $y2) / 2)
                    scrollAncestor = $AncestorScrollable
                }) | Out-Null
            }
        }
        Add-AndroidUiNodesRecursive $child ($AncestorScrollable -or ($child.GetAttribute('scrollable') -eq 'true')) $Acc
    }
}

function Get-AndroidUiNodes {
    param([Parameter(Mandatory)][xml]$Tree)
    $acc = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $Tree.DocumentElement) {
        Add-AndroidUiNodesRecursive $Tree.DocumentElement $false $acc
    }
    return @($acc.ToArray())
}

function Add-AndroidCliLayoutNode {
    param([System.Xml.XmlDocument]$Doc, [System.Xml.XmlElement]$Parent, $Node)
    $el = $Doc.CreateElement('node')
    $interactions = @($Node.interactions | ForEach-Object { "$_".ToUpperInvariant() })
    # The android CLI emits the state flags as `state` (singular); `states` is read as a fallback.
    $states = @()
    foreach ($stateProp in @('state', 'states')) {
        if ($Node.PSObject.Properties[$stateProp] -and $null -ne $Node.$stateProp) {
            $states += @($Node.$stateProp | ForEach-Object { "$_".ToUpperInvariant() })
        }
    }
    $flags = @($interactions + $states)
    $hasProp = { param([string]$Name) ($Node.PSObject.Properties[$Name] -and [bool]$Node.$Name) }
    $isDisabled = ($flags -contains 'DISABLED') -or ($Node.PSObject.Properties['enabled'] -and $Node.enabled -eq $false)
    $attrs = [ordered]@{
        'text'           = "$($Node.text)"
        'resource-id'    = "$($Node.'resource-id')"
        'class'          = "$($Node.class)"
        'content-desc'   = "$($Node.'content-desc')"
        'clickable'      = ($flags -contains 'CLICKABLE' -or (& $hasProp 'clickable')).ToString().ToLowerInvariant()
        'long-clickable' = ($flags -contains 'LONG_CLICKABLE' -or (& $hasProp 'long-clickable')).ToString().ToLowerInvariant()
        'focusable'      = ($flags -contains 'FOCUSABLE' -or (& $hasProp 'focusable')).ToString().ToLowerInvariant()
        'focused'        = ($flags -contains 'FOCUSED' -or (& $hasProp 'focused')).ToString().ToLowerInvariant()
        'checkable'      = ($flags -contains 'CHECKABLE' -or (& $hasProp 'checkable')).ToString().ToLowerInvariant()
        'checked'        = ($flags -contains 'CHECKED' -or (& $hasProp 'checked')).ToString().ToLowerInvariant()
        'selected'       = ($flags -contains 'SELECTED' -or (& $hasProp 'selected')).ToString().ToLowerInvariant()
        'enabled'        = (-not $isDisabled).ToString().ToLowerInvariant()
        'scrollable'     = ($flags -contains 'SCROLLABLE' -or (& $hasProp 'scrollable')).ToString().ToLowerInvariant()
        'bounds'         = "$($Node.bounds)"
    }
    foreach ($k in $attrs.Keys) { $el.SetAttribute($k, $attrs[$k]) }
    $Parent.AppendChild($el) | Out-Null
    foreach ($child in @($Node.children)) {
        if ($null -ne $child) { Add-AndroidCliLayoutNode $Doc $el $child }
    }
}

function ConvertFrom-AndroidCliLayout {
    param([Parameter(Mandatory)][string]$Json)
    $roots = @($Json | ConvertFrom-Json)
    $doc = New-Object System.Xml.XmlDocument
    $doc.AppendChild($doc.CreateXmlDeclaration('1.0', 'UTF-8', 'yes')) | Out-Null
    $hierarchy = $doc.CreateElement('hierarchy')
    $hierarchy.SetAttribute('rotation', '0')
    $doc.AppendChild($hierarchy) | Out-Null
    foreach ($root in $roots) {
        if ($null -ne $root) { Add-AndroidCliLayoutNode $doc $hierarchy $root }
    }
    return $doc.OuterXml
}

function ConvertFrom-AndroidDumpsysTopHierarchy {
    <#
    .SYNOPSIS
        Parses `dumpsys activity top` view hierarchy lines into uiautomator XML for ticking screens without Android CLI.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [AllowEmptyString()][string]$Package = ''
    )
    $doc = New-Object System.Xml.XmlDocument
    $doc.AppendChild($doc.CreateXmlDeclaration('1.0', 'UTF-8', 'yes')) | Out-Null
    $hierarchy = $doc.CreateElement('hierarchy')
    $hierarchy.SetAttribute('rotation', '0')
    $doc.AppendChild($hierarchy) | Out-Null

    $stack = [System.Collections.Generic.List[object]]::new()
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line -notmatch '^(\s+)([\w.$]+)\{[0-9a-f]+\s+(\S{8,9})\s+\S+\s+(-?\d+),(-?\d+)-(-?\d+),(-?\d+)(?:\s+#[0-9a-f]+)?(?:\s+(\S+):id/(\S+?))?[ }]') {
            continue
        }
        $indent = $Matches[1].Length
        $cls = $Matches[2]
        $flagsStr = $Matches[3]
        $visible = $flagsStr.StartsWith('V')
        $l = [int]$Matches[4]; $tp = [int]$Matches[5]; $r = [int]$Matches[6]; $b = [int]$Matches[7]
        $resPkg = if ($Matches[8]) { $Matches[8] } else { $Package }
        $entry = if ($Matches[9]) { $Matches[9] } else { '' }
        while ($stack.Count -gt 0 -and $stack[$stack.Count - 1].Indent -ge $indent) {
            $stack.RemoveAt($stack.Count - 1)
        }
        $parent = if ($stack.Count -gt 0) { $stack[$stack.Count - 1] } else { $null }
        $ox = if ($parent) { $parent.X } else { 0 }
        $oy = if ($parent) { $parent.Y } else { 0 }
        $vis = $visible -and (($null -eq $parent) -or $parent.Visible)
        $ax1 = $ox + $l; $ay1 = $oy + $tp; $ax2 = $ox + $r; $ay2 = $oy + $b
        $stack.Add([pscustomobject]@{ Indent = $indent; X = $ax1; Y = $ay1; Visible = $vis })
        if ($entry -and $vis -and $ax2 -gt $ax1 -and $ay2 -gt $ay1) {
            $el = $doc.CreateElement('node')
            $resId = if ($resPkg) { "${resPkg}:id/$entry" } else { $entry }
            $el.SetAttribute('text', '')
            $el.SetAttribute('content-desc', '')
            $el.SetAttribute('resource-id', $resId)
            $el.SetAttribute('class', $cls)
            $el.SetAttribute('clickable', $(if ($flagsStr.Contains('C')) { 'true' } else { 'false' }))
            $el.SetAttribute('enabled', $(if ($flagsStr.Contains('E')) { 'true' } else { 'false' }))
            $el.SetAttribute('focused', $(if ($flagsStr.Contains('F')) { 'true' } else { 'false' }))
            $el.SetAttribute('bounds', "[$ax1,$ay1][$ax2,$ay2]")
            $hierarchy.AppendChild($el) | Out-Null
        }
    }
    return $doc.OuterXml
}

function Select-AndroidUiNodesById {
    param($Nodes, [string]$Wanted, [switch]$Exact)
    $hits = [System.Collections.Generic.List[object]]::new()
    foreach ($n in $Nodes) {
        if (-not $n.resId) { continue }
        $match = if ($Exact) {
            $n.resId -eq $Wanted -or $n.resIdShort -eq $Wanted
        } else {
            $n.resId.IndexOf($Wanted, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
        }
        if ($match) { $hits.Add($n) | Out-Null }
    }
    return @($hits.ToArray())
}

function Select-AndroidUiNodesByLabel {
    param($Nodes, [string]$Label, [switch]$Exact)
    $normLabel = Remove-AndroidInvisibleChars $Label
    $hits = [System.Collections.Generic.List[object]]::new()
    foreach ($n in $Nodes) {
        $t = Remove-AndroidInvisibleChars $n.text
        $d = Remove-AndroidInvisibleChars $n.desc
        $match = if ($Exact) { $t -eq $normLabel -or $d -eq $normLabel } else { $t -like "*$normLabel*" -or $d -like "*$normLabel*" }
        if ($match) { $hits.Add($n) | Out-Null }
    }
    return @($hits.ToArray())
}

function Select-AndroidUiNodeNearLabel {
    param($Nodes, $Hits, [string]$Near, [switch]$Exact)
    $normNear = Remove-AndroidInvisibleChars $Near
    if (-not $normNear -or -not $Hits -or $Hits.Count -eq 0) { return $null }
    $labelMatches = @($Nodes | Where-Object {
        if (-not $_.labelled) { return $false }
        $t = Remove-AndroidInvisibleChars $_.text
        $d = Remove-AndroidInvisibleChars $_.desc
        if ($Exact) { return ($t -ceq $normNear -or $d -ceq $normNear) }
        return ($t -like "*$normNear*" -or $d -like "*$normNear*")
    })
    if ($labelMatches.Count -eq 0) { return $null }

    $bestHit = $null
    $bestTier = [int]::MaxValue
    $bestScore = [double]::MaxValue
    foreach ($hit in $Hits) {
        foreach ($lbl in $labelMatches) {
            $insideHit = ($lbl.x1 -ge $hit.x1 -and $lbl.x2 -le $hit.x2 -and $lbl.y1 -ge $hit.y1 -and $lbl.y2 -le $hit.y2)
            $hitInsideLbl = ($hit.x1 -ge $lbl.x1 -and $hit.x2 -le $lbl.x2 -and $hit.y1 -ge $lbl.y1 -and $hit.y2 -le $lbl.y2)
            $tier = if ($insideHit -or $hitInsideLbl) { 0 } else { 1 }
            $score = [Math]::Abs($hit.tapX - $lbl.tapX) + 4.0 * [Math]::Abs($hit.tapY - $lbl.tapY)
            if ($tier -lt $bestTier -or ($tier -eq $bestTier -and $score -lt $bestScore)) {
                $bestTier = $tier
                $bestScore = $score
                $bestHit = $hit
            }
        }
    }
    return $bestHit
}

function Test-AndroidUiNodeTappable {
    param($Node, [int]$MinExtentPx = 8)
    return (($Node.x2 - $Node.x1) -ge $MinExtentPx) -and (($Node.y2 - $Node.y1) -ge $MinExtentPx)
}

function Get-AndroidScreenLayoutSignature {
    param([AllowEmptyCollection()][object[]]$Nodes = @())
    $ids = @($Nodes | ForEach-Object { [string]$_.resId } | Where-Object { $_ } | Sort-Object -Unique)
    if ($ids.Count -eq 0) { return '' }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($ids -join '|'))
    $hash = [System.Security.Cryptography.SHA1]::HashData($bytes)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').Substring(0, 12).ToLowerInvariant()
}

function Get-AndroidScreenStateHash {
    <#
    .SYNOPSIS
        Computes a 16-char hash of window + visible nodes (id, text, desc, checked, selected, focused, bounds).
    #>
    param(
        [AllowEmptyString()][string]$Window = '',
        [AllowEmptyCollection()][object[]]$Nodes = @()
    )
    $parts = [System.Collections.Generic.List[string]]::new()
    $parts.Add("W:$Window")
    foreach ($n in $Nodes) {
        $parts.Add("$($n.resId)|$($n.text)|$($n.desc)|$($n.checked)|$($n.selected)|$($n.focused)|$($n.x1),$($n.y1),$($n.x2),$($n.y2)")
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($parts -join "`n"))
    $hash = [System.Security.Cryptography.SHA1]::HashData($bytes)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').Substring(0, 16).ToLowerInvariant()
}

function Resolve-AndroidDisplayRadius {
    param([int]$Width, [int]$Height, [int[]]$Radii, [bool]$IsRoundWatch)
    $shorter = [math]::Min($Width, $Height)
    $inscribed = [int][math]::Floor($shorter / 2)
    $reported = 0
    if ($null -ne $Radii -and $Radii.Count -ge 4) { $reported = ($Radii | Measure-Object -Maximum).Maximum }
    if ($reported -gt 0 -and $reported * 2 -le $shorter) {
        return [ordered]@{ radius = $reported; trusted = $true; reason = ''; source = 'dumpsys window displays (mRoundedCorners)' }
    }
    if ($reported * 2 -gt $shorter) {
        $note = "the device reports corner radius $reported on a ${Width}x${Height} display, where the widest arc that can exist is $inscribed"
        if ($IsRoundWatch) {
            return [ordered]@{ radius = $inscribed; trusted = $true; reason = $note; source = "impossible radius $reported rejected - square watch display, inscribed circle assumed" }
        }
        return [ordered]@{ radius = 0; trusted = $false; reason = $note; source = 'unusable rounded-corner data' }
    }
    if ($IsRoundWatch) {
        return [ordered]@{ radius = $inscribed; trusted = $true; reason = ''; source = 'watch characteristic + square display - assumed round' }
    }
    return [ordered]@{ radius = 0; trusted = $true; reason = ''; source = 'no rounded-corner data - treated as a plain rectangle' }
}

function Get-AndroidCornerOverflow {
    param([double]$Px, [double]$Py, $Shape)
    $r = [double]$Shape.radius
    if ($r -le 0) { return 0.0 }
    $w = [double]$Shape.width
    $h = [double]$Shape.height
    $quadrants = @(
        @{ cx = $r;      cy = $r;      left = $true;  top = $true  },
        @{ cx = $w - $r; cy = $r;      left = $false; top = $true  },
        @{ cx = $w - $r; cy = $h - $r; left = $false; top = $false },
        @{ cx = $r;      cy = $h - $r; left = $true;  top = $false }
    )
    $worst = 0.0
    foreach ($q in $quadrants) {
        $inX = if ($q.left) { $Px -lt $q.cx } else { $Px -gt $q.cx }
        $inY = if ($q.top)  { $Py -lt $q.cy } else { $Py -gt $q.cy }
        if (-not ($inX -and $inY)) { continue }
        $d = [math]::Sqrt([math]::Pow($Px - $q.cx, 2) + [math]::Pow($Py - $q.cy, 2))
        if ($d -gt $worst) { $worst = $d }
    }
    return $worst
}

function Get-AndroidBoxOverflow {
    param([double]$X1, [double]$Y1, [double]$X2, [double]$Y2, $Shape)
    $worst = 0.0
    foreach ($p in @(@($X1, $Y1), @($X2, $Y1), @($X1, $Y2), @($X2, $Y2))) {
        $d = Get-AndroidCornerOverflow $p[0] $p[1] $Shape
        if ($d -gt $worst) { $worst = $d }
    }
    return $worst
}

function Get-AndroidClipVerdict {
    param($Node, $Shape)
    $r = [double]$Shape.radius
    if ($r -le 0) { return $null }
    $worst = Get-AndroidBoxOverflow $Node.x1 $Node.y1 $Node.x2 $Node.y2 $Shape
    if ($worst -le $r) { return $null }
    if ($Node.x1 -le 0 -or $Node.y1 -le 0 -or $Node.x2 -ge $Shape.width -or $Node.y2 -ge $Shape.height) {
        return @{ kind = 'EDGE'; overflow = $worst }
    }
    $boxHeight = [double]($Node.y2 - $Node.y1)
    $midTop = ($Shape.height / 2.0) - ($boxHeight / 2.0)
    $scrolled = Get-AndroidBoxOverflow $Node.x1 $midTop $Node.x2 ($midTop + $boxHeight) $Shape
    if ($Node.scrollAncestor -and $scrolled -le $r) { return @{ kind = 'CLIPPED'; overflow = $worst } }
    return @{ kind = 'OFF-GLASS'; overflow = $worst }
}

function Get-AndroidFocusedWindowName {
    param([AllowEmptyString()][string]$DumpsysWindow = '')
    $m = [regex]::Match($DumpsysWindow, 'mCurrentFocus=Window\{\w+\s+u\d+\s+([^}\s]+)\}')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

function Test-AndroidSecureWindowFromDump {
    param([AllowEmptyString()][string]$DumpsysWindow = '')
    $focus = [regex]::Match($DumpsysWindow, 'mCurrentFocus=Window\{(\w+)')
    if (-not $focus.Success) { return $false }
    $focusHash = $focus.Groups[1].Value
    foreach ($block in ($DumpsysWindow -split '(?m)^\s*Window #\d+ ')) {
        if ($block -notlike "Window{$focusHash*") { continue }
        $flags = [regex]::Match($block, '(?m)^\s*fl=#?([0-9a-fA-F]{1,16})\s*$')
        if ($flags.Success) {
            return [bool]([Convert]::ToUInt64($flags.Groups[1].Value, 16) -band 0x2000)
        }
        return [bool]($block -match '(?m)^\s*fl=[^\r\n]*\bSECURE\b')
    }
    return $false
}

function Get-AndroidImeTouchRegion {
    param([AllowEmptyString()][string]$DumpsysWindow = '')
    $focusMatch = [regex]::Match($DumpsysWindow, 'mCurrentFocus=Window\{(\w+)\s+u\d+\s+([^}\s]+)\}')
    $focusHash = if ($focusMatch.Success) { $focusMatch.Groups[1].Value } else { '' }
    $focusName = if ($focusMatch.Success) { $focusMatch.Groups[2].Value } else { '' }
    $focusIdx = [int]::MaxValue
    $imeWindow = $null
    $blocks = [regex]::Matches($DumpsysWindow, '(?ms)^\s*Window #(\d+)\s+(Window\{(\w+)\s+u\d+\s+([^}\s]+)\}:?.*?)(?=^\s*Window #\d+\s+Window\{|\z)')
    foreach ($m in $blocks) {
        $winIdx = [int]$m.Groups[1].Value
        $body = $m.Groups[2].Value
        $hash = $m.Groups[3].Value
        $name = $m.Groups[4].Value
        if ($focusHash -and ($hash -eq $focusHash -or $name -eq $focusName)) {
            if ($winIdx -lt $focusIdx) { $focusIdx = $winIdx }
        }
        if ($name -eq 'InputMethod' -and $null -eq $imeWindow) {
            $imeWindow = [pscustomobject]@{ Index = $winIdx; Body = $body }
        }
    }
    if ($null -eq $imeWindow) { return [ordered]@{ visible = $false; package = ''; rects = @() } }
    $block = $imeWindow.Body
    $visible = [bool]($block -match '(?m)^\s*isVisible=true\s*$')
    $offScreen = [bool]($block -match '(?m)^\s*isOnScreen=false\s*$')
    $noSurface = [bool]($block -match '(?m)^\s*mHasSurface=false\s*$')
    if (-not $visible -or $offScreen -or $noSurface -or ($focusIdx -lt $imeWindow.Index)) {
        return [ordered]@{ visible = $false; package = ''; rects = @() }
    }
    $pkg = [regex]::Match($block, '(?m)\bpackage=(\S+)').Groups[1].Value
    $rects = @()
    $region = [regex]::Match($block, '(?m)^\s*touchable region=(.*?)\s*$')
    if ($region.Success) {
        foreach ($r in [regex]::Matches($region.Groups[1].Value, '\((-?\d+),(-?\d+),(-?\d+),(-?\d+)\)')) {
            $rects += ,([ordered]@{
                x1 = [int]$r.Groups[1].Value; y1 = [int]$r.Groups[2].Value
                x2 = [int]$r.Groups[3].Value; y2 = [int]$r.Groups[4].Value
            })
        }
    }
    return [ordered]@{ visible = $true; package = $pkg; rects = $rects }
}

function Test-AndroidPointUnderImeRegion {
    param([int]$X, [int]$Y, $Region)
    if (-not $Region.visible) { return $false }
    foreach ($r in $Region.rects) {
        if ($X -ge $r.x1 -and $X -lt $r.x2 -and $Y -ge $r.y1 -and $Y -lt $r.y2) { return $true }
    }
    return $false
}

function Get-AndroidFrameSkipReason {
    param(
        [Parameter(Mandatory)][string]$Path,
        [long]$SizeBytes = -1,
        [double]$NearBlackVarianceMax = 12,
        [double]$NearBlackLuminanceMax = 18
    )
    if ($SizeBytes -lt 0) {
        $item = Get-SzaFileDoFileInfo -Path $Path
        if ($null -eq $item) { return 'unreadable' }
        $SizeBytes = $item.SizeBytes
    }
    if ($SizeBytes -eq 0) { return 'zero-byte' }
    try { Add-Type -AssemblyName System.Drawing -ErrorAction Stop } catch { return $null }
    $bitmap = $null
    try {
        $bitmap = [System.Drawing.Bitmap]::FromFile($Path)
        if ($bitmap.Width -eq 0 -or $bitmap.Height -eq 0) { return 'unreadable' }
        $grid = 16
        $luminances = [System.Collections.Generic.List[double]]::new()
        for ($ix = 0; $ix -lt $grid; $ix++) {
            for ($iy = 0; $iy -lt $grid; $iy++) {
                $x = [int](($ix + 0.5) * $bitmap.Width / $grid)
                $y = [int](($iy + 0.5) * $bitmap.Height / $grid)
                $pixel = $bitmap.GetPixel([Math]::Min($x, $bitmap.Width - 1), [Math]::Min($y, $bitmap.Height - 1))
                $luminances.Add(0.299 * $pixel.R + 0.587 * $pixel.G + 0.114 * $pixel.B)
            }
        }
        $mean = ($luminances | Measure-Object -Average).Average
        $variance = ($luminances | ForEach-Object { [Math]::Pow($_ - $mean, 2) } | Measure-Object -Average).Average
        if ($variance -le $NearBlackVarianceMax -and $mean -le $NearBlackLuminanceMax) { return 'near-black' }
        return $null
    }
    catch {
        return 'unreadable'
    }
    finally {
        if ($bitmap) { $bitmap.Dispose() }
    }
}

function Get-AndroidSwipeCoordinates {
    <#
    .SYNOPSIS
        Computes (x1, y1, x2, y2) for directional swipes ('up', 'down', 'left', 'right') from display size.
    #>
    param(
        [Parameter(Mandatory)][ValidateSet('up', 'down', 'left', 'right')][string]$Direction,
        [int]$Width = 1080,
        [int]$Height = 2340
    )
    $cx = [int][math]::Round($Width * 0.5)
    $cy = [int][math]::Round($Height * 0.5)
    switch ($Direction) {
        'up'    { return [ordered]@{ x1 = $cx; y1 = [int][math]::Round($Height * 0.78); x2 = $cx; y2 = [int][math]::Round($Height * 0.22) } }
        'down'  { return [ordered]@{ x1 = $cx; y1 = [int][math]::Round($Height * 0.22); x2 = $cx; y2 = [int][math]::Round($Height * 0.78) } }
        'left'  { return [ordered]@{ x1 = [int][math]::Round($Width * 0.80); y1 = $cy; x2 = [int][math]::Round($Width * 0.20); y2 = $cy } }
        'right' { return [ordered]@{ x1 = [int][math]::Round($Width * 0.20); y1 = $cy; x2 = [int][math]::Round($Width * 0.80); y2 = $cy } }
    }
}

function Invoke-AndroidWithRotationLockKept {
    <#
    .SYNOPSIS
        Preserves user_rotation across UiAutomation calls when accelerometer_rotation is 0.
    #>
    param(
        [Parameter(Mandatory)][scriptblock]$AdbRunner,
        [Parameter(Mandatory)][scriptblock]$Body
    )
    $locked = $null
    $autoRot = "$(& $AdbRunner @('shell', 'settings', 'get', 'system', 'accelerometer_rotation'))".Trim()
    if ($autoRot -eq '0') {
        $current = "$(& $AdbRunner @('shell', 'settings', 'get', 'system', 'user_rotation'))".Trim()
        if ($current -match '^[0-3]$') { $locked = $current }
    }
    try {
        & $Body
    }
    finally {
        if ($null -ne $locked) {
            & $AdbRunner @('shell', 'settings', 'put', 'system', 'user_rotation', $locked) | Out-Null
        }
    }
}

function Get-AndroidCliPath {
    $override = $env:SZA_ANDROID_CLI
    if ($override -eq 'off') { return $null }
    if ($override) { return $(if (Test-SzaFileDoPath -Path $override -PathType Leaf) { $override } else { $null }) }
    return (Find-SzaFileDoProgram -Name 'android')
}

function Read-AndroidUiTreeViaCli {
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Id,
        [int]$TimeoutMs = 15000
    )
    # The android CLI talks to the local adb server, which does not know a remote emulator.
    if ((Test-SzaFunction Get-AndroidRemoteEmulator) -and $null -ne (Get-AndroidRemoteEmulator -Serial $Id)) { return $null }
    $cli = Get-AndroidCliPath
    if (-not $cli) { return $null }
    $out = Join-Path ([System.IO.Path]::GetTempPath()) ("sza_layout_$([guid]::NewGuid().ToString('N')).json")
    try {
        $psi = [System.Diagnostics.ProcessStartInfo]::new($cli)
        foreach ($arg in @('--no-metrics', 'layout', "--device=$Id", '--no-idle', '--full', "--output=$out")) {
            $psi.ArgumentList.Add($arg)
        }
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $null = $proc.StandardOutput.ReadToEndAsync()
        $null = $proc.StandardError.ReadToEndAsync()
        if (-not (Wait-SzaFileDoPid -ProcessId $proc.Id -Timeout "${TimeoutMs}ms")) {
            try { $proc.Kill($true) } catch { }
            return @{ ok = $false; xml = $null; idleRefusal = $true; cliBlocked = $true; raw = "android layout timed out after ${TimeoutMs}ms"; source = 'android-cli' }
        }
        [void]$proc.WaitForExit(100)
        if (-not (Test-SzaFileDoPath -Path $out -PathType Leaf)) { return $null }
        $xml = ConvertFrom-AndroidCliLayout -Json (Get-SzaFileDoText -Path $out)
        return @{ ok = $true; xml = $xml; idleRefusal = $false; cliBlocked = $false; raw = 'android layout --no-idle'; source = 'android-cli' }
    }
    catch {
        return $null
    }
    finally {
        Remove-SzaFileDoItem -Path $out -Permanent -NoUndo -IgnoreErrors
        # Best-effort cleanup: -NoThrow, so it never replaces the result of the read above.
        $null = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('-s', $Id, 'shell', 'am', 'force-stop', 'com.android.cli.interact.instrumentation') -TimeoutMs 10000 -NoThrow
    }
}

function Read-AndroidUiTreeOnce {
    <#
    .SYNOPSIS
        Captures the current screen hierarchy once, falling back to Android CLI or dumpsys activity top on -NoIdle.
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Id,
        [string]$RemotePath = '/sdcard/_sza_tree.xml',
        [switch]$NoIdle,
        [AllowEmptyString()][string]$Package = ''
    )
    if ($NoIdle) {
        $viaCli = Read-AndroidUiTreeViaCli -AdbPath $AdbPath -Id $Id
        if ($viaCli -and $viaCli.ok) { return $viaCli }
        $topRes = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Id -TimeoutMs 8000 -AdbArgs @('shell', 'dumpsys', 'activity', 'top')
        if ($topRes.Ok -and $topRes.Output) {
            $topXml = ConvertFrom-AndroidDumpsysTopHierarchy -Text $topRes.Output -Package $Package
            if ($topXml -match '<node\b') {
                return @{ ok = $true; xml = $topXml; idleRefusal = $false; cliBlocked = $false; raw = 'dumpsys activity top'; source = 'dumpsys-top' }
            }
        }
    }

    $ttyRes = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Id -TimeoutMs 15000 -IncludeStderr -AdbArgs @('exec-out', 'uiautomator', 'dump', '/dev/tty')
    if ($ttyRes.TimedOut) {
        $viaCli = Read-AndroidUiTreeViaCli -AdbPath $AdbPath -Id $Id
        if ($viaCli) { return $viaCli }
        return @{ ok = $false; xml = $null; idleRefusal = $false; cliBlocked = $true; raw = 'adb exec-out uiautomator dump timed out after 15000 ms'; source = 'uiautomator' }
    }
    if ($ttyRes.Output -match '(?s)(<\?xml.*?</hierarchy>)') {
        return @{ ok = $true; xml = $Matches[1]; idleRefusal = $false; cliBlocked = $false; raw = $ttyRes.Output; source = 'uiautomator' }
    }
    if ($ttyRes.Output -match 'could not get idle state') {
        $viaCli = Read-AndroidUiTreeViaCli -AdbPath $AdbPath -Id $Id
        if ($viaCli) { return $viaCli }
        return @{ ok = $false; xml = $null; idleRefusal = $true; cliBlocked = $false; raw = $ttyRes.Output; source = 'uiautomator' }
    }

    $null = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('-s', $Id, 'shell', 'rm', '-f', $RemotePath)
    $fileRes = Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Id -TimeoutMs 15000 -IncludeStderr -AdbArgs @('shell', 'uiautomator', 'dump', $RemotePath)
    if ($fileRes.TimedOut) {
        $viaCli = Read-AndroidUiTreeViaCli -AdbPath $AdbPath -Id $Id
        if ($viaCli) { return $viaCli }
        return @{ ok = $false; xml = $null; idleRefusal = $false; cliBlocked = $true; raw = 'adb shell uiautomator dump timed out after 15000 ms'; source = 'uiautomator' }
    }
    if ($fileRes.Output -match 'could not get idle state') {
        $viaCli = Read-AndroidUiTreeViaCli -AdbPath $AdbPath -Id $Id
        if ($viaCli) { return $viaCli }
        return @{ ok = $false; xml = $null; idleRefusal = $true; cliBlocked = $false; raw = $fileRes.Output; source = 'uiautomator' }
    }
    if ($fileRes.Output -match 'dumped to') {
        $tempLocal = [System.IO.Path]::GetTempFileName()
        try {
            $null = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('-s', $Id, 'pull', $RemotePath, $tempLocal)
            $null = Invoke-AndroidAdb -AdbPath $AdbPath -Arguments @('-s', $Id, 'shell', 'rm', '-f', $RemotePath)
            if (Test-SzaFileDoPath -Path $tempLocal -PathType Leaf) {
                $fileXml = Get-SzaFileDoText -Path $tempLocal -PreserveEol
                if ($fileXml) {
                    return @{ ok = $true; xml = $fileXml; idleRefusal = $false; cliBlocked = $false; raw = $fileRes.Output; source = 'uiautomator' }
                }
            }
        }
        finally {
            Remove-SzaFileDoItem -Path $tempLocal -Permanent -NoUndo -IgnoreErrors
        }
    }
    return @{ ok = $false; xml = $null; idleRefusal = $false; cliBlocked = $false; raw = $fileRes.Output; source = 'uiautomator' }
}

function Wait-AndroidScreenSettle {
    <#
    .SYNOPSIS
        Step-instead-of-pause wait: polls until screen state changes and two consecutive reads match, or uses -FixedPauseMs when non-zero.
    #>
    param(
        [Parameter(Mandatory)][string]$AdbPath,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Destination,
        [AllowEmptyString()][string]$BeforeStateHash = '',
        [int]$TimeoutMs = 3500,
        [int]$PollMs = 200,
        [int]$NoChangeGraceMs = 700,
        [int]$FixedPauseMs = 0,
        [switch]$NoIdle,
        [AllowEmptyString()][string]$Package = ''
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $adbRunner = { param([string[]]$a) Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Id -TimeoutMs 3000 -AdbArgs $a | ForEach-Object { $_.Output } }

    return (Invoke-AndroidWithRotationLockKept -AdbRunner $adbRunner -Body {
        if ($FixedPauseMs -gt 0) {
            Start-Sleep -Milliseconds $FixedPauseMs
            $read = Read-AndroidUiTreeOnce -AdbPath $AdbPath -Id $Id -NoIdle:$NoIdle -Package $Package
            $winDump = (Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Id -TimeoutMs 3000 -AdbArgs @('shell', 'dumpsys', 'window')).Output
            $win = Get-AndroidFocusedWindowName $winDump
            if (-not $read.ok) {
                return [ordered]@{ ok = $false; settled = $false; changed = $false; settleMs = [int]$sw.ElapsedMilliseconds; window = $win; xml = $null; nodes = @(); layout = ''; stateHash = ''; source = $read.source; idleRefusal = $read.idleRefusal; raw = $read.raw }
            }
            Set-SzaFileDoText -Path $Destination -Content ([string]$read.xml) -Replace
            $nodes = @(Get-AndroidUiNodes ([xml]$read.xml))
            $hash = Get-AndroidScreenStateHash -Window $win -Nodes $nodes
            return [ordered]@{
                ok          = $true
                settled     = $true
                changed     = ($BeforeStateHash -ne '' -and $hash -ne $BeforeStateHash)
                settleMs    = [int]$sw.ElapsedMilliseconds
                window      = $win
                xml         = $read.xml
                nodes       = $nodes
                layout      = (Get-AndroidScreenLayoutSignature $nodes)
                stateHash   = $hash
                source      = $read.source
                idleRefusal = $false
                raw         = $read.raw
            }
        }

        $prevHash = ''
        $lastRead = $null
        $lastNodes = @()
        $lastWin = ''
        $lastHash = ''
        $settled = $false
        $changed = $false
        $idleCount = 0

        while ($true) {
            $read = Read-AndroidUiTreeOnce -AdbPath $AdbPath -Id $Id -NoIdle:$NoIdle -Package $Package
            $winDump = (Invoke-AndroidAdbBounded -AdbPath $AdbPath -Id $Id -TimeoutMs 3000 -AdbArgs @('shell', 'dumpsys', 'window')).Output
            $win = Get-AndroidFocusedWindowName $winDump

            if ($read.ok) {
                $lastRead = $read
                $lastWin = $win
                try {
                    $lastNodes = @(Get-AndroidUiNodes ([xml]$read.xml))
                }
                catch {
                    $lastNodes = @()
                }
                $lastHash = Get-AndroidScreenStateHash -Window $win -Nodes $lastNodes
                $changed = ($BeforeStateHash -ne '' -and $lastHash -ne $BeforeStateHash)

                $sameAsPrev = ($prevHash -ne '' -and $lastHash -eq $prevHash)
                $graceMet = ($BeforeStateHash -eq '') -or $changed -or ($sw.ElapsedMilliseconds -ge $NoChangeGraceMs)
                if ($sameAsPrev -and $graceMet) {
                    $settled = $true
                    break
                }
                $prevHash = $lastHash
            }
            elseif ($read.idleRefusal) {
                $idleCount++
                $lastRead = $read
                $lastWin = $win
                if ($idleCount -ge 2) { break }
            }
            else {
                $lastRead = $read
                $lastWin = $win
                if ($read.cliBlocked) { break }
            }

            if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { break }
            Start-Sleep -Milliseconds $PollMs
        }

        if ($null -eq $lastRead -or -not $lastRead.ok) {
            return [ordered]@{
                ok          = $false
                settled     = $false
                changed     = $false
                settleMs    = [int]$sw.ElapsedMilliseconds
                window      = $lastWin
                xml         = $null
                nodes       = @()
                layout      = ''
                stateHash   = ''
                source      = if ($lastRead) { $lastRead.source } else { '' }
                idleRefusal = if ($lastRead) { [bool]$lastRead.idleRefusal } else { $false }
                raw         = if ($lastRead) { $lastRead.raw } else { 'no tree captured' }
            }
        }

        Set-SzaFileDoText -Path $Destination -Content ([string]$lastRead.xml) -Replace
        return [ordered]@{
            ok          = $true
            settled     = $settled
            changed     = $changed
            settleMs    = [int]$sw.ElapsedMilliseconds
            window      = $lastWin
            xml         = $lastRead.xml
            nodes       = $lastNodes
            layout      = (Get-AndroidScreenLayoutSignature $lastNodes)
            stateHash   = $lastHash
            source      = $lastRead.source
            idleRefusal = $false
            raw         = $lastRead.raw
        }
    })
}
