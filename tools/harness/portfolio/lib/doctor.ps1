# Repository health checks (`pq doctor`) with bounded parallel validate.ps1 children and per-repo streaming output.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
function Get-PqRepoSpecHomeFindings {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)]$Snapshot
    )
    $closedFiles = [Collections.Generic.List[string]]::new()
    $closedFolders = [Collections.Generic.List[string]]::new()
    $missingRows = [Collections.Generic.List[string]]::new()
    $relinkableRows = [Collections.Generic.List[string]]::new()
    $archivedMissingRows = [Collections.Generic.List[string]]::new()
    $relinkableCount = 0

    $paths = Get-PqRepoPaths -RepoPath $RepoPath
    $specsDir = [IO.Path]::GetFullPath([string]$paths.SpecsDir).TrimEnd('\', '/')
    $archiveDir = [IO.Path]::GetFullPath([string]$paths.SpecArchiveDir).TrimEnd('\', '/')
    $distinctHomes = ($specsDir -ine $archiveDir)
    $sep = [IO.Path]::DirectorySeparatorChar

    $formerById = @{}
    if ($null -ne $Snapshot.PSObject.Properties['aliases'] -and $Snapshot.aliases -is [Collections.IDictionary]) {
        foreach ($oldId in $Snapshot.aliases.Keys) {
            $canonId = [string]$Snapshot.aliases[$oldId]
            if (-not $formerById.ContainsKey($canonId)) {
                $formerById[$canonId] = [Collections.Generic.List[string]]::new()
            }
            $formerById[$canonId].Add([string]$oldId)
        }
    }

    $specsSubDirs = @()
    if ($distinctHomes -and [IO.Directory]::Exists($specsDir)) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        $specsSubDirs = @(foreach ($dp in @(Get-SzaFileDoChildDirectories -Path $specsDir -IncludeHidden)) {
            $d = [IO.DirectoryInfo]::new($dp)
            $dNorm = $d.FullName.TrimEnd('\', '/')
            if ($dNorm -ieq $archiveDir) { continue }
            if ($archiveDir.StartsWith($dNorm + $sep, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $d
        })
    }

    $seenFolders = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $closedHomeStatuses = @('Implemented', 'Verified', 'BlockNeedUserTest', 'Archived')

    foreach ($t in $Snapshot.tickets.Values) {
        $id = [string]$t.id
        $st = [string]$t.status
        $isClosedHome = ($closedHomeStatuses -contains $st)
        $fileRel = if ($null -ne $t.file) { [string]$t.file } else { '' }
        $fileAbs = ''
        if (-not [string]::IsNullOrWhiteSpace($fileRel)) {
            $fileAbs = if ([IO.Path]::IsPathRooted($fileRel)) {
                [IO.Path]::GetFullPath($fileRel)
            } else {
                [IO.Path]::GetFullPath((Join-Path $RepoPath ($fileRel -replace '/', '\')))
            }
            $fileExists = [IO.File]::Exists($fileAbs) # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            if (-not $fileExists) {
                $leaf = [IO.Path]::GetFileName($fileAbs)
                $relinkable = $false
                if ($distinctHomes -and $leaf) {
                    $parent = ([IO.Path]::GetDirectoryName($fileAbs)).TrimEnd('\', '/')
                    $otherDir = if ($parent -ieq $specsDir) { $archiveDir } elseif ($parent -ieq $archiveDir) { $specsDir } else { '' }
                    if ($otherDir -and [IO.File]::Exists((Join-Path $otherDir $leaf))) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
                        $relinkable = $true
                        $relinkableCount++
                    }
                }
                $entry = "{0} [{1}]{2}" -f $id, $st, $(if ($relinkable) { ' (relinkable)' } else { '' })
                if ($relinkable) {
                    $relinkableRows.Add($entry)
                }
                elseif ($st -ceq 'Archived') {
                    # CANONR-0583: non-relinkable Archived rows have no heal; report as NOTE instead of WARN.
                    $archivedMissingRows.Add($entry)
                }
                else {
                    $missingRows.Add($entry)
                }
            }
            elseif ($isClosedHome -and $distinctHomes) {
                $parent = ([IO.Path]::GetDirectoryName($fileAbs)).TrimEnd('\', '/')
                if ($parent -ieq $specsDir) {
                    $closedFiles.Add("$id [$st]")
                }
            }
        }

        if ($isClosedHome -and $distinctHomes -and $specsSubDirs.Count -gt 0) {
            $stem = if ($fileAbs -and $fileAbs.EndsWith('.md', [StringComparison]::OrdinalIgnoreCase)) { [IO.Path]::GetFileNameWithoutExtension($fileAbs) } else { '' }
            $slug = if ($null -ne $t.PSObject.Properties['name'] -and $null -ne $t.name) { [string]$t.name } else { '' }
            $idSlug = if ($slug) { "${id}_${slug}" } else { '' }
            $formerIdPatterns = [Collections.Generic.List[string]]::new()
            if ($formerById.ContainsKey($id)) {
                foreach ($fid in $formerById[$id]) {
                    $formerIdPatterns.Add('^' + [regex]::Escape($fid) + '(?:$|[_ -])')
                }
            }
            $currentSlugFallbackPattern = '^' + [regex]::Escape($id) + '[_ -]'
            $legacyNumPattern = ''
            if ($slug -and $id -match '(\d+)$') {
                $legacyNumPattern = '^0*' + [string]([int]$Matches[1]) + '[_ -]' + [regex]::Escape($slug) + '$'
            }

            $hasExactPrimary = $false
            foreach ($sub in $specsSubDirs) {
                $sn = $sub.Name
                if (($stem -and $sn -ieq $stem) -or ($idSlug -and $sn -ieq $idSlug)) {
                    $hasExactPrimary = $true
                    break
                }
            }

            foreach ($sub in $specsSubDirs) {
                if ($seenFolders.Contains($sub.FullName)) { continue }
                $subName = $sub.Name
                $matched = $false
                if ($stem -and $subName -ieq $stem) { $matched = $true }
                elseif ($idSlug -and $subName -ieq $idSlug) { $matched = $true }
                elseif ($subName -ieq $id) { $matched = $true }
                else {
                    foreach ($rx in $formerIdPatterns) {
                        if ($subName -imatch $rx) { $matched = $true; break }
                    }
                    if (-not $matched -and $legacyNumPattern -and $subName -imatch $legacyNumPattern) {
                        $matched = $true
                    }
                    if (-not $matched -and -not $hasExactPrimary -and $subName -imatch $currentSlugFallbackPattern) {
                        $matched = $true
                    }
                }
                if ($matched) {
                    [void]$seenFolders.Add($sub.FullName)
                    $closedFolders.Add($subName)
                }
            }
        }
    }

    return [pscustomobject]@{
        closedFiles         = @($closedFiles)
        closedFolders       = @($closedFolders)
        missingRows         = @($missingRows)
        relinkableRows      = @($relinkableRows)
        archivedMissingRows = @($archivedMissingRows)
        relinkableCount     = $relinkableCount
    }
}

function Test-PqDoctorRepo($Repo, $Out, $CanonInfo, $Trust, $ValidateResult = $null) {
    $k = [string]$Repo.key
    $p = [string]$Repo.path
    $add = { param($v, $check, $detail) $Out.Add("$v $k $check - $detail") }
    if (-not [IO.Directory]::Exists($p)) { & $add 'FAIL' 'path' "$p does not exist"; return } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    & $add 'PASS' 'path' $p
    # stamp: the checks of check-compliance.ps1 that need no canon digest.
    $stampFile = Join-Path $p '.sza-canon.json'
    if (-not [IO.File]::Exists($stampFile)) { & $add 'FAIL' 'stamp' 'no .sza-canon.json' } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    else {
        $stamp = $null
        try { $stamp = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $stampFile) -DateKind String } catch { }
        if (-not (Test-PqObjectValue $stamp)) { & $add 'FAIL' 'stamp' '.sza-canon.json does not parse as an object' }
        else {
            $missing = @(foreach ($n in @('canon', 'overlay', 'ledgerShape')) { if (-not (Test-PqHasKey $stamp $n)) { $n } })
            $canon = Get-PqValue $stamp 'canon'
            if (Test-PqObjectValue $canon) {
                $missing += @(foreach ($n in @('version', 'coreDigest', 'model')) { if (-not (Test-PqHasKey $canon $n) -or [string]::IsNullOrWhiteSpace([string]$canon.$n)) { "canon.$n" } })
            }
            $carrier = $null
            try { Assert-SzaSchemaCarrier $stamp 'schemaVersion' 'REPO-STAMP' } catch { $carrier = $_.Exception.Message }
            if ($missing.Count -gt 0) { & $add 'FAIL' 'stamp' "missing $($missing -join ', ')" }
            elseif ($carrier) { & $add 'FAIL' 'stamp' $carrier }
            else {
                # S0044: the digest compare check-compliance.ps1 makes, against the canon this harness ships in. A
                # digest that could not be compared is a WARN, never a PASS: no evidence is not freshness.
                $fresh = Get-PqStampFreshness -Stamp $stamp -Canon $CanonInfo
                if ($fresh.state -ceq 'current') { & $add 'PASS' 'stamp' $fresh.detail }
                elseif ($fresh.state -ceq 'stale') { & $add 'WARN' 'stamp' $fresh.detail }
                else { & $add 'WARN' 'stamp' "canon $($canon.version), $($fresh.detail)" }
            }
        }
    }
    # profile: R37, ready needs a profile. Read with ConvertFrom-Json, never through _profile.ps1 (one project per process).
    $profileFile = Join-Path $p '.sza-profile.json'
    if (-not [IO.File]::Exists($profileFile)) { & $add 'FAIL' 'profile' 'no .sza-profile.json' } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    else {
        $prof = $null
        try { $prof = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $profileFile) -DateKind String } catch { }
        if (-not (Test-PqObjectValue $prof)) { & $add 'FAIL' 'profile' '.sza-profile.json does not parse as an object' }
        else {
            $carrier = $null
            try { Assert-SzaSchemaCarrier $prof 'version' 'HARNESS-PROFILE' } catch { $carrier = $_.Exception.Message }
            if ($carrier) { & $add 'FAIL' 'profile' $carrier } else { & $add 'PASS' 'profile' "version $(Get-PqValue $prof 'version' '1.0')" }
            # CANONR-0688, HARNESS-PROFILE rule 22: compiled sources need the command or a written reason.
            . (Join-Path $PSScriptRoot '..\..\..\lib\compiled-sources.ps1')
            if (-not (Test-SzaCompileCheckDeclared $prof) -and [IO.Directory]::Exists((Join-Path $p '.git'))) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
                $compiled = Get-SzaCompiledSource -Files @(& git -c core.quotepath=false -C $p ls-files 2>$null)
                if ($compiled) { & $add 'WARN' 'compile-check' "compiled sources (e.g. $compiled) but no commands.compileCheck and no commands.compileCheckSkipReason" }
            }
        }
    }
    $harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
    $v = if ($null -ne $ValidateResult) { $ValidateResult } else { Invoke-PqRepoChild -RepoPath $p -Script (Join-Path $harness 'spec_catalog\validate.ps1') -Arguments @() -TimeoutSeconds 300 }
    if ($v.timedOut) { & $add 'FAIL' 'ledger' 'validate.ps1 timed out' }
    elseif ($v.code -ne 0) {
        $last = @(([string]$v.stdout + [string]$v.stderr) -split '\r?\n' | Where-Object { $_ -match 'FAIL' } | Select-Object -First 1)
        & $add 'FAIL' 'ledger' "validate.ps1 exit $($v.code)$(if ($last.Count) { ': ' + $last[0].Trim() })"
    }
    else { & $add 'PASS' 'ledger' 'validate.ps1 exit 0' }
    # S0041: which workable tickets declare no level the runner recognises - the population that
    # launches the default model (sonnet) until a pass writes their `**Complexity:**` line. Workable =
    # open and not blocked: a Verified, Archived or Block* status never reaches a routing decision, and
    # a ticket whose line the reader accepts is already routed by it. Read-only - the snapshot reads the
    # ledger, the archive and each spec header, and writes nothing. A ledger that does not read whole is
    # skipped here: validate.ps1 above already failed it, and two reports of one defect is how a check
    # gets ignored. The capture default is a recognised level (rule 51), so it is counted beside the
    # list, never folded into it.
    try {
        $snap = Get-PqLedgerSnapshot -RepoPath $p
        if ($snap.complete) {
            $workable = 0
            $capture = 0
            $missing = [Collections.Generic.List[string]]::new()
            if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
                Add-SzaFileDoTextCache -Path @(foreach ($t in $snap.tickets.Values) {
                        $st = [string]$t.status
                        if ($t.file -and @('Verified', 'Archived') -notcontains $st -and -not $st.StartsWith('Block')) {
                            try { Resolve-PqRepoPathValue $snap.root ([string]$t.file) } catch { }
                        }
                    })
            }
            foreach ($id in @($snap.tickets.Keys)) {
                $st = [string]$snap.tickets[$id].status
                if (@('Verified', 'Archived') -contains $st -or $st.StartsWith('Block')) { continue }
                $workable++
                $li = Get-PqTicketLevelInfo -RepoPath $p -TicketId ([string]$id) -Snapshot $snap
                if ($li.captureDefault) { $capture++; continue }
                if ($li.level) { continue }
                $missing.Add(('{0} ({1})' -f $id, $li.why))
            }
            $capPart = ''
            if ($capture -gt 0) { $capPart = "; $capture at the capture default" }
            if ($missing.Count -gt 0) {
                $shown = @($missing | Sort-Object) -join ', '
                & $add 'WARN' 'complexity' "no recognised level: $shown$capPart - $($missing.Count) of $workable workable"
            }
            else { & $add 'PASS' 'complexity' "$workable workable, all declared$capPart" }

            # CANONR-0430: warn when existing BlockExternal tickets wait on an owner click/sign-in/DO instead of BlockQuestions.
            if (-not (Test-SzaFunction Get-BlockExternalOwnerAction)) {
                $ownerHelper = Join-Path $harness 'spec_catalog\_block-external-owner.ps1'
                if ([IO.File]::Exists($ownerHelper)) { . $ownerHelper } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            }
            if ((Test-SzaFunction Get-BlockExternalOwnerAction)) {
                $misplacedExt = [Collections.Generic.List[string]]::new()
                foreach ($id in @($snap.tickets.Keys)) {
                    if ([string]$snap.tickets[$id].status -cne 'BlockExternal') { continue }
                    $extNote = if ($snap.statusNotes.ContainsKey($id)) { [string]$snap.statusNotes[$id] } else { '' }
                    $hit = Get-BlockExternalOwnerAction -Note $extNote
                    if ($null -ne $hit) { $misplacedExt.Add("$id ($($hit.signal))") }
                }
                if ($misplacedExt.Count -gt 0) {
                    $extShown = @($misplacedExt | Sort-Object) -join ', '
                    & $add 'WARN' 'block-external' "owner action parked in BlockExternal (move to BlockQuestions with DO:): $extShown"
                }
            }

            # CANONR-1403: warn when a BlockQuestions ticket waits on a damaged-file DO whose
            # named files already appear whole on disk. Read-only: the re-check
            # (spec_catalog/check-damaged-file-blocks.ps1) clears it, nothing here writes.
            if (-not (Test-SzaFunction Test-DamagedFileDoAction)) {
                $damagedHelper = Join-Path $harness 'spec_catalog\_damaged-file-blocks.ps1'
                if ([IO.File]::Exists($damagedHelper)) { . $damagedHelper } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            }
            if (-not (Test-SzaFunction Get-OpenQuizItemSources)) {
                $quizHelper = Join-Path $harness 'spec_catalog\_quiz-questions.ps1'
                if ([IO.File]::Exists($quizHelper)) { . $quizHelper } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            }
            if ((Test-SzaFunction Test-DamagedFileDoAction) -and (Test-SzaFunction Get-OpenQuizItemSources)) {
                $wholeDamaged = [Collections.Generic.List[string]]::new()
                foreach ($id in @($snap.tickets.Keys)) {
                    $dRec = $snap.tickets[$id]
                    if ([string]$dRec.status -cne 'BlockQuestions') { continue }
                    $dNote = if ($snap.statusNotes.ContainsKey($id)) { [string]$snap.statusNotes[$id] } else { '' }
                    $dLines = @()
                    $dFileRef = [string](Get-PqValue $dRec 'file' '')
                    if ($dFileRef) {
                        $dSpec = try { Resolve-PqRepoPathValue $snap.root $dFileRef } catch { '' }
                        if ($dSpec -and [IO.File]::Exists($dSpec)) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
                            try { $dLines = @(Get-SzaFileDoTextLines -Path $dSpec) } catch { $dLines = @() }
                        }
                    }
                    $dSrc = Get-OpenQuizItemSources -Note $dNote -Updated ([string](Get-PqValue $dRec 'updated' '')) -Lines $dLines -IncludeCurrentBlock
                    $dActions = @($dSrc.noteActions + $dSrc.ownerActions + $dSrc.blockActions | Where-Object { Test-DamagedFileDoAction $_ } | Select-Object -Unique)
                    if ($dActions.Count -eq 0) { continue }
                    $dPaths = @(Get-DamagedFileDoPaths -RepoRoot $p -Texts $dActions)
                    $dNeedsCompile = $false
                    foreach ($dAction in $dActions) {
                        if (!@(Get-DamagedFileDoPaths -RepoRoot $p -Texts $dAction).Count) { $dNeedsCompile = $true }
                    }
                    $dDisk = Test-DamagedFileDiskState -RepoRoot $p -Paths $dPaths -CompileCommand '' -NoCompile -RequireCompile:$dNeedsCompile
                    if ($dDisk.state -eq 'whole') { $wholeDamaged.Add("$id ($($dDisk.evidence))") }
                }
                if ($wholeDamaged.Count -gt 0) {
                    $wholeShown = @($wholeDamaged | Sort-Object) -join ', '
                    & $add 'WARN' 'damaged-file-do' "damaged-file DO: whole on disk: $wholeShown - clear with spec_catalog/check-damaged-file-blocks.ps1"
                }
            }

            # CANONR-0451 / CANONR-0583: read-only report of closed files/folders still in specsDir and rows with missing files.
            # Name reconcile-spec-homes.ps1 -Apply only for findings it can heal; non-relinkable Archived rows are NOTE.
            try {
                $homeFindings = Get-PqRepoSpecHomeFindings -RepoPath $p -Snapshot $snap
                $healParts = [Collections.Generic.List[string]]::new()
                $fmtSample = {
                    param([string[]]$Items, [string]$Label)
                    if (@($Items).Count -eq 0) { return $null }
                    $shown = @($Items | Sort-Object | Select-Object -First 5) -join ', '
                    $more = if (@($Items).Count -gt 5) { " (+$(@($Items).Count - 5) more)" } else { '' }
                    return ("{0} {1}: {2}{3}" -f @($Items).Count, $Label, $shown, $more)
                }
                foreach ($pair in @(
                    @($homeFindings.closedFiles, 'closed file(s) in specsDir'),
                    @($homeFindings.closedFolders, 'closed folder(s) in specsDir'),
                    @($homeFindings.relinkableRows, 'missing file row(s)')
                )) {
                    $formatted = & $fmtSample $pair[0] $pair[1]
                    if ($formatted) { $healParts.Add($formatted) }
                }
                if ($healParts.Count -gt 0) {
                    & $add 'WARN' 'spec-homes' (($healParts -join '; ') + ' - heal with spec_catalog/reconcile-spec-homes.ps1 -Apply')
                }
                $unhealable = & $fmtSample $homeFindings.missingRows 'missing file row(s)'
                if ($unhealable) {
                    & $add 'WARN' 'spec-homes' $unhealable
                }
                $archivedNote = & $fmtSample $homeFindings.archivedMissingRows 'archived missing file row(s)'
                if ($archivedNote) {
                    & $add 'NOTE' 'spec-homes' $archivedNote
                }
            }
            catch { & $add 'WARN' 'spec-homes' "spec homes unreadable - $($_.Exception.Message)" }
        }
    }
    catch { & $add 'WARN' 'complexity' "ledger unreadable - $($_.Exception.Message)" }
    # CANONR-0514: a project agent definition that names no model, or `model: inherit`, runs on whatever tier the
    # main session has (AI_USAGE.md section 3: route a subagent to a tier deliberately). Read-only frontmatter scan.
    try {
        $agentsDir = Join-Path $p '.claude\agents'
        if ([IO.Directory]::Exists($agentsDir)) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            $unpinned = [Collections.Generic.List[string]]::new()
            foreach ($af in @(Get-SzaFileDoChildFiles -Path $agentsDir -Filter '*.md')) {
                $txt = Get-SzaFileDoText -Path $af.FullName
                $fm = [regex]::Match($txt, '(?s)\A\uFEFF?---\r?\n(.*?)\r?\n---')
                if (-not $fm.Success) { continue }
                $mm = [regex]::Match($fm.Groups[1].Value, '(?m)^model:\s*(\S+)')
                if (-not $mm.Success) { $unpinned.Add("$($af.BaseName) (no model:)") }
                elseif ($mm.Groups[1].Value -ceq 'inherit') { $unpinned.Add("$($af.BaseName) (inherit)") }
            }
            if ($unpinned.Count -gt 0) {
                & $add 'WARN' 'agent-model' "agent definition(s) not pinned to a tier: $(@($unpinned | Sort-Object) -join ', ') - name a model deliberately"
            }
        }
    }
    catch { & $add 'WARN' 'agent-model' "agent definitions unreadable - $($_.Exception.Message)" }
    # The same three shapes check-compliance.ps1 accepts as a launcher (SZA-FLOW03): the rendered r0.ps1, an
    # r0.cmd, or a root a.ps1 that declares an r0 target - the text is matched, never run. A repository whose
    # launcher is the third shape was reported as having none.
    $launcher = ''
    if ([IO.File]::Exists((Join-Path $p 'r0.ps1'))) { $launcher = 'r0.ps1' } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    elseif ([IO.File]::Exists((Join-Path $p 'r0.cmd'))) { $launcher = 'r0.cmd' } # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
    elseif ([IO.File]::Exists((Join-Path $p 'a.ps1'))) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
        try { if ((Get-SzaFileDoText -Path (Join-Path $p 'a.ps1')) -match "'r0'\s*=\s*@\{") { $launcher = 'a.ps1 (r0 target)' } }
        catch { $launcher = '' }
    }
    if ($launcher) { & $add 'PASS' 'launcher' $launcher }
    else { & $add 'WARN' 'launcher' 'no launcher: no r0.ps1 or r0.cmd, and no a.ps1 with an r0 target (init-task-flow.ps1 renders them; the migration of existing repositories is S0016 Phase 09)' }
    # S0044: a repository whose Claude settings or hooks a headless pass loads needs its workspace trusted under the
    # exact key Claude Code writes; read-only, the trust itself is the owner's to accept.
    if (Test-PqTrustNeeded $p) {
        $tk = ConvertTo-PqTrustKey $p
        if ($null -eq $Trust -or -not $Trust.ok) { & $add 'WARN' 'trust' "not checked - $(if ($null -ne $Trust) { $Trust.error } else { 'no Claude config read' })" }
        elseif ($Trust.projects.ContainsKey($tk) -and $Trust.projects[$tk]) { & $add 'PASS' 'trust' $tk }
        else { & $add 'WARN' 'trust' "$tk has no hasTrustDialogAccepted in $($Trust.path) - open the folder in Claude Code once and accept the trust dialog" }
    }
}

function Invoke-PqDoctorRepos {
    param(
        [object[]]$Repos,
        $CanonInfo,
        $Trust,
        [Parameter(Mandatory)][scriptblock]$Emit,
        [int]$MaxParallel = 4,
        [scriptblock]$StartValidate = $null,
        [int]$PollMs = 25
    )

    $MaxParallel = [Math]::Max(1, $MaxParallel)
    $harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
    $validateScript = Join-Path $harness 'spec_catalog\validate.ps1'

    $pending = [Collections.Generic.Queue[object]]::new()
    foreach ($r in @($Repos)) {
        if (-not [IO.Directory]::Exists([string]$r.path)) { # native-guard: loop, poll, lock or per-repo path, the wrapper costs about 21 ms a call
            & $Emit "FAIL $($r.key) path - $($r.path) does not exist"
        }
        else {
            $pending.Enqueue($r)
        }
    }

    $active = [Collections.Generic.List[object]]::new()
    try {
        while ($pending.Count -gt 0 -or $active.Count -gt 0) {
            while ($pending.Count -gt 0 -and $active.Count -lt $MaxParallel) {
                $repo = $pending.Dequeue()
                $handle = if ($null -ne $StartValidate) {
                    & $StartValidate $repo
                }
                else {
                    Start-PqRepoChild -RepoPath ([string]$repo.path) -Script $validateScript -Arguments @() -TimeoutSeconds 300
                }
                $active.Add([pscustomobject]@{ repo = $repo; handle = $handle })
            }

            $completed = [Collections.Generic.List[int]]::new()
            for ($i = 0; $i -lt $active.Count; $i++) {
                $entry = $active[$i]
                $h = $entry.handle
                $v = if ($h.PSObject.Properties['poll']) { & $h.poll } else { Complete-PqRepoChild -Handle $h }
                if ($null -ne $v) {
                    $completed.Add($i)
                    $repoOut = [Collections.Generic.List[string]]::new()
                    Test-PqDoctorRepo $entry.repo $repoOut $CanonInfo $Trust $v
                    foreach ($line in $repoOut) { & $Emit $line }
                }
            }
            for ($j = $completed.Count - 1; $j -ge 0; $j--) {
                $active.RemoveAt($completed[$j])
            }
            if ($completed.Count -eq 0 -and $active.Count -gt 0) {
                Start-Sleep -Milliseconds $PollMs
            }
        }
    }
    finally {
        foreach ($entry in $active) {
            $h = $entry.handle
            try {
                if ($h.PSObject.Properties['kill']) { & $h.kill }
                else { $null = Complete-PqRepoChild -Handle $h -Kill }
            }
            catch { }
        }
    }
}

# CANONR-0869: a WARN per unreleased blocker no robot will take (hold, registry hold, disabled project). A hold is the
# owner's decision, so it is never a FAIL.
function Get-PqDoctorBlockerLines($Registry) {
    if (-not (Test-Path -LiteralPath 'Function:\Get-PqHeldBlockers')) { . (Join-Path $PSScriptRoot 'inbox.ps1') }
    if ($null -eq (Get-Variable -Name PqStatusSets -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'xrepo.ps1') }
    try {
        $qp = Get-PqQueuePath $Registry
        $queueHeld = @(if ((Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet)) { (Read-PqQueueFile -Path $qp).held })
        $rows = (Get-PqInboxRows $Registry -WaitingOnly).rows
        $held = @(Get-PqHeldBlockers -Registry $Registry -Rows $rows -QueueHeld $queueHeld)
    }
    catch { return "WARN blockers - cannot be read: $($_.Exception.Message)" }
    if ($held.Count -eq 0) { return 'PASS blockers - no held blocker holds a ticket' }
    foreach ($h in $held) { "WARN blockers - $(Format-BlockHeld $h)" }
}

function Invoke-PqDoctor {
    param(
        [switch]$All,
        [int]$MaxParallel = 4,
        [scriptblock]$StartValidate = $null,
        [ref]$ExitCode = $null
    )

    $counts = @{ fails = 0; warns = 0 }
    $emit = {
        param([string]$Line)
        if ($Line.StartsWith('FAIL ')) { $counts.fails++ }
        elseif ($Line.StartsWith('WARN ')) { $counts.warns++ }
        Write-Output $Line
    }

    $read = Read-PqRegistry
    $repos = @()
    if (-not $read.ok) {
        foreach ($e in @($read.errors)) { & $emit "FAIL registry - $($e.name): $($e.where) $($e.message)" }
    }
    else {
        & $emit "PASS registry - $(@($read.registry.repos).Count) repositories"
        $repos = @(@($read.registry.repos) | Where-Object { $All -or $_.enabled -eq $true })
    }
    # S0134: the harness copy the workers run and the copy a repository's forwarder resolves for an attended session.
    # NOTE is neither counted nor a defect: two copies with differing scripts is the normal state before a deploy.
    $ownHarness = Get-PqHarnessRoot ''
    & $emit (Format-PqHarnessLine -Own $ownHarness -Session (Get-PqSessionHarnessRoot))
    # CANONR-1214: warn when an installed PQShell panel executable is older than its checkout source.
    if (-not (Test-SzaFunction Get-PqDeliveryRoot)) { . (Join-Path $PSScriptRoot 'delivery.ps1') }
    & $emit (Format-PqShellFreshnessLine -HarnessRoot $ownHarness -DeliveryRoot (Get-PqDeliveryRoot))
    # CANONR-1537: an installed ticket store that does not answer, or whose last comparison found differences.
    . (Join-Path $PSScriptRoot '..\..\lib\ticket-engine.ps1')
    foreach ($line in Get-PqDoctorTicketEngineLines -DeliveryRoot (Get-PqDeliveryRoot)) { & $emit $line }
    # Computed once: the canon digest of the tree this harness ships in, and the trust map (S0044).
    $canonInfo = Get-PqCanonDigestInfo ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..')))
    $trust = Read-PqClaudeTrust $env:SZA_CLAUDE_CONFIG

    Invoke-PqDoctorRepos -Repos $repos -CanonInfo $canonInfo -Trust $trust -Emit $emit -MaxParallel $MaxParallel -StartValidate $StartValidate

    $registry = if ($read.ok) { $read.registry } else { $null }
    $qp = Get-PqQueuePath $registry
    if (-not (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet)) { & $emit "WARN queue - no $qp; run 'pq queue -Init'" }
    else {
        $a = @{ Path = $qp }
        if ($null -ne $registry) { $a.KnownRepos = Get-PqKnownKeys $registry }
        $q = Read-PqQueueFile @a
        if (@($q.bad).Count -gt 0) { & $emit "WARN queue - $(@($q.bad).Count) bad rows" }
        else { & $emit "PASS queue - $(@($q.rows).Count) rows, $(@($q.held).Count) held" }
    }
    # CANONR-0682: age of the newest snapshot and whole backup of every registered repository.
    if ($null -ne $registry) {
        . (Join-Path $PSScriptRoot 'safety-net.ps1')
        foreach ($line in Get-PqDoctorSafetyLines $registry) { & $emit $line }
        foreach ($line in Get-PqDoctorBlockerLines $registry) { & $emit $line }
    }
    & $emit "pq doctor: $($repos.Count) repositories, $($counts.fails) FAIL, $($counts.warns) WARN"
    $code = if ($counts.fails -gt 0) { 1 } else { 0 }
    $script:PqDoctorExitCode = $code
    if ($null -ne $ExitCode) { $ExitCode.Value = $code }
}
