# CANONR-0682: a snapshot leaves status, index, HEAD and branches as they were; the check names stale and unfinished backups.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\harness\portfolio\lib\safety-net.ps1')
$fails = 0; $cases = 0
# The real drives of this machine are not under test here (pq-disk-guard.tests.ps1 covers the disk warning).
$global:PqDiskReader = { param($Roots) foreach ($r in $Roots) { [pscustomobject]@{ root = $r; freeBytes = 500GB; totalBytes = 1000GB } } }
function Check([string]$Name, [bool]$Ok) { $script:cases++; if (-not $Ok) { $script:fails++; Write-Host "FAIL $Name" } }

$box = Join-Path ([IO.Path]::GetTempPath()) "sza-safety-net-$PID"
$repo = Join-Path $box 'My_repo'; $backups = Join-Path $box 'backups'
try {
    $null = New-Item -ItemType Directory -Force -Path $repo, $backups
    git -C $repo init -q -b main
    Set-Content (Join-Path $repo '.gitignore') 'kept/'
    Set-Content (Join-Path $repo 'a.txt') 'one'
    git -C $repo add -A 2>$null
    git -C $repo -c user.name=t -c user.email=t@localhost commit -qm one
    Set-Content (Join-Path $repo 'a.txt') 'two'
    Set-Content (Join-Path $repo 'new.txt') 'new'
    $null = New-Item -ItemType Directory -Path (Join-Path $repo 'kept'); Set-Content (Join-Path $repo 'kept\k.txt') 'k'

    $state = { @((git -C $repo status --porcelain), (git -C $repo rev-parse HEAD), (git -C $repo branch --list), (Get-FileHash (Join-Path $repo '.git\index')).Hash) -join '|' }
    $before = & $state
    $first = New-SzaTreeSnapshot -RepoRoot $repo -ForceInclude kept
    Check 'created' ($first.state -eq 'created')
    Check 'repository unchanged' ($before -ceq (& $state))
    $names = @(git -C $repo ls-tree -r --name-only $first.ref)
    Check 'holds untracked and forced files' ($names -contains 'new.txt' -and $names -contains 'kept/k.txt')
    Check 'unchanged tree skipped' ((New-SzaTreeSnapshot -RepoRoot $repo -ForceInclude kept).state -eq 'unchanged')
    Start-Sleep -Milliseconds 1100
    $named = New-SzaTreeSnapshot -RepoRoot $repo -ForceInclude kept -Force -Label 'T-1 ab'
    Check 'forced pass name' ($named.ref -match '/\d{8}-\d{6}-T-1-ab$')
    $old = 'refs/backup/autosnap/20000101-000000'
    git -C $repo update-ref $old (git -C $repo rev-parse $first.ref)
    Set-Content (Join-Path $repo 'a.txt') 'three'
    $null = New-SzaTreeSnapshot -RepoRoot $repo
    Check 'old ref dropped' (-not (git -C $repo for-each-ref $old))

    # CANONR-1525: the ticket folder is ignored by git, so its texts have snapshots of their own, byte for byte.
    Check 'no ticket folder is skipped' ((New-SzaTicketSnapshot -RepoRoot $repo).state -eq 'skipped')
    Set-Content (Join-Path $repo '.gitignore') "kept/`nPLAN/`nlog/"
    Set-Content (Join-Path $repo '.gitattributes') '* text=auto eol=lf'
    git -C $repo config core.autocrlf true
    $null = New-Item -ItemType Directory -Force -Path (Join-Path $repo 'PLAN\DONE\T-2_done'), (Join-Path $repo 'PLAN\none')
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN\spec-catalog.jsonl'), "{`"id`":`"T-1`"}`r`n")
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN\T-1_открыт.md'), "ёж`r`nтекст`n")
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN\DONE\T-2_done\T-2.md'), 'done')
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN\DONE\T-2_done\shot.png'), 'picture')
    $before = & $state
    $tickets = New-SzaTicketSnapshot -RepoRoot $repo
    Check 'tickets created' ($tickets.state -eq 'created' -and $tickets.ref -match '^refs/backup/tickets/\d{8}-\d{6}$')
    Check 'tickets leave the repository unchanged' ($before -ceq (& $state))
    $names = @(git -C $repo -c core.quotepath=false ls-tree -r --name-only $tickets.ref)
    Check 'tickets hold ledger, live and done texts, no picture' (($names -join '|') -ceq 'PLAN/DONE/T-2_done/T-2.md|PLAN/T-1_открыт.md|PLAN/spec-catalog.jsonl')
    Check 'ticket bytes as they are' (@('PLAN/T-1_открыт.md', 'PLAN/spec-catalog.jsonl' | Where-Object {
        (git -C $repo rev-parse "$($tickets.ref):$_") -cne (git -C $repo hash-object --no-filters (Join-Path $repo $_)) }).Count -eq 0)
    Check 'unchanged tickets skipped' ((New-SzaTicketSnapshot -RepoRoot $repo).state -eq 'unchanged')
    Start-Sleep -Milliseconds 1100
    [IO.File]::Move((Join-Path $repo 'PLAN\T-1_открыт.md'), (Join-Path $repo 'PLAN\DONE\T-1_открыт.md'))
    [IO.File]::Delete((Join-Path $repo 'PLAN\spec-catalog.jsonl'))
    $moved = New-SzaTicketSnapshot -RepoRoot $repo
    $names = @(git -C $repo -c core.quotepath=false ls-tree -r --name-only $moved.ref)
    Check 'moved and deleted tickets followed' (($names -join '|') -ceq 'PLAN/DONE/T-1_открыт.md|PLAN/DONE/T-2_done/T-2.md')
    Check 'a deleted ledger can be read back' ((git -C $repo show "$($tickets.ref):PLAN/spec-catalog.jsonl") -ceq '{"id":"T-1"}')
    Check 'only the kept index stays' (@(Get-ChildItem (Join-Path $repo '.git') -Filter 'sza-tickets*').Name -join '|' -ceq 'sza-tickets.index')
    Check 'code snapshots hold no ticket' (-not (@(git -C $repo ls-tree -r --name-only (New-SzaTreeSnapshot -RepoRoot $repo).ref) -match '^PLAN/'))

    $now = Get-Date
    Set-Content (Join-Path $backups ('My-repo-0123abcd-{0:yyMMddHHmm}.zip' -f $now.AddDays(-30))) x
    Set-Content (Join-Path $backups ('My-repo-0123abcd-{0:yyMMddHHmm}.zip.filedo-partial' -f $now.AddDays(-1))) x
    Set-Content (Join-Path $box 'safety-net.json') (@{ backupDir = $backups } | ConvertTo-Json)
    $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'mine'; path = $repo }) }
    $lines = @(Get-PqSafetyNetLines $registry -Root $box) -join "`n"
    Check 'stale backup named' ($lines -match 'mine backup - newest whole one is 30\.')
    Check 'unfinished named' ($lines -match 'mine backup - unfinished')
    Check 'missing ticket snapshot named' ($lines -match 'mine tickets - no snapshot')
    Save-PqSafetyNetSeen @{ 'tickets:mine' = $now.ToString('s') } -Root $box
    Check 'fresh snapshot quiet' (((Get-PqSafetyNetLines $registry -Root $box) -join "`n") -notmatch 'snapshot')
    Set-Content (Join-Path $backups ('My-repo-{0:yyMMddHHmm}.zip' -f $now)) x
    Check 'quiet after repair' (@(Get-PqSafetyNetLines $registry -Root $box).Count -eq 0)
    # An archive that left files out carries no time in its name since 2026-12-31.
    $left = Join-Path $backups 'My-repo-0123abcd-incomplete.zip'
    Set-Content $left x; [IO.File]::SetLastWriteTime($left, $now.AddMinutes(5))
    Check 'incomplete without a time named' ((@(Get-PqSafetyNetLines $registry -Root $box) -join '') -match 'mine backup - unfinished file')
    [IO.File]::SetLastWriteTime($left, $now.AddDays(-1))
    Check 'an older incomplete one is quiet' (@(Get-PqSafetyNetLines $registry -Root $box).Count -eq 0)
    $later = $now.AddDays(5)
    Set-Content (Join-Path $backups ('My-repo-{0:yyMMddHHmm}.zip' -f $later)) x
    $lines = @(Get-PqSafetyNetLines $registry -Root $box -Now $later) -join ''
    Check 'old snapshot named' ($lines -match 'mine snapshot')
    Check 'old ticket snapshot named' ($lines -match 'mine tickets - newest snapshot is 5\.0')
    Save-PqSafetyNetSeen @{ mine = $later.ToString('s'); 'tickets:mine' = $later.ToString('s') } -Root $box
    Check 'unchanged tree stays covered' (@(Get-PqSafetyNetLines $registry -Root $box -Now $later).Count -eq 0)
}
finally { if (Test-Path $box) { Remove-Item -Recurse -Force $box } }
"safety-net: $($cases - $fails)/$cases passed"
exit $(if ($fails) { 1 } else { 0 })
