# The status tools' call into block-links.ps1 (TASK-FLOW rule 69), after the write has landed.
#
# Dot-sourced by update.ps1, bulk-update.ps1, close.ps1 and archive.ps1 after _lib.ps1; defines one function and
# sets nothing. It runs AFTER Exit-CatalogLock, because a release moves the waiting ticket through update.ps1 in a
# child process, and that child needs the catalog lock of its own repository - which may be this one.
#
# Best effort by contract: the move that triggered it has already landed and is never undone, so every failure is
# printed and swallowed, and the caller's exit code is never changed. A child process is started only when there is
# work: on entry into BlockByOtherTask, or on a status move of a ticket whose spec carries an open `- Blocks:` line.
# SZA_BLOCK_LINKS=0 switches the call off.
# CANONR-1192: in async mode the same operations go into the dirty spool for the flusher instead of running here.
# The dependency-cycle refusal (block-links.ps1 -Entry) is not part of this hook and stays synchronous.

if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Get-SzaPendingBlockLinks {
    param(
        [Parameter(Mandatory)][string] $Id,
        [string] $OldStatus,
        [Parameter(Mandatory)][string] $NewStatus,
        [switch] $NoteChanged,
        [string] $FileRef = '',
        [AllowNull()][string] $SpecText = $null
    )
    $pending = [System.Collections.Generic.List[object]]::new()
    if ($env:SZA_BLOCK_LINKS -eq '0') { return @() }
    $moved = ($OldStatus -cne $NewStatus)
    if ($NewStatus -ceq 'BlockByOtherTask' -and ($moved -or $NoteChanged)) {
        $pending.Add(@{ id = $Id; op = 'link'; oldStatus = $OldStatus; newStatus = $NewStatus; noteChanged = [bool]$NoteChanged })
    }
    if ($moved) {
        $text = $SpecText
        if ($null -eq $text) {
            $pathRef = $FileRef
            if ([string]::IsNullOrWhiteSpace($pathRef)) {
                $rec = Find-Record -Id $Id
                if ($null -eq $rec) { return $pending.ToArray() }
                $fileProp = $rec.PSObject.Properties['file']
                if ($null -eq $fileProp -or -not $fileProp.Value) { return $pending.ToArray() }
                $pathRef = [string]$fileProp.Value
            }
            $path = Resolve-SpecPath -PathRef $pathRef
            $stored = Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $path)
            if ($null -ne $stored) {
                $text = [string]$stored.Text
            } else {
                if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf)) { return $pending.ToArray() }
                $text = Get-SzaFileDoText -Path $path
            }
        }
        # Cheap pre-check: an open line is a `- Blocks:` line without `released:` under the section heading.
        if ($text -match '(?m)^##[ \t]+Blocked tickets[ \t]*\r?$' -and
            $text -match '(?m)^[ \t]*-[ \t]+Blocks:(?![^\r\n]*\|[ \t]*released:)') {
            $pending.Add(@{ id = $Id; op = 'release'; oldStatus = $OldStatus; newStatus = $NewStatus; noteChanged = [bool]$NoteChanged })
        }
    }
    return $pending.ToArray()
}

function Invoke-BlockLinksHook {
    param(
        [Parameter(Mandatory)][string] $Id,
        [string] $OldStatus,
        [Parameter(Mandatory)][string] $NewStatus,
        [switch] $NoteChanged,
        [string] $FileRef = '',
        [AllowNull()][string] $SpecText = $null
    )
    if ($env:SZA_BLOCK_LINKS -eq '0') { return }
    $hookWatch = [Diagnostics.Stopwatch]::StartNew()
    # -Sync must reach the children too, or an inherited SZA_SYNC_MODE=async defers their writes.
    $savedMode = $env:SZA_SYNC_MODE
    try {
        $handledVar = Get-Variable -Name DeferredBlockLinksHandled -Scope Script -ErrorAction Ignore
        if ($null -ne $handledVar -and [bool]$handledVar.Value) {
            $script:DeferredBlockLinksHandled = $false
            return
        }
        $pending = @(Get-SzaPendingBlockLinks -Id $Id -OldStatus $OldStatus -NewStatus $NewStatus -NoteChanged:$NoteChanged -FileRef $FileRef -SpecText $SpecText)
        if ($pending.Count -eq 0) { return }
        if (Test-SzaWriteAsync) {
            if (Add-SzaDeferredWork -BlockLinks $pending) { return }
        } else {
            $env:SZA_SYNC_MODE = 'sync'
        }
        $tool = Join-Path $PSScriptRoot 'block-links.ps1'
        if (-not [IO.File]::Exists($tool)) { return } # native-guard: own harness sibling script check
        $exe = [Environment]::ProcessPath
        if (-not $exe) { $exe = 'pwsh' }
        foreach ($link in $pending) {
            if ($link.op -ceq 'link') {
                $argv = @('-NoProfile', '-File', $tool, '-Link', '-Id', $Id)
                if ($OldStatus -and $OldStatus -notlike 'Block*' -and $OldStatus -cne 'Archived') { $argv += @('-Was', $OldStatus) }
                & $exe @argv | ForEach-Object { Write-Host $_ }
            } elseif ($link.op -ceq 'release') {
                & $exe -NoProfile -File $tool -Release -Id $Id | ForEach-Object { Write-Host $_ }
            }
        }
    }
    catch {
        Write-Host ("block-links: skipped after {0}: {1}" -f $Id, $_.Exception.Message) -ForegroundColor Yellow
    }
    finally {
        $env:SZA_SYNC_MODE = $savedMode
        Add-SzaPhaseSince 'blockLinks' $hookWatch
    }
}
