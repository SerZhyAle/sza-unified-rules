---
name: app-commands
description: 'Discover and run a product CLI, also on another of the owner''s devices via the exchange server. Triggers: list commands, «какие команды есть у программы», «достань файл с SZAMEDIA», «расшарь папку».'
---

# Use a product's commands

Before driving a product's window or writing a one-off script around it, list its commands and use an
existing command when it does the requested work. For the portfolio-wide rule on preferring the owner's own
CLIs over system tools, the quick command table and gap recording, see
[OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md). This also applies when the product is in another
registered repository: the portfolio lister finds commands without opening that repository's source.

## Discover

From any directory, resolve the installed `sza` plugin root and list the registered products:

```powershell
$sza = if ($env:CLAUDE_PLUGIN_ROOT) { $env:CLAUDE_PLUGIN_ROOT } else {
    $cfg = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    $rec = "$cfg/plugins/installed_plugins.json"
    $cands = @()
    if (Test-Path -LiteralPath $rec) {
        $c = ((Get-Content -LiteralPath $rec -Raw | ConvertFrom-Json).plugins.'sza@sza-unified-rules' |
            Sort-Object lastUpdated -Descending | Select-Object -First 1).installPath
        if ($c -and (Test-Path -LiteralPath $c)) { $cands += $c }
    }
    $agy = Join-Path $HOME '.gemini/config/plugins/sza'
    if (Test-Path -LiteralPath $agy) {
        $t = (Get-Item -LiteralPath (Join-Path $agy 'tools') -ErrorAction SilentlyContinue).Target | Select-Object -First 1
        $a = if ($t) { Split-Path -Parent $t } else { $agy }
        if (Test-Path -LiteralPath $a) { $cands += $a }
    }
    $cands | Sort-Object {
        $v = Join-Path $_ 'CANON_VERSION'
        if (Test-Path -LiteralPath $v) { try { [version]((Get-Content -LiteralPath $v -Raw).Trim()) } catch { [version]'0.0.0.0' } } else { [version]'0.0.0.0' }
    } -Descending | Select-Object -First 1
}
if (-not $sza) { throw 'The sza plugin root is unavailable; locate the plugin checkout or cache.' }
pwsh -NoProfile -File "$sza/tools/harness/portfolio/app-commands-list.ps1"
```

Pass `-Project <repo-key>` to narrow the list, or `-Json` for data. `OK` lists each verb, summary,
risk and cold-start mode, followed by any `family` groups the manifest declares (with their help command,
summary and declared operations). A label `<repo-key>/<program>` identifies another program in the same
repository. `NONE` means no manifest, `INVALID` means a manifest could not be trusted, and `MISSING`
means the registered folder is absent; none of these says a running executable has no commands.

For a product, read its `docs/CLI.md` and `docs/cli-commands.json`; another program in the repository
has its own `docs/cli-commands.<program>.json`. Run the target executable's `commands --json` to see
its embedded manifest. For a window executable in PowerShell (such as `FastMediaSorterCompanion.exe`),
pipe the call (`| Out-String`) so PowerShell waits for stdout and preserves the exit code, or follow the
guide's console-companion instructions. If the lister or registry is
unavailable, inspect these interfaces directly. Use the command's synopsis, arguments, risk,
cold-start and response, rather than guessing from its name. To ask only whether a copy takes a command,
`can <command> [<option>..]` answers in one line where the product has it (exit 0 yes, 1 no; any other
exit: read `commands --json`). See APP-COMMANDS rules 13, 18 and 20, section 7 item R and section 18.

A remote-only manifest - no `exe`, every verb `remote` - belongs to a product with no command line (an
Android app): the lister shows its verbs, but there is no `docs/CLI.md` to read and nothing to run on this
machine. Another device of the account asks those verbs through `REMOTE-CONTROL` (rules 6 to 11), under the
grants the person set on the target.

## On another of the owner's devices

A request about another PC or phone of the owner (by its exchange name, such as `SZAMEDIA`) - fetch a log from
it, share a folder there, read its state - goes through the exchange server, not `ssh`, a remote shell or a copy
script ([OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md) §8 lists the commands and both recipes).

1. `fms-agent devices --json` - is the device online, and which command classes did its owner allow this agent.
2. `fms-agent commands <device> --json` - the verbs that copy accepts remotely; the device's answer wins over any
   manifest in a repository.
3. `fms-agent run <device> "<verb>" --args <json> [--out <file>] --json` - one verb; long or picture answers go to
   `--out`. A file comes back by asking the far side to `file send` it here (`"device exec"`, needs the `runs-code`
   grant); a folder is shared by `"share add"`, which the far PC confirms once.
4. Read the verdict: `not-permitted`, `declined`, `unavailable` and `unsupported` are reported to the owner with
   the setting the client names; never change grants or switches yourself, and never retry through `ssh`.

## Execute

- The running product wins when it disagrees with the repository manifest. `commands --json` reports
  the executable's own copy; an older first instance can still refuse a verb, so respect the actual
  response. Do not claim a command succeeded on a timeout or a refusal.
- For every risk other than `safe`, including a missing or unknown risk, the agent requires the person's
  setting to be on. The agent never enables it, through the UI, configuration, an alias or any other
  route. If it is off or cannot be established, leave it off and report what is needed. This agent
  policy also covers `forward: never` commands, which APP-COMMANDS section 7 item C.4 does not require
  a product to gate by the setting of rule 13.
- If there is no usable command for the requested work, use another appropriate method. A missing or
  invalid manifest is not permission to treat an unclassified command as `safe`.
- When calling FileDO or any registered product CLI hits an unexpected exit code, malformed JSON,
  process-vs-JSON `exitCode` mismatch, missing flag, path/quoting trap, or usability friction, log the exact
  command and output to `~/.claude/memory/own-programs-gaps.md`, recommend a concrete fix, and file a ticket
  on first sight after dedup (`spec-draft.ps1 -Project <key>` as `Draft` for both CLI defects and missing
  capabilities; see [OWN_PROGRAMS_FIRST.md](../../rules/OWN_PROGRAMS_FIRST.md) §4). Exchange commands go to
  the `fms-lite` queue (Share Manager, viewer) or `fms-web` (agent client, server); a missing remote verb or a
  limit of the shared wire shape (today: no direct remote file pull, the `device exec` answer cap) is also a
  contract proposal for `APP-COMMANDS`, `REMOTE-CONTROL` or `DEVICE-EXCHANGE`. Never work around it silently.
