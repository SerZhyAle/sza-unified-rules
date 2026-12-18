<#
.SYNOPSIS
    The record shapes of a document registry, told apart in one place for query.ps1 and validate.ps1.

.DESCRIPTION
    One row of a registry is one of:
      id     - carries `id`: id, title, category, audience, paths, product_areas, update_triggers and the rest of
               that shape. A row that carries `path` as well is still this shape.
      path   - no `id`, carries `path` or `file`: the fields DOC-INTERNAL-QUALITY rule 1 lists - topic, area,
               `triggers` or `update_triggers`, and role (`source` or `render`).
      policy - nothing but `ignore` or `root`, with a `reason`: a statement about the corpus, not a record.
      other  - anything else. validate.ps1 judges it by the id rules, which name every field it lacks.

    The contract fixes what a record says, not the names of its fields, so both names of a field are read.
#>

function Get-SzaRegistryShape {
    param([object] $Record)
    if ($Record -isnot [pscustomobject]) { return 'other' }
    $names = @($Record.PSObject.Properties.Name)
    if ($names -contains 'id') { return 'id' }
    if ($names -contains 'path' -or $names -contains 'file') { return 'path' }
    if (($names -contains 'ignore' -or $names -contains 'root') -and
        @($names | Where-Object { $_ -notin 'ignore', 'root', 'reason' }).Count -eq 0) { return 'policy' }
    return 'other'
}

function Get-SzaRegistryLocation {
    # The file (or glob) a path-shaped record is about.
    param([object] $Record)
    if ($Record.PSObject.Properties['path']) { return $Record.path }
    return $Record.file
}

function Get-SzaRegistryTriggers {
    # The update triggers of a path-shaped record; callers wrap the call in @().
    param([object] $Record)
    $property = $Record.PSObject.Properties['update_triggers']
    if (-not $property) { $property = $Record.PSObject.Properties['triggers'] }
    if (-not $property) { return @() }
    return @($property.Value | Where-Object { $_ -is [string] -and $_.Trim() })
}
