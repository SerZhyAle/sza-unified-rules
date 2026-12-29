#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1471 / CANONR-1472: hooks/guard-lock-release.ps1 refuses a subagent's lock release without -Reason
    and ticket/device lease calls without -Holder (or SZA_TICKET_HOLDER / SZA_DEVICE_HOLDER).

.NOTES
    One real piped pwsh smoke case verifies stdin plumbing; the remaining matrix runs in-process via -PayloadJson.
    Exit codes: 0 all cases passed; 1 a case failed.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$guard = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'hooks\guard-lock-release.ps1'
$script:failed = 0
$cases = @(
    # Code locks (CANONR-1471)
    @{ name = 'subagent, code lock release without a reason'; agent = 'a1'; code = 2; piped = $true; command = 'pwsh -NoProfile -File "C:\h\locks\exit-code-lock.ps1"' }
    @{ name = 'subagent, code lock release naming its reason'; agent = 'a1'; code = 0; command = "pwsh -NoProfile -File C:\h\locks\exit-code-lock.ps1 -Reason 'S1 edit'" }
    @{ name = 'subagent, second call of a chain lacks -Reason'; agent = 'a1'; code = 2; command = "& './scripts/utils/exit-code-lock.ps1' -Reason x; ./scripts/utils/withdraw-lock-ticket.ps1 -Name Code" }
    @{ name = 'subagent, reading exit-code-lock is not a release'; agent = 'a1'; code = 0; command = 'Get-Content tools/harness/locks/exit-code-lock.ps1' }
    @{ name = 'main session, code lock release without a reason'; agent = ''; code = 0; command = 'pwsh -File scripts/utils/exit-code-lock.ps1' }

    # Ticket leases (CANONR-1472)
    @{ name = 'subagent, ticket-lease Claim without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Claim -Id CANONR-1472' }
    @{ name = 'subagent, ticket-lease Claim with -Holder'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Claim -Id CANONR-1472 -Holder subA' }
    @{ name = 'subagent, ticket-lease Claim with SZA_TICKET_HOLDER'; agent = 'a1'; code = 0; command = '$env:SZA_TICKET_HOLDER="subA"; pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Claim -Id CANONR-1472' }
    @{ name = 'subagent, ticket-lease Release without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Release -Id CANONR-1472' }
    @{ name = 'subagent, ticket-lease Release with -ExpectedSessionId allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Release -Id CANONR-1472 -ExpectedSessionId sess-1' }
    @{ name = 'subagent, ticket-lease Status without holder allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Status' }
    @{ name = 'subagent, spec-preamble without -Holder or -NoLease'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/spec_catalog/spec-preamble.ps1 -Id CANONR-1472' }
    @{ name = 'subagent, spec-preamble with -Holder allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/spec_catalog/spec-preamble.ps1 -Id CANONR-1472 -Holder subA' }
    @{ name = 'subagent, spec-preamble with -NoLease allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/spec_catalog/spec-preamble.ps1 -Id CANONR-1472 -NoLease' }
    @{ name = 'subagent, spec-next-preflight -Claim without -Holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/spec_catalog/spec-next-preflight.ps1 -Claim' }
    @{ name = 'subagent, spec-next-preflight -Claim with -Holder allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/spec_catalog/spec-next-preflight.ps1 -Claim -Holder subA' }
    @{ name = 'subagent, spec-next-preflight read-only allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/spec_catalog/spec-next-preflight.ps1 -NoDrift' }
    @{ name = 'main session, ticket-lease Claim without holder allowed'; agent = ''; code = 0; command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Claim -Id CANONR-1472' }

    # Device leases (CANONR-1472)
    @{ name = 'subagent, device-lease Claim without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Claim -Id avd:Pixel_9' }
    @{ name = 'subagent, device-lease Release -All without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Release -All' }
    @{ name = 'subagent, device-lease Rest without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Rest' }
    @{ name = 'subagent, device-lease Claim with -Holder allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Claim -Id avd:Pixel_9 -Holder subA' }
    @{ name = 'subagent, device-lease Release with -OwnerSessionId allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Release -All -OwnerSessionId sess-1' }
    @{ name = 'subagent, device-lease Claim with SZA_DEVICE_HOLDER allowed'; agent = 'a1'; code = 0; command = 'SZA_DEVICE_HOLDER=subA pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Claim -Id avd:Pixel_9' }
    @{ name = 'subagent, device-lease Status without holder allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Status' }
    @{ name = 'subagent, windows-stage run without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Work foo' }
    @{ name = 'subagent, windows-stage list/status allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 list; pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 status' }
    @{ name = 'subagent, windows-stage run with -Holder allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Work foo -Holder subA' }
    @{ name = 'subagent, windows-host run without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/devices/windows-host.ps1 run -Name W25 -Command whoami' }
    @{ name = 'subagent, windows-host pull without -NoLease refused'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/devices/windows-host.ps1 pull -Name W25 -Remote C:\a -Local a' }
    @{ name = 'subagent, windows-host pull with -NoLease allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/windows-host.ps1 pull -Name W25 -Remote C:\a -Local a -NoLease' }
    @{ name = 'subagent, windows-host run with -Holder allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/windows-host.ps1 run -Name W25 -Command whoami -Holder subA' }
    @{ name = 'subagent, android-device shell without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/devices/android-device.ps1 shell -Cmd id' }
    @{ name = 'subagent, android-device ready -Claim without holder'; agent = 'a1'; code = 2; command = 'pwsh -NoProfile -File tools/harness/devices/android-device.ps1 ready -Claim' }
    @{ name = 'subagent, android-device ready without -Claim allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/android-device.ps1 ready -Json' }
    @{ name = 'subagent, android-device devices allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/android-device.ps1 devices -Json' }
    @{ name = 'subagent, android-device shell with -Holder allowed'; agent = 'a1'; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/android-device.ps1 shell -Cmd id -Holder subA' }
    @{ name = 'subagent, empty SZA_DEVICE_HOLDER does not satisfy guard'; agent = 'a1'; code = 2; command = '$env:SZA_DEVICE_HOLDER=""; pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Claim -Id avd:Pixel_9' }
    @{ name = 'main session, device-lease Claim without holder allowed'; agent = ''; code = 0; command = 'pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Claim -Id avd:Pixel_9' }
)

$origErr = [Console]::Error
try {
    foreach ($case in $cases) {
        $payload = @{ tool_name = 'PowerShell'; tool_input = @{ command = $case.command } }
        if ($case.agent) { $payload.agent_id = $case.agent }
        $json = $payload | ConvertTo-Json -Compress
        if ($case.ContainsKey('piped') -and $case.piped) {
            $output = ($json | pwsh -NoProfile -File $guard 2>&1 | Out-String)
            $code = $LASTEXITCODE
        }
        else {
            $sw = [IO.StringWriter]::new()
            [Console]::SetError($sw)
            try {
                $global:LASTEXITCODE = 0
                & $guard -PayloadJson $json | Out-Null
                $code = $LASTEXITCODE
            }
            finally {
                [Console]::SetError($origErr)
            }
            $output = $sw.ToString()
        }
        if ($code -eq $case.code) { Write-Host "  PASS  $($case.name)" -ForegroundColor Green }
        else { $script:failed++; Write-Host "  FAIL  $($case.name) - exit $code, expected $($case.code): $output" -ForegroundColor Red }
    }
}
finally {
    [Console]::SetError($origErr)
}

Write-Host "guard-lock-release: $($cases.Count - $script:failed)/$($cases.Count) passed" -ForegroundColor $(if ($script:failed -eq 0) { 'Green' } else { 'Red' })
exit $(if ($script:failed -eq 0) { 0 } else { 1 })
