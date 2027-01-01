# Static check of a flow scheme published under <domain>/scheme/ of the contracts catalog
# (TASK-FLOW section 78; CANONR-1515 research/F03 section 5.3 step 1). Used by tools/check-contracts.ps1.

$script:SzaSchemeRequirementKinds = @('attr', 'note', 'note-token', 'link', 'owner-items', 'gate')
$script:SzaSchemeEffectKinds = @('mirror', 'stamp', 'file-home', 'ledger-home', 'queue-row', 'set-fields', 'clear-fields',
    'link-attr', 'backlink', 'backlink-check', 'reclassify', 'owner-item', 'marker', 'section', 'run',
    'release-dependents', 'project', 'event')
# Tokens a status position may carry that the engine resolves at run time.
$script:SzaSchemeDynamicStatus = @('@link.was', '@from-if-active', '@header', '@to')

# Returns one object per finding: @{ file; message }. An empty result means the folder passes.
function Test-SzaFlowScheme {
    param([Parameter(Mandatory)][string]$SchemeDir)

    $out = [System.Collections.Generic.List[object]]::new()
    $report = { param($file, $message) $out.Add([pscustomobject]@{ file = $file; message = $message }) }

    $read = {
        param($name, $format)
        $path = Join-Path $SchemeDir $name
        if (-not [IO.File]::Exists($path)) { & $report $name 'missing'; return $null }
        try { $doc = [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable }
        catch { & $report $name "not valid JSON: $($_.Exception.Message)"; return $null }
        if ($doc['format'] -ne $format) { & $report $name "format is '$($doc['format'])', expected '$format'"; return $null }
        if ($doc['schemaVersion'] -ne 1) { & $report $name "unknown schemaVersion '$($doc['schemaVersion'])'"; return $null }
        return $doc
    }
    $checkRegex = {
        param($file, $pattern)
        try { $null = [regex]::new([string]$pattern) }
        catch { & $report $file "pattern does not compile: $pattern" }
    }

    $fields = & $read 'fields.registry.json' 'sza-field-registry'
    $links = & $read 'links.registry.json' 'sza-link-registry'
    $gates = & $read 'gates.registry.json' 'sza-gate-registry'
    $fieldIds = @(if ($fields) { $fields['fields'] | ForEach-Object { $_['id'] } })
    $linkIds = @(if ($links) { $links['links'] | ForEach-Object { $_['id'] } })
    $gateIds = @(if ($gates) { $gates['gates'] | ForEach-Object { $_['id'] } })
    foreach ($set in @(@('fields.registry.json', $fieldIds), @('links.registry.json', $linkIds), @('gates.registry.json', $gateIds))) {
        foreach ($g in @($set[1] | Group-Object | Where-Object Count -GT 1)) { & $report $set[0] "duplicate id '$($g.Name)'" }
    }
    if ($links) {
        foreach ($link in $links['links']) {
            foreach ($p in @($link['patterns'] | Where-Object { $_ })) { & $checkRegex 'links.registry.json' $p }
        }
    }

    $schemes = @([IO.Directory]::GetFiles($SchemeDir, '*.scheme.json'))
    if ($schemes.Count -eq 0) { & $report '.' 'no *.scheme.json file' }
    foreach ($path in $schemes) {
        $file = [IO.Path]::GetFileName($path)
        $s = & $read $file 'sza-workflow-scheme'
        if (-not $s) { continue }

        if ("$($s['id']).scheme.json" -ne $file) { & $report $file "id '$($s['id'])' does not match the file name" }
        if ("$($s['version'])" -notmatch '^\d+\.\d+$') { & $report $file "version '$($s['version'])' is not MAJOR.MINOR" }
        else {
            $copy = Join-Path $SchemeDir "history/$($s['id'])@$($s['version']).json"
            if (-not [IO.File]::Exists($copy)) { & $report $file "no history copy for version $($s['version'])" }
            elseif ([IO.File]::ReadAllText($copy) -cne [IO.File]::ReadAllText($path)) {
                & $report $file "history copy of version $($s['version']) differs - a published version is never rewritten"
            }
        }

        $statuses = @($s['statuses'] | Where-Object { $_ } | ForEach-Object { $_['id'] })
        $categories = @($s['categories'])
        $sets = if ($s['sets']) { $s['sets'] } else { @{} }
        $actors = @(if ($s['actors']) { $s['actors'].Keys })
        $ownerItems = @(if ($s['ownerItems']) { $s['ownerItems'].Keys })

        foreach ($g in @($statuses | Group-Object | Where-Object Count -GT 1)) { & $report $file "duplicate status '$($g.Name)'" }
        foreach ($st in @($s['statuses'] | Where-Object { $_ })) {
            if ($st['category'] -notin $categories) { & $report $file "status '$($st['id'])' names unknown category '$($st['category'])'" }
        }
        foreach ($name in @($sets.Keys)) {
            foreach ($member in @($sets[$name])) {
                if ($member -cnotin $statuses) { & $report $file "set '$name' names unknown status '$member'" }
            }
        }
        foreach ($list in 'transitions', 'automatic', 'holds') {
            foreach ($g in @($s[$list] | Where-Object { $_ } | ForEach-Object { $_['id'] } | Group-Object | Where-Object Count -GT 1)) {
                & $report $file "duplicate $list id '$($g.Name)'"
            }
        }

        $status = {
            param($value, $where)
            foreach ($item in @($value)) {
                if ($null -eq $item) { continue }
                if ($item -is [System.Collections.IDictionary]) { & $status $item['to'] $where; continue }
                foreach ($part in ([string]$item -split ',')) {
                    $p = $part.Trim().TrimStart('!')
                    if ($p -eq '*' -or $p -cin $statuses -or $p -in $script:SzaSchemeDynamicStatus) { continue }
                    if ($p.StartsWith('@') -and $sets.Contains($p.Substring(1))) { continue }
                    & $report $file "$where names unknown status or set '$p'"
                }
            }
        }
        $field = {
            param($value, $where)
            foreach ($name in @($value)) {
                if ($name -and $name -cnotin $fieldIds) { & $report $file "$where names unknown field '$name'" }
            }
        }
        $actor = {
            param($value, $where)
            foreach ($name in @($value)) {
                if ($name -and $name -cnotin $actors) { & $report $file "$where names unknown actor '$name'" }
            }
        }
        $requirement = {
            param($items, $where)
            foreach ($q in @($items | Where-Object { $_ })) {
                $kind = $q['kind']
                if ($kind -cnotin $script:SzaSchemeRequirementKinds) { & $report $file "$where has unknown requirement kind '$kind'"; continue }
                if ($kind -eq 'gate' -and $q['gate'] -cnotin $gateIds) { & $report $file "$where names unknown gate '$($q['gate'])'" }
                if ($kind -eq 'attr') { & $field @($q['field'], $q['anyOf']).ForEach({ $_ }) $where }
                if ($kind -eq 'link' -and $q['type'] -cnotin $linkIds) { & $report $file "$where names unknown link type '$($q['type'])'" }
                foreach ($p in @($q['anyPattern'] | Where-Object { $_ })) { & $checkRegex $file $p }
            }
        }
        $effect = {
            param($items, $where)
            foreach ($e in @($items | Where-Object { $_ })) {
                $kind = $e['kind']
                if ($kind -cnotin $script:SzaSchemeEffectKinds) { & $report $file "$where has unknown effect kind '$kind'"; continue }
                if ($kind -in 'mirror', 'stamp') { & $field $e['field'] $where }
                if ($kind -in 'set-fields', 'clear-fields') { & $field $e['fields'] $where }
                if ($kind -eq 'link-attr' -and $e['type'] -cnotin $linkIds) { & $report $file "$where names unknown link type '$($e['type'])'" }
                if ($kind -eq 'run' -and $e['gate'] -cnotin $gateIds) { & $report $file "$where names unknown gate '$($e['gate'])'" }
                if ($kind -eq 'owner-item' -and $e['item'] -and $e['item'] -cnotin $ownerItems) { & $report $file "$where names unknown owner item '$($e['item'])'" }
            }
        }

        foreach ($row in @($s['initial'] | Where-Object { $_ })) {
            $where = "initial '$($row['status'])'"
            & $status $row['status'] $where
            & $status $row['fallback'] $where
            & $actor $row['actors'] $where
            & $requirement $row['requires'] $where
            & $effect $row['effects'] $where
        }
        $transitionIds = @($s['transitions'] | Where-Object { $_ } | ForEach-Object { $_['id'] })
        foreach ($t in @($s['transitions'] | Where-Object { $_ })) {
            $where = "transition '$($t['id'])'"
            & $status $t['from'] $where
            & $status $t['to'] $where
            & $actor $t['actors'] $where
            foreach ($key in 'requires', 'advice', 'reaffirm') { & $requirement $t[$key] $where }
            & $effect $t['effects'] $where
            if ($t['when']) {
                & $field $t['when']['field'] $where
                if ($t['when']['ownerItem'] -and $t['when']['ownerItem'] -cnotin $ownerItems) { & $report $file "$where names unknown owner item '$($t['when']['ownerItem'])'" }
            }
            if ($t['includes'] -and $t['includes'] -cnotin $transitionIds) { & $report $file "$where includes unknown rule '$($t['includes'])'" }
        }
        if ($s['always']) { & $effect $s['always']['effects'] 'always' }
        foreach ($a in @($s['automatic'] | Where-Object { $_ })) {
            $where = "automatic '$($a['id'])'"
            & $status $a['from'] $where
            & $status $a['to'] $where
            & $status $a['onRefusal'] $where
            & $actor $a['actor'] $where
            & $effect $a['effects'] $where
        }
        foreach ($h in @($s['holds'] | Where-Object { $_ -and $_['when'] })) {
            $where = "hold '$($h['id'])'"
            & $status $h['when']['status'] $where
            & $field $h['when']['field'] $where
        }
        if ($s['release']) {
            if ($s['release']['blockerStatus']) { & $status @($s['release']['blockerStatus'].Keys) 'release' }
            if ($s['release']['waitUntil']) {
                foreach ($w in @($s['release']['waitUntil'].Values)) { & $status $w['exclude'] 'release' }
            }
        }
    }
    return $out.ToArray()
}
