<#
smoke-hooks.ps1 - prove the shipped hooks still refuse what they must and wave through what they must not.

A guard that over-blocks gets turned off, and then nothing is enforced - the same reasoning CLAUDE.md
applies to check-compliance.ps1 checks. So every refusal here is smoked from both sides: payloads it must
refuse and payloads it must allow. The allow cases are the load-bearing ones.

The pre-filters those hooks are REGISTERED behind are a separate suite - hooks/tests/smoke-prefilters.ps1
- because a correct hook behind a pattern that matches nothing never runs at all, and this file cannot
see that.

  pwsh -NoProfile -File hooks/tests/smoke-hooks.ps1

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
  0  every case matched its expected verdict
  1  at least one did not
  2  could not verify (a hook script is missing)
#>
$ErrorActionPreference = 'Stop'

$hooksDir = Split-Path $PSScriptRoot -Parent
$repoRoot = Split-Path $hooksDir -Parent
$fdCli = Join-Path $repoRoot 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli)
if ($script:HasFileDoCli) { . $fdCli }

function Ensure-SmokeDir([string]$Path) {
    if ($script:HasFileDoCli) { New-SzaFileDoDirectory -Path $Path -Permanent }
    else { $null = New-Item -ItemType Directory -Force -Path $Path }
}
function Write-SmokeUtf8([string]$Path, [string]$Text) {
    if ($script:HasFileDoCli) { Set-SzaFileDoText -Path $Path -Content $Text -Replace }
    else { [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false)) }
}
function Read-SmokeUtf8([string]$Path) {
    if ($script:HasFileDoCli) { return (Get-SzaFileDoText -Path $Path -PreserveEol) }
    return (Get-Content -LiteralPath $Path -Raw -Encoding utf8)
}
function Remove-SmokePath([string]$Path) {
    if ($script:HasFileDoCli) { Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors }
    else { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue }
}
$pwshExe = (Get-Process -Id $PID).Path
$failures = 0
$cases = 0

foreach ($f in @('guard-bash.ps1', 'guard-host-gui.ps1', 'guard-fire-and-forget.ps1', 'guard-uncapped-read.ps1',
                 'guard-domain-scope.ps1', 'guard-rules-budget.ps1', 'nudge-own-programs.ps1', 'on-user-prompt.ps1', 'session-start.ps1',
                 'guard-agent-messages.ps1', 'on-stop-agent-messages.ps1')) {
    if (-not (Test-Path -LiteralPath (Join-Path $hooksDir $f))) {
        Write-Error "smoke-hooks: $f is missing - cannot verify" -ErrorAction Continue
        exit 2
    }
}

# An advisory hook always exits 0, and so does the read REWRITER - so the exit code alone cannot tell
# "fired" from "stayed silent". -MustContain / -MustBeSilent is what actually tests those cases.
function Invoke-Case {
    param(
        [string]$name,
        [string]$hook,
        [string]$json,
        [int]$expected,
        [string]$MustContain,
        [switch]$MustBeSilent
    )
    $script:cases++
    # Write the payload as UTF-8 without a BOM: the rung nudge reads Cyrillic prompts, and piping a
    # PowerShell string through the default encoder corrupts them on a cp1251 console.
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
        Write-SmokeUtf8 $tmp $json
        $output = & { Read-SmokeUtf8 $tmp | & $pwshExe -NoProfile -File (Join-Path $hooksDir $hook) } 2>&1
        $code = $LASTEXITCODE
    }
    finally { Remove-SmokePath $tmp }

    $text = ($output -join ' ')
    $why = $null
    if ($code -ne $expected) { $why = "exit expected: $expected | actual: $code" }
    elseif ($MustContain -and $text -notmatch [regex]::Escape($MustContain)) {
        $why = "expected output containing '$MustContain' | actual: " + $(if ($text) { 'other text' } else { 'nothing' })
    }
    elseif ($MustBeSilent -and -not [string]::IsNullOrWhiteSpace($text)) {
        $why = "expected no output | actual: " + (($text -replace '\s+', ' ').Substring(0, [Math]::Min(70, $text.Length)))
    }

    if (-not $why) {
        Write-Host ("PASS  {0,-46} exit {1}" -f $name, $code)
    }
    else {
        Write-Host ("FAIL  {0,-46} {1}" -f $name, $why)
        $script:failures++
    }
}

# A Russian console (866) decodes a UTF-8 payload wrongly; the guards must read a non-ASCII path or text all the same.
function Invoke-In866([scriptblock]$Cases) {
    $page = [Console]::InputEncoding
    try { [Console]::InputEncoding = [Text.Encoding]::GetEncoding(866); . $Cases }
    finally { [Console]::InputEncoding = $page }
}

function Bash-Payload([string]$command) {
    return (@{ tool_name = 'Bash'; tool_input = @{ command = $command } } | ConvertTo-Json -Compress)
}

Write-Host '--- guard-bash: REFUSE (canon GITHUB_INTERACTION.md section 6) ---'
Invoke-Case 'find / - disk-wide root'           'guard-bash.ps1' (Bash-Payload 'find / -name x') 2
Invoke-Case 'find with no start path'           'guard-bash.ps1' (Bash-Payload 'find -name x') 2
Invoke-Case 'find / - -maxdepth does not help'  'guard-bash.ps1' (Bash-Payload 'find / -maxdepth 2') 2
Invoke-Case 'find outside the repo, unbounded'  'guard-bash.ps1' (Bash-Payload 'find /usr/share -name x') 2
Invoke-Case 'find from a variable, unbounded'   'guard-bash.ps1' (Bash-Payload 'find "$d" -name x') 2
Invoke-Case 'find climbing out, unbounded'      'guard-bash.ps1' (Bash-Payload 'find ../../.. -name x') 2
Invoke-Case 'unquoted heredoc body of 16 lines' 'guard-bash.ps1' (Bash-Payload ("cat <<EOF > x.md`n" + ("line`n" * 16) + 'EOF')) 2 -MustContain 'write the file with the Write tool'
# "cat <<'EOF' > x.md`n" is 19 characters and "`nEOF" 4: a body of n characters gives n + 23.
Invoke-Case 'heredoc command of 7001 chars'     'guard-bash.ps1' (Bash-Payload ("cat <<'EOF' > x.md`n" + ('a' * 6978) + "`nEOF")) 2 -MustContain '7001 characters'
Invoke-Case '.ps1 in command-head position'     'guard-bash.ps1' (Bash-Payload './a.ps1 fk') 2
Invoke-Case 'cmdlet in head position'           'guard-bash.ps1' (Bash-Payload 'Get-ChildItem -Recurse') 2
Invoke-Case 'cmdlet after a pipe'               'guard-bash.ps1' (Bash-Payload 'ls | Select-Object -First 3') 2
Invoke-Case 'cmdlet after a semicolon'          'guard-bash.ps1' (Bash-Payload 'cd x ; Measure-Object -Line') 2
Invoke-Case 'ps batching idiom at head'         'guard-bash.ps1' (Bash-Payload '& { cmd1; cmd2 }') 2
Invoke-Case 'slash arg naming a command'        'guard-bash.ps1' (Bash-Payload 'pwsh -NoProfile -File ./a.ps1 -Reason "/spec-dev now"') 2

Write-Host '--- guard-bash: find under a known root (throwaway registry and HOME) ---'
$fakeRoots = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-smoke-roots-' + [guid]::NewGuid().ToString('N'))
$savedRootsHome = $env:HOME; $savedPortfolio = $env:SZA_PORTFOLIO_ROOT
try {
    Ensure-SmokeDir $fakeRoots
    $fake = $fakeRoots -replace '\\', '/'
    Write-SmokeUtf8 (Join-Path $fakeRoots 'repos.json') (@{ repos = @(@{ key = 'x'; path = "$fake/repo" }) } | ConvertTo-Json -Depth 4)
    $env:HOME = $fakeRoots; $env:SZA_PORTFOLIO_ROOT = $fakeRoots
    Invoke-Case 'find in a registered repository' 'guard-bash.ps1' (Bash-Payload "find '$fake/repo/src' -name x") 0
    Invoke-Case 'find in the plugin cache'        'guard-bash.ps1' (Bash-Payload 'find ~/.claude/plugins/cache/sza -name x') 0
    Invoke-Case 'find beside a registered repo'   'guard-bash.ps1' (Bash-Payload "find '$fake/repo-other' -name x") 2
    Invoke-Case 'find climbing out of a repo'     'guard-bash.ps1' (Bash-Payload "find '$fake/repo/..' -name x") 2
    Invoke-Case 'find in AppData, unbounded'      'guard-bash.ps1' (Bash-Payload "find '$fake/AppData' -name x") 2
}
finally {
    $env:HOME = $savedRootsHome; $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    Remove-SmokePath $fakeRoots
}

Write-Host '--- guard-bash: ALLOW - the load-bearing half ---'
Invoke-Case 'find with -maxdepth'               'guard-bash.ps1' (Bash-Payload 'find . -maxdepth 2 -name x') 0
Invoke-Case 'find . - relative, no -maxdepth'   'guard-bash.ps1' (Bash-Payload 'find . -name x') 0
Invoke-Case 'find relative dirs into head'      'guard-bash.ps1' (Bash-Payload 'cd x && find src tools -name "*.cs" 2>/dev/null | head') 0
$inRepo = (@{ tool_name = 'Bash'; cwd = $repoRoot; tool_input = @{ command = "find '$($repoRoot -replace '\\', '/')/hooks' -name x" } } | ConvertTo-Json -Compress)
Invoke-Case 'find in-repo absolute path'        'guard-bash.ps1' $inRepo 0
Invoke-Case 'unquoted heredoc body of 15 lines' 'guard-bash.ps1' (Bash-Payload ("cat <<EOF > x.md`n" + ("line`n" * 15) + 'EOF')) 0
Invoke-Case 'quoted heredoc body of 100 lines'  'guard-bash.ps1' (Bash-Payload ("cat <<'EOF' > x.md`n" + ("line`n" * 100) + 'EOF')) 0
Invoke-Case 'heredoc command of 7000 chars'     'guard-bash.ps1' (Bash-Payload ("cat <<'EOF' > x.md`n" + ('a' * 6977) + "`nEOF")) 0
Invoke-Case 'a shift is not a heredoc'          'guard-bash.ps1' (Bash-Payload ('echo $((1<<n))' + ("`necho a" * 20))) 0
Invoke-Case 'find inside a quoted pattern'      'guard-bash.ps1' (Bash-Payload 'grep -n "guard-find" a.md') 0
Invoke-Case 'pwsh -File a.ps1'                  'guard-bash.ps1' (Bash-Payload 'pwsh -NoProfile -File ./a.ps1 fk') 0
Invoke-Case 'grep over a .ps1'                  'guard-bash.ps1' (Bash-Payload 'grep -n exit scripts/foo.ps1') 0
Invoke-Case 'cmdlet name inside quotes'         'guard-bash.ps1' (Bash-Payload 'echo "Select-Object is a cmdlet"') 0
Invoke-Case 'cmdlet name as an argument'        'guard-bash.ps1' (Bash-Payload 'git log --format=Get-Thing') 0
Invoke-Case 'cmdlet inside a heredoc body'      'guard-bash.ps1' (Bash-Payload "cat <<'EOF' > x.md`nGet-ChildItem -Recurse`nEOF") 0
Invoke-Case 'batching routed through pwsh'      'guard-bash.ps1' (Bash-Payload 'pwsh -NoProfile -Command "& { cmd1; cmd2 }"') 0
Invoke-Case 'brace group after &&'              'guard-bash.ps1' (Bash-Payload 'ls -la && { echo ok; }') 0
Invoke-Case 'hyphenated real binary'            'guard-bash.ps1' (Bash-Payload 'docker-compose up -d') 0
Invoke-Case 'capitalized flag, not a cmdlet'    'guard-bash.ps1' (Bash-Payload 'gh pr list --json Number-Title') 0
Invoke-Case 'env-assignment prefix'             'guard-bash.ps1' (Bash-Payload 'MSYS2_ARG_CONV_EXCL=* pwsh -NoProfile -File ./a.ps1') 0
Invoke-Case 'interpreter name inside a path'    'guard-bash.ps1' (Bash-Payload 'ls /c/tools/python/lib') 0
Invoke-Case 'slash arg is an absolute path'     'guard-bash.ps1' (Bash-Payload 'pwsh -NoProfile -Command "cat /usr/bin/tool"') 0
Invoke-Case 'slash arg is /dev/null'            'guard-bash.ps1' (Bash-Payload 'pwsh -NoProfile -Command "x > /dev/null"') 0
Invoke-Case 'slash arg is an MSYS drive root'   'guard-bash.ps1' (Bash-Payload 'pwsh -NoProfile -File ./a.ps1 -Path "/c/temp"') 0
Invoke-Case 'malformed JSON - fails open'       'guard-bash.ps1' '{not json' 0
Invoke-Case 'empty payload - fails open'        'guard-bash.ps1' '' 0

# The interpreter check asks THIS machine, so the expected verdict is computed the same way rather than
# hard-coded: a name that can be made to work (a shim on PATH) must not be refused, which is the canon's
# "prefer making a name work over refusing it". On a machine with a python3 shim and no node, this pair
# asserts both directions at once.
Write-Host '--- guard-bash: interpreter resolution, expectation read off this machine ---'
# A throwaway HOME: the hook reads ~/bin/<name> first, so an empty one leaves PATH to answer, and the shim
# cases below give the same verdicts on every machine.
$fakeHome = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-smoke-home-' + [guid]::NewGuid().ToString('N'))
$savedHome = $env:HOME
try {
    Ensure-SmokeDir (Join-Path $fakeHome 'bin')
    $env:HOME = $fakeHome
    foreach ($interp in @('python3', 'node', 'npm', 'npx')) {
        $resolved = Get-Command -Name $interp -ErrorAction SilentlyContinue
        $expect = if ($resolved) { 0 } else { 2 }
        $label = if ($resolved) { "$interp resolves - allowed" } else { "$interp resolves nowhere - refused" }
        Invoke-Case $label 'guard-bash.ps1' (Bash-Payload "$interp -e 1") $expect
    }
    $shim = Join-Path $fakeHome 'bin/python'
    Write-SmokeUtf8 $shim "#!/usr/bin/env bash`nexec /c/sza-no-such-dir/python.exe `"`$@`"`n"
    Invoke-Case 'python after && - dead shim target' 'guard-bash.ps1' (Bash-Payload 'cd x && python -V') 2
    Write-SmokeUtf8 (Join-Path $fakeHome 'bin/python3') "#!/usr/bin/env bash`nexec python `"`$@`"`n"
    Invoke-Case 'python3 shim onto a dead shim'      'guard-bash.ps1' (Bash-Payload 'ls; python3 -V') 2
    $alive = (Join-Path $PSHOME 'pwsh.exe') -replace '\\', '/'
    Write-SmokeUtf8 $shim "#!/usr/bin/env bash`nexec `"$alive`" `"`$@`"`n"
    Invoke-Case 'python after | - working shim'      'guard-bash.ps1' (Bash-Payload 'ls | python -V') 0
    foreach ($tool in @('npm', 'npx')) {
        $toolShim = Join-Path $fakeHome "bin/$tool"
        Write-SmokeUtf8 $toolShim "#!/usr/bin/env bash`nexec /c/sza-no-such-dir/$tool `"`$@`"`n"
        Invoke-Case "$tool dead shim target - refused" 'guard-bash.ps1' (Bash-Payload "cd x && $tool install") 2 -MustContain 'resolves to nothing'
        Write-SmokeUtf8 $toolShim "#!/usr/bin/env bash`nexec `"$alive`" `"`$@`"`n"
        Invoke-Case "$tool working shim - allowed"     'guard-bash.ps1' (Bash-Payload "$tool install") 0
    }
}
finally {
    $env:HOME = $savedHome
    Remove-SmokePath $fakeHome
}

Write-Host '--- guard-host-gui (canon TESTING_AND_QA.md section 4) ---'
Invoke-Case 'host --selftest refused'           'guard-host-gui.ps1' (Bash-Payload '.\FileDo.exe --selftest') 2 -MustContain 'guard-host-gui'
Invoke-Case 'build.ps1 -SelfTest refused'       'guard-host-gui.ps1' (Bash-Payload 'pwsh -NoProfile -File build.ps1 -SelfTest') 2
Invoke-Case 'inline WPF load refused'           'guard-host-gui.ps1' (Bash-Payload 'pwsh -NoProfile -Command "Add-Type -AssemblyName PresentationFramework; [SelfTestSettings]::Run()"') 2
Invoke-Case 'temp selftest script refused'      'guard-host-gui.ps1' (Bash-Payload 'pwsh -NoProfile -File temp/FILEDO-0776/run-selftests.ps1') 2
Invoke-Case 'windows-stage --selftest allowed'  'guard-host-gui.ps1' (Bash-Payload 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Base . -Push bin -Command ".\FileDo.exe --selftest"') 0
Invoke-Case 'normal build.ps1 allowed'          'guard-host-gui.ps1' (Bash-Payload 'pwsh -NoProfile -File build.ps1') 0
Invoke-Case 'grep PresentationFramework allowed' 'guard-host-gui.ps1' (Bash-Payload 'grep -n PresentationFramework build.ps1') 0
# CANONR-0668: naming a GUI script as an argument of a file-preparation command executes nothing.
Invoke-Case 'cp of selftest script allowed'     'guard-host-gui.ps1' (Bash-Payload 'cp temp/FILEDO-0776/run-selftests.ps1 temp/FILEDO-0776/copy.txt') 0
Invoke-Case 'python naming temp script allowed' 'guard-host-gui.ps1' (Bash-Payload 'python -c "open(''temp/FILEDO-0776/run-selftests.ps1'')"') 0
Invoke-Case 'rm of temp selftest script allowed' 'guard-host-gui.ps1' (Bash-Payload 'rm -f temp/FILEDO-0776/run-selftests.ps1') 0

# CANONR-0806: a console .ps1 self-test and a here-string that is only written are not GUI runs.
$psDir = Join-Path $repoRoot 'temp/CANONR-0806/smoke'
[void](New-Item -ItemType Directory -Force -Path $psDir)
Set-Content -LiteralPath (Join-Path $psDir 'console.ps1') -Value @('param([switch]$SelfTest)', '$sample = @(''Start-Process pwsh -Verb RunAs'')', 'Write-Output $sample')
Set-Content -LiteralPath (Join-Path $psDir 'window.ps1') -Value @('param([switch]$SelfTest)', 'Add-Type -AssemblyName System.Windows.Forms')
Set-Content -LiteralPath (Join-Path $psDir 'launcher.ps1') -Value @('param([switch]$SelfTest)', 'Start-Process .\App.exe')
function Ps-Payload([string]$command) { return (@{ cwd = $psDir; tool_input = @{ command = $command } } | ConvertTo-Json -Compress) }
$written = "`$t = @'`npwsh -File x.ps1 -SelfTest`n'@`nAdd-Content notes.md `$t"
$executed = "`$t = @'`n.\App.exe --selftest`n'@`nSet-Content a.txt `$t; iex `$t"
Invoke-Case 'console ps1 -SelfTest allowed'     'guard-host-gui.ps1' (Ps-Payload 'pwsh -NoProfile -File console.ps1 -SelfTest') 0
Invoke-Case 'WinForms ps1 -SelfTest refused'    'guard-host-gui.ps1' (Ps-Payload 'pwsh -NoProfile -File window.ps1 -SelfTest') 2
Invoke-Case 'launcher ps1 -SelfTest refused'    'guard-host-gui.ps1' (Ps-Payload '.\launcher.ps1 -SelfTest') 2
Invoke-Case 'written here-string allowed'       'guard-host-gui.ps1' (Ps-Payload $written) 0
Invoke-Case 'executed here-string refused'      'guard-host-gui.ps1' (Ps-Payload $executed) 2

Write-Host '--- guard-fire-and-forget (canon AI_USAGE.md section 1) ---'
# The allow cases carry the weight: a long job MUST still be able to background itself, or the guard
# collides head-on with the other half of the same canon bullet and gets switched off.
Invoke-Case 'backgrounded closure facade'      'guard-fire-and-forget.ps1' '{"tool_input":{"command":"pwsh -NoProfile -File scripts/post-change.ps1 -File a.kt -ChangeType Kotlin","run_in_background":true}}' 2
Invoke-Case 'backgrounded fast check'          'guard-fire-and-forget.ps1' '{"tool_input":{"command":"pwsh -NoProfile -File ./a.ps1 fk","run_in_background":true}}' 2
Invoke-Case 'backgrounded wear fast check'     'guard-fire-and-forget.ps1' '{"tool_input":{"command":"pwsh -NoProfile -File ./a.ps1 fwu","run_in_background":true}}' 2
Invoke-Case 'wear fast check in foreground - allowed' 'guard-fire-and-forget.ps1' '{"tool_input":{"command":"pwsh -NoProfile -File ./a.ps1 fwu"}}' 0
Invoke-Case 'backgrounded catalog mutator'     'guard-fire-and-forget.ps1' '{"tool_input":{"command":"pwsh -NoProfile -File scripts/spec_catalog/update.ps1 -Id S0001 -Status Verified","run_in_background":true}}' 2
Invoke-Case 'same facade in foreground - allowed' 'guard-fire-and-forget.ps1' '{"tool_input":{"command":"pwsh -NoProfile -File scripts/post-change.ps1 -File a.kt -ChangeType Kotlin"}}' 0
Invoke-Case 'backgrounded full build - allowed' 'guard-fire-and-forget.ps1' '{"tool_input":{"command":"pwsh -NoProfile -File ./a.ps1 d","run_in_background":true}}' 0
Invoke-Case 'long job chained with a gate - allowed' 'guard-fire-and-forget.ps1' '{"tool_input":{"command":"pwsh -NoProfile -File ./a.ps1 d && pwsh -NoProfile -File scripts/post-change.ps1 -File a.kt","run_in_background":true}}' 0

Write-Host '--- guard-uncapped-read: REWRITE, not block (canon AI_USAGE.md sections 3 and 5) ---'
$long  = Join-Path $repoRoot 'tools/check-compliance.ps1'   # over the 500-line window
$mid   = Join-Path $repoRoot 'rules/AI_USAGE.md'            # under it - deliberately untouched now
$short = Join-Path $repoRoot 'CANON_VERSION'
function Read-Payload([string]$path, $limit) {
    $ti = @{ file_path = $path }
    if ($null -ne $limit) { $ti['limit'] = $limit }
    return (@{ tool_name = 'Read'; tool_input = $ti } | ConvertTo-Json -Compress)
}
Invoke-Case 'uncapped read over the window'     'guard-uncapped-read.ps1' (Read-Payload $long $null) 0 -MustContain 'updatedInput'
Invoke-Case 'the rewrite names the re-read'     'guard-uncapped-read.ps1' (Read-Payload $long $null) 0 -MustContain 'NOT SHOWN'
Invoke-Case 'the rewrite keeps file_path'       'guard-uncapped-read.ps1' (Read-Payload $long $null) 0 -MustContain 'file_path'
Invoke-Case 'same file with a limit - untouched' 'guard-uncapped-read.ps1' (Read-Payload $long 50) 0 -MustBeSilent
Invoke-Case 'under the window - untouched'      'guard-uncapped-read.ps1' (Read-Payload $mid $null) 0 -MustBeSilent
Invoke-Case 'short file - untouched'            'guard-uncapped-read.ps1' (Read-Payload $short $null) 0 -MustBeSilent
Invoke-Case 'missing file - fails open'         'guard-uncapped-read.ps1' (Read-Payload (Join-Path $repoRoot 'no/such/file.md') $null) 0 -MustBeSilent
Invoke-Case 'malformed JSON - fails open'       'guard-uncapped-read.ps1' '{not json' 0 -MustBeSilent

Write-Host '--- on-user-prompt (canon AI_USAGE.md sections 3 and 5) ---'
# The Cyrillic below is the point of the case: the nudge decodes stdin as UTF-8 explicitly because the
# default reader corrupts it on a cp1251 console, and a silent miss there disables the hook invisibly.
Invoke-Case 'RU micro-task - nudges'            'on-user-prompt.ps1' '{"prompt":"поменяй цвет кнопки","transcript_path":""}' 0 -MustContain 'RUNG CHECK'
Invoke-Case 'micro-task vetoed by real work'    'on-user-prompt.ps1' '{"prompt":"поменяй цвет кнопки, это краш","transcript_path":""}' 0 -MustBeSilent
Invoke-Case 'long brief - past the ceiling'     'on-user-prompt.ps1' ('{"prompt":"' + ('помен' + 'яй цвет кнопки ' * 20) + '","transcript_path":""}') 0 -MustBeSilent
Invoke-Case 'explicit slash command - silent'   'on-user-prompt.ps1' '{"prompt":"/quick fix the label","transcript_path":""}' 0 -MustBeSilent

Write-Host '--- session-start: the payload must survive the console code page ---'
# Read the child's BYTES, not its output as PowerShell strings: capturing strings re-decodes stdout and
# hides exactly the defect this case exists for. A redirected stdout inherits the console code page, so
# the section sign and the Cyrillic inside rules/INVARIANTS.md left the hook as cp866 bytes, the reader
# decoded them as UTF-8, and every injection was discarded as malformed JSON - silently, for a month.
function Invoke-SessionStartCase {
    param([string]$name, [string]$cwd, [switch]$MustBeSilent, [string]$MustContain,
        [string]$Part, [string]$MemoryRoot, [string]$MustNotContain)
    $script:cases++
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = 'pwsh'
    foreach ($a in @('-NoProfile', '-File', (Join-Path $hooksDir 'session-start.ps1'))) { $psi.ArgumentList.Add($a) }
    if ($Part) { $psi.ArgumentList.Add('-Part'); $psi.ArgumentList.Add($Part) }
    if ($MemoryRoot) { $psi.Environment['SZA_MEMORY_ROOT'] = $MemoryRoot }
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.UseShellExecute = $false
    $proc = [System.Diagnostics.Process]::Start($psi)
    $payload = @{ cwd = $cwd; hook_event_name = 'SessionStart'; source = 'startup' } | ConvertTo-Json -Compress
    $inBytes = (New-Object System.Text.UTF8Encoding $false).GetBytes($payload)
    $proc.StandardInput.BaseStream.Write($inBytes, 0, $inBytes.Length)
    $proc.StandardInput.BaseStream.Flush()
    $proc.StandardInput.Close()
    $buffer = [System.IO.MemoryStream]::new()
    $proc.StandardOutput.BaseStream.CopyTo($buffer)
    $proc.WaitForExit()
    $raw = $buffer.ToArray()

    $why = $null
    if ($proc.ExitCode -ne 0) { $why = "exit expected: 0 | actual: $($proc.ExitCode)" }
    elseif ($MustBeSilent) {
        if ($raw.Length -gt 0) { $why = "expected no output | actual: $($raw.Length) byte(s)" }
    }
    elseif ($raw.Length -eq 0) { $why = 'expected an injection | actual: nothing' }
    else {
        try {
            # Strict UTF-8 plus a JSON parse is the reader's own test: one rejects the stray byte, the
            # other the control character a code page can produce that IS valid UTF-8.
            $text = (New-Object System.Text.UTF8Encoding $false, $true).GetString($raw)
            $parsed = $text | ConvertFrom-Json
            if (-not $parsed.hookSpecificOutput.additionalContext) { $why = 'parsed, but additionalContext is empty' }
            elseif ($MustContain -and -not $parsed.hookSpecificOutput.additionalContext.Contains($MustContain)) {
                $why = 'additionalContext does not contain the expected text'
            }
            elseif ($MustNotContain -and $parsed.hookSpecificOutput.additionalContext.Contains($MustNotContain)) {
                $why = 'additionalContext contains text that belongs elsewhere'
            }
        }
        catch { $why = 'output is not UTF-8 JSON the reader can parse: ' + $_.Exception.Message }
    }

    if (-not $why) { Write-Host ("PASS  {0,-46} exit {1}" -f $name, $proc.ExitCode) }
    else {
        Write-Host ("FAIL  {0,-46} {1}" -f $name, $why)
        $script:failures++
    }
}

$adopter = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-session-start-' + [guid]::NewGuid().ToString('N'))
$stranger = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-session-start-' + [guid]::NewGuid().ToString('N'))
try {
    foreach ($d in @($adopter, $stranger)) { Ensure-SmokeDir $d }
    Write-SmokeUtf8 (Join-Path $adopter '.sza-canon.json') '{"canon":{"model":"reference"},"overlay":["B"]}'
    # The stranger gets a .git marker so the walk stops there instead of climbing into a real adopter
    # above the temp directory.
    Ensure-SmokeDir (Join-Path $stranger '.git')
    # The whole page, read from the file: one marker word goes stale when the page is reworded.
    $page = Read-SmokeUtf8 (Join-Path $repoRoot 'rules/INVARIANTS.md')
    Invoke-SessionStartCase 'adopter - UTF-8 JSON carries the invariants' $adopter -MustContain $page
    Invoke-SessionStartCase 'non-adopter - stays silent' $stranger -MustBeSilent

    $memory = Join-Path $adopter 'memory'
    $type = Join-Path $memory 'types/probe'
    Ensure-SmokeDir $type
    Write-SmokeUtf8 (Join-Path $type 'type.json') '{"title":"Probe","match":{"overlay":["B"]}}'
    Write-SmokeUtf8 (Join-Path $type 'MEMORY.md') '- TYPE-MARKER'
    Invoke-SessionStartCase 'invariants part - no type memory' $adopter -Part Invariants -MemoryRoot $memory -MustContain $page.TrimEnd() -MustNotContain 'TYPE-MARKER'
    Invoke-SessionStartCase 'type memory part - no invariants' $adopter -Part TypeMemory -MemoryRoot $memory -MustContain 'TYPE-MARKER' -MustNotContain 'Hard invariants'
    Write-SmokeUtf8 (Join-Path $type 'MEMORY.md') ('- TYPE-MARKER ' + ('z' * 9000))
    Invoke-SessionStartCase 'type memory over the line - names it' $adopter -Part TypeMemory -MemoryRoot $memory -MustContain (Join-Path $type 'MEMORY.md') -MustNotContain 'TYPE-MARKER'
    Invoke-SessionStartCase 'type memory part - no match is silent' $adopter -Part TypeMemory -MemoryRoot $stranger -MustBeSilent
}
finally {
    foreach ($d in @($adopter, $stranger)) { Remove-SmokePath $d }
}

Write-Host '--- guard-docs (TASK-FLOW 57 item E) ---'
$docsRepo = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-docs-' + [guid]::NewGuid().ToString('N'))
try {
    Ensure-SmokeDir (Join-Path $docsRepo 'PLAN')
    Write-SmokeUtf8 (Join-Path $docsRepo '.sza-profile.json') '{"version":"1","projectName":"d","publishedDocs":{"paths":["site/"],"scripts":["tools/shot.ps1"]}}'
    function Docs-Payload([string]$tool, [hashtable]$in) { @{ tool_name = $tool; tool_input = $in; cwd = $docsRepo } | ConvertTo-Json -Compress -Depth 5 }
    Invoke-Case 'published page edit - refused'    'guard-docs.ps1' (Docs-Payload 'Edit' @{ file_path = (Join-Path $docsRepo 'site/a.html') }) 2 -MustContain 'Release note'
    Invoke-Case 'source edit - allowed'            'guard-docs.ps1' (Docs-Payload 'Edit' @{ file_path = (Join-Path $docsRepo 'src/a.cs') }) 0 -MustBeSilent
    Invoke-Case 'picture script run - refused'     'guard-docs.ps1' (Docs-Payload 'PowerShell' @{ command = 'pwsh -File tools/shot.ps1' }) 2
    Invoke-Case 'reading a published page'         'guard-docs.ps1' (Docs-Payload 'Bash' @{ command = 'cat site/a.html' }) 0 -MustBeSilent

    Ensure-SmokeDir (Join-Path $docsRepo 'site')
    Write-SmokeUtf8 (Join-Path $docsRepo 'site/a.html') 'a'
    $page = Join-Path $docsRepo 'site/a.html'
    $code = Join-Path $docsRepo 'src/a.cs'
    $wt = 'mcp__filedo__write_text'
    $rt = 'mcp__filedo__replace_text'
    $pairs = @(@{ old = 'a'; new = 'b' })
    Invoke-Case 'write_text published - refused'        'guard-docs.ps1' (Docs-Payload $wt @{ path = $page; text = 'x' }) 2 -MustContain 'Release note'
    Invoke-Case 'write_text relative - refused'         'guard-docs.ps1' (Docs-Payload $wt @{ path = 'site/b.html'; text = 'x' }) 2
    Invoke-Case 'write_text source - allowed'           'guard-docs.ps1' (Docs-Payload $wt @{ path = $code; text = 'x' }) 0 -MustBeSilent
    Invoke-Case 'write_text writes, one page - refused' 'guard-docs.ps1' (Docs-Payload $wt @{ writes = @(@{ path = $code; text = 'x' }, @{ path = $page; text = 'x' }) }) 2
    Invoke-Case 'write_text writes, sources - allowed'  'guard-docs.ps1' (Docs-Payload $wt @{ writes = @(@{ path = $code; text = 'x' }) }) 0 -MustBeSilent
    Invoke-Case 'write_text on a host - allowed'        'guard-docs.ps1' (Docs-Payload $wt @{ host = 'BOX1'; path = $page; text = 'x' }) 0 -MustBeSilent
    Invoke-Case 'replace_text published - refused'      'guard-docs.ps1' (Docs-Payload $rt @{ paths = @($code, $page); pairs = $pairs }) 2 -MustContain 'Release note'
    Invoke-Case 'replace_text wildcard - refused'       'guard-docs.ps1' (Docs-Payload $rt @{ paths = @('site/*.html'); pairs = $pairs }) 2
    Invoke-Case 'replace_text source - allowed'         'guard-docs.ps1' (Docs-Payload $rt @{ paths = @($code); pairs = $pairs }) 0 -MustBeSilent
    Invoke-Case 'replace_text dry run - allowed'        'guard-docs.ps1' (Docs-Payload $rt @{ paths = @($page); pairs = $pairs; 'dry-run' = $true }) 0 -MustBeSilent
    Invoke-Case 'replace_text on a host - allowed'      'guard-docs.ps1' (Docs-Payload $rt @{ host = 'BOX1'; paths = @($page); pairs = $pairs }) 0 -MustBeSilent

    $docsRu = Join-Path $docsRepo 'репо Ж'
    Ensure-SmokeDir $docsRu
    Write-SmokeUtf8 (Join-Path $docsRu '.sza-profile.json') '{"version":"1","projectName":"r","publishedDocs":{"paths":["guide/"]}}'
    Invoke-In866 {
        Invoke-Case '866: Edit in a Cyrillic folder - refused'       'guard-docs.ps1' (Docs-Payload 'Edit' @{ file_path = (Join-Path $docsRu 'guide/a.md') }) 2
        Invoke-Case '866: write_text in a Cyrillic folder - refused' 'guard-docs.ps1' (Docs-Payload $wt @{ path = (Join-Path $docsRu 'guide/a.md'); text = 'x' }) 2
    }
}
finally { Remove-SmokePath $docsRepo }

Write-Host '--- guard-domain-scope (TASK-FLOW 0.89 section 64 item E) ---'
$domRepo = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-dom-' + [guid]::NewGuid().ToString('N'))
$prevDomAllowed = $env:SZA_PASS_ALLOWED_DOMAINS
$prevDomTicket = $env:SZA_PASS_TICKET
$prevDomRoot = $env:SZA_PROJECT_ROOT
try {
    foreach ($d in @((Join-Path $domRepo 'a'), (Join-Path $domRepo 'b'), (Join-Path $domRepo 'PLAN'))) { Ensure-SmokeDir $d }
    Write-SmokeUtf8 (Join-Path $domRepo '.sza-profile.json') '{"version":"1","projectName":"d","locks":{"domains":[{"name":"Code.A","type":"Code","rank":1},{"name":"Code.B","type":"Code","rank":2}],"pathRules":[{"pattern":"^a/","domain":"Code.A"},{"pattern":"^b/","domain":"Code.B"}]}}'
    $env:SZA_PROJECT_ROOT = $domRepo
    $env:SZA_PASS_TICKET = $null
    function Dom-ClaudePayload([string]$tool, [string]$path) { @{ tool_name = $tool; tool_input = @{ file_path = $path } } | ConvertTo-Json -Compress -Depth 4 }
    function Dom-AgyPayload([string]$tool, [string]$path) { @{ toolCall = @{ name = $tool; args = @{ Path = $path } } } | ConvertTo-Json -Compress -Depth 4 }
    $env:SZA_PASS_ALLOWED_DOMAINS = $null
    Invoke-Case 'domain-scope: Claude unset allowed'  'guard-domain-scope.ps1' (Dom-ClaudePayload 'Edit' (Join-Path $domRepo 'b/x.cs')) 0 -MustBeSilent
    Invoke-Case 'domain-scope: Agy unset allowed'     'guard-domain-scope.ps1' (Dom-AgyPayload 'edit_file' (Join-Path $domRepo 'b/x.cs')) 0 -MustBeSilent
    $env:SZA_PASS_ALLOWED_DOMAINS = 'Code.A'
    Invoke-Case 'domain-scope: Claude in-scope'       'guard-domain-scope.ps1' (Dom-ClaudePayload 'Edit' (Join-Path $domRepo 'a/x.cs')) 0 -MustBeSilent
    Invoke-Case 'domain-scope: Agy in-scope'          'guard-domain-scope.ps1' (Dom-AgyPayload 'write_file' (Join-Path $domRepo 'a/x.cs')) 0 -MustBeSilent
    Invoke-Case 'domain-scope: Claude deny'           'guard-domain-scope.ps1' (Dom-ClaudePayload 'Write' (Join-Path $domRepo 'b/x.cs')) 2 -MustContain 'REFUSED (sza domain scope)'
    Invoke-Case 'domain-scope: Agy deny'              'guard-domain-scope.ps1' (Dom-AgyPayload 'edit_file' (Join-Path $domRepo 'b/x.cs')) 2 -MustContain 'REFUSED (sza domain scope)'
    Invoke-Case 'domain-scope: Claude exempt PLAN/'   'guard-domain-scope.ps1' (Dom-ClaudePayload 'Edit' (Join-Path $domRepo 'PLAN/t.md')) 0 -MustBeSilent
    Invoke-Case 'domain-scope: Agy exempt PLAN/'      'guard-domain-scope.ps1' (Dom-AgyPayload 'write_file' (Join-Path $domRepo 'PLAN/t.md')) 0 -MustBeSilent

    function Dom-FileDoPayload([string]$tool, [hashtable]$in) { @{ tool_name = "mcp__filedo__$tool"; tool_input = $in; cwd = $domRepo } | ConvertTo-Json -Compress -Depth 5 }
    $inA = Join-Path $domRepo 'a/x.cs'
    $inB = Join-Path $domRepo 'b/x.cs'
    Write-SmokeUtf8 $inB 'x'
    $pairs = @(@{ old = 'x'; new = 'y' })
    Invoke-Case 'domain-scope: write_text in-scope'        'guard-domain-scope.ps1' (Dom-FileDoPayload 'write_text' @{ path = $inA; text = 'x' }) 0 -MustBeSilent
    Invoke-Case 'domain-scope: write_text deny'            'guard-domain-scope.ps1' (Dom-FileDoPayload 'write_text' @{ path = 'b/x.cs'; text = 'x' }) 2 -MustContain 'REFUSED (sza domain scope)'
    Invoke-Case 'domain-scope: writes in-scope'            'guard-domain-scope.ps1' (Dom-FileDoPayload 'write_text' @{ writes = @(@{ path = $inA; text = 'x' }) }) 0 -MustBeSilent
    Invoke-Case 'domain-scope: writes, one outside'        'guard-domain-scope.ps1' (Dom-FileDoPayload 'write_text' @{ writes = @(@{ path = $inA; text = 'x' }, @{ path = $inB; text = 'x' }) }) 2 -MustContain 'b/x.cs'
    Invoke-Case 'domain-scope: replace_text in-scope'      'guard-domain-scope.ps1' (Dom-FileDoPayload 'replace_text' @{ paths = @($inA); pairs = $pairs }) 0 -MustBeSilent
    Invoke-Case 'domain-scope: replace_text deny'          'guard-domain-scope.ps1' (Dom-FileDoPayload 'replace_text' @{ paths = @($inA, $inB); pairs = $pairs }) 2 -MustContain 'b/x.cs'
    Invoke-Case 'domain-scope: replace_text wildcard deny' 'guard-domain-scope.ps1' (Dom-FileDoPayload 'replace_text' @{ paths = @('?/x.cs'); pairs = $pairs }) 2 -MustContain 'b/x.cs'
    Invoke-Case 'domain-scope: replace_text dry run'       'guard-domain-scope.ps1' (Dom-FileDoPayload 'replace_text' @{ paths = @($inB); pairs = $pairs; 'dry-run' = $true }) 0 -MustBeSilent
    Invoke-Case 'domain-scope: FileDO on a host'           'guard-domain-scope.ps1' (Dom-FileDoPayload 'write_text' @{ host = 'BOX1'; path = $inB; text = 'x' }) 0 -MustBeSilent

    $domRu = Join-Path $domRepo 'репо Ж'
    Ensure-SmokeDir $domRu
    Write-SmokeUtf8 (Join-Path $domRu '.sza-profile.json') (Read-SmokeUtf8 (Join-Path $domRepo '.sza-profile.json'))
    $env:SZA_PROJECT_ROOT = $domRu
    Invoke-In866 {
        Invoke-Case '866: domain-scope, Cyrillic folder - refused' 'guard-domain-scope.ps1' (Dom-FileDoPayload 'write_text' @{ path = (Join-Path $domRu 'b/x.cs'); text = 'x' }) 2 -MustContain 'b/x.cs'
        Invoke-Case '866: domain-scope, Cyrillic folder - allowed' 'guard-domain-scope.ps1' (Dom-FileDoPayload 'write_text' @{ path = (Join-Path $domRu 'a/x.cs'); text = 'x' }) 0 -MustBeSilent
    }
}
finally {
    if ($null -eq $prevDomAllowed) { Remove-Item Env:SZA_PASS_ALLOWED_DOMAINS -ErrorAction SilentlyContinue } else { $env:SZA_PASS_ALLOWED_DOMAINS = $prevDomAllowed }
    if ($null -eq $prevDomTicket) { Remove-Item Env:SZA_PASS_TICKET -ErrorAction SilentlyContinue } else { $env:SZA_PASS_TICKET = $prevDomTicket }
    if ($null -eq $prevDomRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $prevDomRoot }
    Remove-SmokePath $domRepo
}

Write-Host '--- guard-rules-budget (canon AI_USAGE.md sections 4 and 5) ---'
function Write-Payload([string]$path, [string]$content) {
    return (@{ tool_name = 'Write'; tool_input = @{ file_path = $path; content = $content } } | ConvertTo-Json -Compress)
}
function Edit-Payload([string]$path, [string]$old, [string]$new, [bool]$replaceAll = $false) {
    $ti = @{ file_path = $path; old_string = $old; new_string = $new }
    if ($replaceAll) { $ti['replace_all'] = $true }
    return (@{ tool_name = 'Edit'; tool_input = $ti } | ConvertTo-Json -Compress)
}

$budgetAdopter = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-budget-adopter-' + [guid]::NewGuid().ToString('N'))
$budgetStranger = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-budget-stranger-' + [guid]::NewGuid().ToString('N'))
$budgetClaude = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-budget-claude-' + [guid]::NewGuid().ToString('N'))
try {
    foreach ($d in @(
        $budgetAdopter,
        (Join-Path $budgetAdopter 'memory'),
        $budgetStranger,
        (Join-Path $budgetStranger '.git'),
        (Join-Path $budgetClaude '.claude/projects/p--demo/memory')
    )) { Ensure-SmokeDir $d }

    Write-SmokeUtf8 (Join-Path $budgetAdopter '.sza-canon.json') '{"canon":{"model":"reference"}}'

    $claudeMd = Join-Path $budgetAdopter 'CLAUDE.md'
    $agentsMd = Join-Path $budgetAdopter 'AGENTS.md'
    $geminiMd = Join-Path $budgetAdopter 'GEMINI.md'
    $repoMem = Join-Path $budgetAdopter 'memory/MEMORY.md'
    $claudeMem = Join-Path $budgetClaude '.claude/projects/p--demo/memory/MEMORY.md'
    $strangerClaude = Join-Path $budgetStranger 'CLAUDE.md'

    $s5k = 'a' * 5000
    $s9k = 'm' * 9000
    $s25k = 'b' * 25000
    $s41k = 'c' * 41000

    Write-SmokeUtf8 $claudeMd ('x' * 1000)
    Invoke-Case 'CLAUDE.md > 40k in adopter - refused'    'guard-rules-budget.ps1' (Write-Payload $claudeMd $s41k) 2
    Invoke-Case 'AGENTS.md > 40k in adopter - refused'    'guard-rules-budget.ps1' (Write-Payload $agentsMd $s41k) 2
    Invoke-Case 'GEMINI.md > 40k in adopter - refused'    'guard-rules-budget.ps1' (Write-Payload $geminiMd $s41k) 2
    Invoke-Case 'CLAUDE.md > 20k in adopter - warns'      'guard-rules-budget.ps1' (Write-Payload $claudeMd $s25k) 0 -MustContain 'over the 20000 budget'
    Invoke-Case 'CLAUDE.md <= 20k in adopter - silent'    'guard-rules-budget.ps1' (Write-Payload $claudeMd $s5k)  0 -MustBeSilent

    # A file already above the hard limit can still be shrunk.
    Write-SmokeUtf8 $claudeMd ('y' * 45000)
    Invoke-Case 'CLAUDE.md shrink past 40k - allowed'     'guard-rules-budget.ps1' (Write-Payload $claudeMd $s41k) 0 -MustBeSilent

    # Edit with replace_all counts every match when projecting final length.
    Write-SmokeUtf8 $claudeMd (('TOK' * 100) + ('z' * 39600))
    Invoke-Case 'Edit replace_all pushing > 40k - refused' 'guard-rules-budget.ps1' (Edit-Payload $claudeMd 'TOK' 'LONGTOKEN' $true) 2

    # Non-adopter (no .sza-canon.json) is untouched.
    Invoke-Case 'CLAUDE.md > 40k in non-adopter - silent' 'guard-rules-budget.ps1' (Write-Payload $strangerClaude $s41k) 0 -MustBeSilent

    function FileDo-Payload([string]$tool, [hashtable]$in) { @{ tool_name = "mcp__filedo__$tool"; tool_input = $in; cwd = $budgetAdopter } | ConvertTo-Json -Compress -Depth 5 }
    function Wt([hashtable]$in) { FileDo-Payload 'write_text' $in }
    function Rt([string]$path, [string]$old, [string]$new, [hashtable]$more = @{}) {
        FileDo-Payload 'replace_text' (@{ paths = @($path); pairs = @(@{ old = $old; new = $new; expect = 'all' }) } + $more)
    }
    $refused = 'REFUSED (sza rules budget)'
    $b41k = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($s41k))
    Write-SmokeUtf8 $claudeMd ('x' * 1000)
    Invoke-Case 'write_text > 40k - refused'          'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; text = $s41k; mode = 'replace' }) 2 -MustContain $refused
    Invoke-Case 'write_text relative > 40k - refused' 'guard-rules-budget.ps1' (Wt @{ path = 'CLAUDE.md'; text = $s41k; mode = 'replace' }) 2
    Invoke-Case 'write_text base64 > 40k - refused'   'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; base64 = $b41k; mode = 'replace' }) 2
    Invoke-Case 'write_text <= 20k - silent'          'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; text = $s5k; mode = 'replace' }) 0 -MustBeSilent
    Invoke-Case 'write_text > 20k - warns'            'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; text = $s25k; mode = 'replace' }) 0 -MustContain 'over the 20000 budget'
    Invoke-Case 'write_text writes, one > 40k'        'guard-rules-budget.ps1' (Wt @{ writes = @(@{ path = $repoMem; text = 'x'; mode = 'replace' }, @{ path = $agentsMd; text = $s41k }) }) 2 -MustContain 'AGENTS.md'
    Invoke-Case 'write_text writes, small - silent'   'guard-rules-budget.ps1' (Wt @{ writes = @(@{ path = $agentsMd; text = $s5k }) }) 0 -MustBeSilent
    Invoke-Case 'write_text on a host - silent'       'guard-rules-budget.ps1' (Wt @{ host = 'BOX1'; path = $claudeMd; text = $s41k }) 0 -MustBeSilent
    Invoke-Case 'write_text memory > 8k - warns'      'guard-rules-budget.ps1' (Wt @{ path = $claudeMem; text = $s9k }) 0 -MustContain 'sza memory budget'
    Write-SmokeUtf8 $claudeMd ('x' * 39000)
    Invoke-Case 'write_text append past 40k - refused' 'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; text = $s5k; mode = 'append' }) 2
    Invoke-Case 'write_text append under 40k - warns'  'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; text = 'one line'; mode = 'append' }) 0 -MustContain 'over the 20000 budget'

    Write-SmokeUtf8 $claudeMd (('TOK' * 100) + ('z' * 39600))
    Invoke-Case 'replace_text pushing > 40k - refused' 'guard-rules-budget.ps1' (Rt $claudeMd 'TOK' 'LONGTOKEN') 2 -MustContain $refused
    Invoke-Case 'replace_text regex > 40k - refused'   'guard-rules-budget.ps1' (Rt $claudeMd '(T)(OK)' '$1$2$2$2$2' @{ regex = $true }) 2
    Invoke-Case 'replace_text wildcard - refused'      'guard-rules-budget.ps1' (Rt (Join-Path $budgetAdopter 'CLAUDE.m?') 'TOK' 'LONGTOKEN') 2
    Invoke-Case 'replace_text shrink - allowed'        'guard-rules-budget.ps1' (Rt $claudeMd 'TOK' 'T') 0 -MustBeSilent
    Invoke-Case 'replace_text dry run - silent'        'guard-rules-budget.ps1' (Rt $claudeMd 'TOK' 'LONGTOKEN' @{ 'dry-run' = $true }) 0 -MustBeSilent
    Invoke-Case 'replace_text on a host - silent'      'guard-rules-budget.ps1' (Rt $claudeMd 'TOK' 'LONGTOKEN' @{ host = 'BOX1' }) 0 -MustBeSilent
    # 39,998 characters in CRLF lines: the added line break is written as CRLF too.
    Write-SmokeUtf8 $claudeMd (('a' + "`r`n") + ('z' * 39995))
    Invoke-Case 'replace_text CRLF break > 40k - refused' 'guard-rules-budget.ps1' (Rt $claudeMd "a`n" "a`nb`n") 2 -MustContain '40001'

    # line-endings changes the size on disk: crlf adds one character per line, auto follows the file.
    $lines100 = "q`n" * 100
    Invoke-Case 'write_text crlf > 40k - refused' 'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; text = ("q`n" * 15000); mode = 'replace'; 'line-endings' = 'crlf' }) 2 -MustContain '45000'
    Write-SmokeUtf8 $claudeMd (('a' + "`r`n") + ('z' * 39777))
    Invoke-Case 'write_text append, auto on CRLF - refused' 'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; text = $lines100; mode = 'append'; 'line-endings' = 'auto' }) 2 -MustContain '40080'
    Write-SmokeUtf8 $claudeMd (('a' + "`n") + ('z' * 39778))
    Invoke-Case 'write_text append, auto on LF - warns'     'guard-rules-budget.ps1' (Wt @{ path = $claudeMd; text = $lines100; mode = 'append'; 'line-endings' = 'auto' }) 0 -MustContain '39980'

    Write-SmokeUtf8 $claudeMd ('Правило - раз.' + ('z' * 39000))
    Invoke-In866 {
        Invoke-Case '866: replace_text by a Cyrillic anchor > 40k - refused' 'guard-rules-budget.ps1' (Rt $claudeMd 'Правило - раз.' ('Правило - раз.' + ('я' * 5000))) 2 -MustContain '44014'
        Invoke-Case '866: write_text, Cyrillic counted by character'         'guard-rules-budget.ps1' (Wt @{ path = $agentsMd; text = ('я' * 25000); mode = 'replace' }) 0 -MustContain '25000'
    }

    # Memory indexes warn over 8,000 characters and never refuse; shrinking stays silent.
    Invoke-Case '.claude memory MEMORY.md > 8k - warns'   'guard-rules-budget.ps1' (Write-Payload $claudeMem $s9k) 0 -MustContain 'sza memory budget'
    Invoke-Case 'repo memory/MEMORY.md > 8k - warns'      'guard-rules-budget.ps1' (Write-Payload $repoMem $s9k)   0 -MustContain 'sza memory budget'
    Write-SmokeUtf8 $repoMem ('m' * 9500)
    Invoke-Case 'repo memory/MEMORY.md shrink - silent'   'guard-rules-budget.ps1' (Write-Payload $repoMem $s9k)   0 -MustBeSilent

    # Escape hatch and malformed payload both fail open.
    $prevHooksOff = $env:SZA_HOOKS_OFF
    try {
        $env:SZA_HOOKS_OFF = '1'
        Write-SmokeUtf8 $claudeMd ('x' * 1000)
        Invoke-Case 'SZA_HOOKS_OFF=1 - allows > 40k'      'guard-rules-budget.ps1' (Write-Payload $claudeMd $s41k) 0 -MustBeSilent
    }
    finally {
        if ($null -eq $prevHooksOff) { Remove-Item Env:SZA_HOOKS_OFF -ErrorAction SilentlyContinue }
        else { $env:SZA_HOOKS_OFF = $prevHooksOff }
    }
    Invoke-Case 'budget guard malformed JSON - fails open' 'guard-rules-budget.ps1' '{not json' 0 -MustBeSilent
}
finally {
    foreach ($d in @($budgetAdopter, $budgetStranger, $budgetClaude)) {
        Remove-SmokePath $d
    }
}

Write-Host '--- nudge-own-programs (canon OWN_PROGRAMS_FIRST.md section 6) ---'
# The machine's own guard switches must not decide the verdicts: clear the process values and
# point the User-scope stand-in at a file that does not exist.
$prevUserEnvFile = $env:SZA_USER_ENV_FILE
$prevOwnGuard = $env:SZA_OWN_PROGRAMS_GUARD
$prevNoGuard = $env:SZA_NO_OWN_PROGRAMS_GUARD
$env:SZA_USER_ENV_FILE = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-no-user-scope-' + [guid]::NewGuid().ToString('N'))
$env:SZA_OWN_PROGRAMS_GUARD = $null
$env:SZA_NO_OWN_PROGRAMS_GUARD = $null
Invoke-Case 'cp -r - warns (exit 0)'                  'nudge-own-programs.ps1' (Bash-Payload 'cp -r src dst') 0 -MustContain 'filedo copy'
Invoke-Case 'sha256sum - warns (exit 0)'              'nudge-own-programs.ps1' (Bash-Payload 'sha256sum app.zip') 0 -MustContain 'filedo hash'
Invoke-Case 'tar -czf - warns (exit 0)'               'nudge-own-programs.ps1' (Bash-Payload 'tar -czf out.tar.gz dir') 0 -MustContain 'filedo backup'
Invoke-Case 'du -sh - warns (exit 0)'                 'nudge-own-programs.ps1' (Bash-Payload 'du -sh .') 0 -MustContain 'filedo sizes'
Invoke-Case 'rm -rf - warns (exit 0)'                 'nudge-own-programs.ps1' (Bash-Payload 'rm -rf tmp') 0 -MustContain 'filedo delete'
Invoke-Case 'mv - warns (exit 0)'                     'nudge-own-programs.ps1' (Bash-Payload 'mv a b') 0 -MustContain 'filedo move'
Invoke-Case 'sed -i - warns (exit 0)'                 'nudge-own-programs.ps1' (Bash-Payload "sed -i 's/a/b/' f") 0 -MustContain 'filedo replace-text'
Invoke-Case 'sleep - warns (exit 0)'                  'nudge-own-programs.ps1' (Bash-Payload 'sleep 3') 0 -MustContain 'filedo wait'
Invoke-Case 'tasklist - warns (exit 0)'               'nudge-own-programs.ps1' (Bash-Payload 'tasklist') 0 -MustContain 'filedo query'
Invoke-Case 'pwsh Get-Process - warns (exit 0)'       'nudge-own-programs.ps1' (Bash-Payload 'pwsh -NoProfile -Command "Get-Process"') 0 -MustContain 'filedo query'
Invoke-Case 'CopyFromScreen - warns (exit 0)'         'nudge-own-programs.ps1' (Bash-Payload 'pwsh -NoProfile -Command "$g.CopyFromScreen(0,0,0,0,$sz)"') 0 -MustContain 'CyrFlip.exe screenshot'
Invoke-Case 'System.Windows.Automation - warns'       'nudge-own-programs.ps1' (Bash-Payload 'pwsh -NoProfile -Command "[System.Windows.Automation.AutomationElement]::RootElement"') 0 -MustContain 'CyrFlip.exe window read'
Invoke-Case 'ffmpeg gdigrab - warns (exit 0)'         'nudge-own-programs.ps1' (Bash-Payload 'ffmpeg -f gdigrab -i desktop out.mp4') 0 -MustContain 'CyrFlip.exe screenshot'
Invoke-Case 'CyrFlip screenshot - silent'             'nudge-own-programs.ps1' (Bash-Payload 'CyrFlip.exe screenshot window --window-title Demo --out a.png') 0 -MustBeSilent
Invoke-Case 'filedo copy - silent'                    'nudge-own-programs.ps1' (Bash-Payload 'filedo copy src dst') 0 -MustBeSilent
Invoke-Case 'filedo query system - silent'            'nudge-own-programs.ps1' (Bash-Payload 'filedo query system --json') 0 -MustBeSilent
Invoke-Case 'git rm - silent'                         'nudge-own-programs.ps1' (Bash-Payload 'git rm a.txt') 0 -MustBeSilent
Invoke-Case 'cp inside quotes - silent'               'nudge-own-programs.ps1' (Bash-Payload 'echo "cp a b"') 0 -MustBeSilent
Invoke-Case 'git status - silent'                     'nudge-own-programs.ps1' (Bash-Payload 'git status') 0 -MustBeSilent
$prevOwnOff = $env:SZA_NO_OWN_PROGRAMS_NUDGE
$prevPath = $env:PATH
$guardSmokeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-guard-smoke-' + [guid]::NewGuid().ToString('N'))
try {
    $env:SZA_NO_OWN_PROGRAMS_NUDGE = '1'
    $env:SZA_OWN_PROGRAMS_GUARD = $null
    Invoke-Case 'SZA_NO_OWN_PROGRAMS_NUDGE=1 - silent' 'nudge-own-programs.ps1' (Bash-Payload 'cp -r src dst') 0 -MustBeSilent

    $guardSmokeBin = Join-Path $guardSmokeRoot 'bin'
    $guardSmokeEmpty = Join-Path $guardSmokeRoot 'empty'
    foreach ($d in @($guardSmokeBin, $guardSmokeEmpty, (Join-Path $guardSmokeRoot 'pilot'))) { Ensure-SmokeDir $d }
    Write-SmokeUtf8 (Join-Path $guardSmokeBin 'filedo.exe') ''
    Write-SmokeUtf8 (Join-Path $guardSmokeRoot 'pilot/.sza-profile.json') '{"ownProgramsGuard":true}'
    $env:SZA_NO_OWN_PROGRAMS_NUDGE = $null
    $env:PATH = $guardSmokeBin
    $env:SZA_OWN_PROGRAMS_GUARD = '1'
    Invoke-Case 'guard: du -sh refused (exit 2)'          'nudge-own-programs.ps1' (Bash-Payload 'du -sh .') 2 -MustContain 'filedo sizes <dir> --json'
    Invoke-Case 'guard: find -name refused (exit 2)'      'nudge-own-programs.ps1' (Bash-Payload 'find . -name "*.cs"') 2 -MustContain 'filedo list <dir> --name <glob> --type all --json'
    Invoke-Case 'guard: Security log allowed'             'nudge-own-programs.ps1' (Bash-Payload 'pwsh -NoProfile -Command "Get-WinEvent -LogName Security -MaxEvents 5"') 0 -MustBeSilent
    Invoke-Case 'guard: HKLM hive allowed'                'nudge-own-programs.ps1' (Bash-Payload 'pwsh -NoProfile -Command "Get-ChildItem HKLM:\SOFTWARE -Recurse"') 0 -MustBeSilent
    Invoke-Case 'guard: Get-VM allowed'                   'nudge-own-programs.ps1' (Bash-Payload 'pwsh -NoProfile -Command "Get-VM"') 0 -MustBeSilent
    Invoke-Case 'guard: fallback env allowed'             'nudge-own-programs.ps1' (Bash-Payload 'SZA_OWN_PROGRAMS_FALLBACK=refused du -sh .') 0 -MustContain 'filedo sizes'
    $stageRun = 'pwsh -NoProfile -File P:/canon/tools/harness/devices/windows-stage.ps1 run -Work kit -Hold -Command '
    Invoke-Case 'guard: stage -Command Get-WinEvent allowed' 'nudge-own-programs.ps1' (Bash-Payload ($stageRun + '"Get-WinEvent -FilterHashtable @{LogName=''Application'';ProviderName=''.NET Runtime''} -MaxEvents 1"')) 0 -MustBeSilent
    Invoke-Case 'guard: stage -Command CIM and list allowed' 'nudge-own-programs.ps1' (Bash-Payload ($stageRun + '"Get-CimInstance Win32_Process; Get-ChildItem state -Recurse -File"')) 0 -MustBeSilent
    Invoke-Case 'guard: command after stage run refused'  'nudge-own-programs.ps1' (Bash-Payload ($stageRun + '"x"; Get-ChildItem PLAN -Recurse -Filter y')) 2 -MustContain 'filedo'
    Ensure-SmokeDir (Join-Path $guardSmokeRoot 'reads')
    $readProfile = Join-Path $guardSmokeRoot 'reads/.sza-profile.json'
    Write-SmokeUtf8 $readProfile '{"ownProgramsGuard":true,"ownProgramsGuardPilot":true}'
    $env:SZA_OWN_PROGRAMS_GUARD = $null
    function ReadPayload([string]$c) { @{ tool_name = 'PowerShell'; cwd = (Join-Path $guardSmokeRoot 'reads'); tool_input = @{ command = $c } } | ConvertTo-Json -Compress }
    foreach ($c in @(
        'Get-Content -Raw "temp/a/preamble.txt"; "====="; Get-Content -Raw PLAN/a.md',
        '(Get-Content cmd/a.go)[780..1230] -join "`n"',
        '$h=Get-Content cmd/a.go; $h[0..460] -join "`n"',
        'gc -TotalCount 6 a.md',
        'Get-Content a.log | Select-Object -Last 20')) {
        Invoke-Case "guard: read refused: $c" 'nudge-own-programs.ps1' (ReadPayload $c) 2 -MustContain 'filedo read-text'
    }
    foreach ($c in @(
        'Get-Content $path -Raw',
        'Get-Content a.json | ConvertFrom-Json',
        '$h = Get-Content a.txt; $h.Count',
        'Get-Content a.bin -AsByteStream',
        'Get-Content a.log # filedo: refused locked')) {
        Invoke-Case "guard: read allowed: $c" 'nudge-own-programs.ps1' (ReadPayload $c) 0
    }
    Write-SmokeUtf8 $readProfile '{"ownProgramsGuard":true}'
    Invoke-Case 'guard: read refused outside pilot' 'nudge-own-programs.ps1' (ReadPayload 'Get-Content a.md') 2 -MustContain 'filedo read-text'
    Invoke-Case 'guard: shell search refused' 'nudge-own-programs.ps1' (ReadPayload 'rg -n foo src/') 2 -MustContain 'filedo find-text'
    Invoke-Case 'guard: pipeline filter allowed' 'nudge-own-programs.ps1' (ReadPayload 'git log | grep foo') 0
    $pilotPayload =(@{ tool_name = 'Bash'; cwd = (Join-Path $guardSmokeRoot 'pilot'); tool_input = @{ command = 'du -sh .' } } | ConvertTo-Json -Compress)
    Invoke-Case 'guard: pilot profile refused (exit 2)'   'nudge-own-programs.ps1' $pilotPayload 2 -MustContain 'filedo sizes <dir> --json'
    $env:PATH = $guardSmokeEmpty
    Invoke-Case 'guard: filedo absent allowed'            'nudge-own-programs.ps1' $pilotPayload 0 -MustBeSilent
    $env:PATH = $guardSmokeBin
    $env:SZA_NO_OWN_PROGRAMS_GUARD = '1'
    Invoke-Case 'guard: global off overrides pilot'       'nudge-own-programs.ps1' $pilotPayload 0 -MustContain 'filedo sizes'
}
finally {
    if ($null -eq $prevOwnOff) { Remove-Item Env:SZA_NO_OWN_PROGRAMS_NUDGE -ErrorAction SilentlyContinue }
    else { $env:SZA_NO_OWN_PROGRAMS_NUDGE = $prevOwnOff }
    if ($null -eq $prevOwnGuard) { Remove-Item Env:SZA_OWN_PROGRAMS_GUARD -ErrorAction SilentlyContinue }
    else { $env:SZA_OWN_PROGRAMS_GUARD = $prevOwnGuard }
    if ($null -eq $prevNoGuard) { Remove-Item Env:SZA_NO_OWN_PROGRAMS_GUARD -ErrorAction SilentlyContinue }
    else { $env:SZA_NO_OWN_PROGRAMS_GUARD = $prevNoGuard }
    $env:PATH = $prevPath
    $env:SZA_USER_ENV_FILE = $prevUserEnvFile
    Remove-SmokePath $guardSmokeRoot
}

Write-Host '--- guard-agent-messages & on-stop-agent-messages (AGENT-MESSAGES 0.1) ---'
$amSmokeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('sza-am-smoke-' + [guid]::NewGuid().ToString('N'))
$amSavedEnv = @{}
foreach ($n in @('SZA_AGENT_MESSAGES_DIR', 'SZA_AGENT_ID', 'SZA_PROJECT_KEY', 'SZA_PASS_TICKET', 'SZA_HOOKS_OFF', 'SZA_NO_AGENT_MESSAGES_HOOK', 'FILEDO_STATE_DIR')) {
    $amSavedEnv[$n] = [Environment]::GetEnvironmentVariable($n)
}
try {
    $amSmokeRepo = Join-Path $amSmokeRoot 'repo'
    $amSmokeStore = Join-Path $amSmokeRoot 'store'
    foreach ($d in @($amSmokeRepo, (Join-Path $amSmokeStore 'messages'), (Join-Path $amSmokeStore 'acks'))) { Ensure-SmokeDir $d }
    Write-SmokeUtf8 (Join-Path $amSmokeRepo '.sza-profile.json') '{"version":"1","projectName":"smoke-proj","envPrefix":"SZA"}'

    $env:SZA_AGENT_MESSAGES_DIR = $amSmokeStore
    $env:SZA_AGENT_ID = 'smoke-agent-1'
    $env:SZA_PROJECT_KEY = 'smoke-proj'
    $env:SZA_PASS_TICKET = 'SMK-0001'
    $env:SZA_HOOKS_OFF = $null
    $env:SZA_NO_AGENT_MESSAGES_HOOK = $null
    $env:FILEDO_STATE_DIR = $null

    $amEditPayload = (@{ tool_name = 'Edit'; cwd = $amSmokeRepo; tool_input = @{ file_path = (Join-Path $amSmokeRepo 'a.txt'); old_string = 'a'; new_string = 'b' } } | ConvertTo-Json -Compress)
    $amCleanPayload = (@{ tool_name = 'Bash'; cwd = $amSmokeRepo; tool_input = @{ command = 'filedo agents read --json' } } | ConvertTo-Json -Compress)
    $amStopPayload = (@{ cwd = $amSmokeRepo } | ConvertTo-Json -Compress)

    Invoke-Case 'am: empty store allows silently'           'guard-agent-messages.ps1'   $amEditPayload  0 -MustBeSilent

    $amNow = [DateTime]::UtcNow
    $amStamp = $amNow.ToString('yyyyMMddTHHmmssfff') + 'Z'
    $amAt = $amNow.AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')

    $amStopBody = (@{ schema = 1; id = 'smk-stop-1'; at = $amAt; kind = 'stop'; target = @{ type = 'project'; value = 'smoke-proj' }; sender = @{ id = 'sender-1'; name = 'beacon' }; authority = 'agent'; text = 'Stop editing.' } | ConvertTo-Json -Depth 5 -Compress)
    $amStopFile = Join-Path (Join-Path $amSmokeStore 'messages') "${amStamp}_stop_project_smoke-proj_smk-stop-1.json"
    Write-SmokeUtf8 $amStopFile $amStopBody
    Invoke-Case 'am: active stop refuses Edit (exit 2)'     'guard-agent-messages.ps1'   $amEditPayload  2 -MustContain 'REFUSED'
    Invoke-Case 'am: stop allows clean-stop agents read'    'guard-agent-messages.ps1'   $amCleanPayload 0 -MustBeSilent
    $env:SZA_NO_AGENT_MESSAGES_HOOK = '1'
    Invoke-Case 'am: SZA_NO_AGENT_MESSAGES_HOOK silences'   'guard-agent-messages.ps1'   $amEditPayload  0 -MustBeSilent
    $env:SZA_NO_AGENT_MESSAGES_HOOK = $null
    Remove-SmokePath $amStopFile

    $amInfoBody = (@{ schema = 1; id = 'smk-info-1'; at = $amAt; kind = 'info'; target = @{ type = 'agent'; value = 'smoke-agent-1' }; sender = @{ id = 'sender-1'; name = 'beacon' }; authority = 'agent'; text = 'Heads up.' } | ConvertTo-Json -Depth 5 -Compress)
    $amInfoFile = Join-Path (Join-Path $amSmokeStore 'messages') "${amStamp}_info_agent_smoke-agent-1_smk-info-1.json"
    Write-SmokeUtf8 $amInfoFile $amInfoBody
    Invoke-Case 'am: info emits once with notice'           'guard-agent-messages.ps1'   $amEditPayload  0 -MustContain 'sza agent messages'
    Invoke-Case 'am: info second call is silent'            'guard-agent-messages.ps1'   $amEditPayload  0 -MustBeSilent
    Remove-SmokePath $amInfoFile

    $amAttnBody = (@{ schema = 1; id = 'smk-attn-1'; at = $amAt; kind = 'attention'; target = @{ type = 'ticket'; value = 'SMK-0001' }; sender = @{ id = 'sender-1'; name = 'beacon' }; authority = 'agent'; text = 'Check log.' } | ConvertTo-Json -Depth 5 -Compress)
    $amAttnFile = Join-Path (Join-Path $amSmokeStore 'messages') "${amStamp}_attention_ticket_SMK-0001_smk-attn-1.json"
    Write-SmokeUtf8 $amAttnFile $amAttnBody
    Invoke-Case 'am: stop hook blocks once on unread'       'on-stop-agent-messages.ps1' $amStopPayload  0 -MustContain '"decision":"block"'
    Invoke-Case 'am: stop hook second call is silent'       'on-stop-agent-messages.ps1' $amStopPayload  0 -MustBeSilent

    Invoke-Case 'am: guard malformed JSON fails open'       'guard-agent-messages.ps1'   '{not json'     0 -MustBeSilent
    Invoke-Case 'am: stop malformed JSON fails open'        'on-stop-agent-messages.ps1' '{not json'     0 -MustBeSilent
}
finally {
    foreach ($n in $amSavedEnv.Keys) {
        if ($null -eq $amSavedEnv[$n]) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($n, $amSavedEnv[$n]) }
    }
    Remove-SmokePath $amSmokeRoot
}

Write-Host ''
if ($failures -gt 0) {
    Write-Error "smoke-hooks: $failures of $cases case(s) failed" -ErrorAction Continue
    exit 1
}
Write-Host "smoke-hooks: OK ($cases cases)"
exit 0
