#requires -Version 7.0
<#
CANONR-1421: ConvertFrom-AndroidCliLayout must read the android CLI state flags from `state`
(singular), the key the CLI emits, and keep `states` as a fallback. Exit 0 = all cases pass, 1 = a case failed.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $root 'tools/harness/devices/_android-ui.ps1')

# Captured shape of `android layout` (SM-G996U1, Android 15): the checked checkbox carries state CHECKED.
$captured = @'
[{"text":"","resource-id":"","class":"android.widget.FrameLayout","bounds":"[0,0][1080,2400]","interactions":[],"state":[],"children":[
  {"text":"Notifications","resource-id":"com.example:id/notify","class":"android.widget.CheckBox","bounds":"[60,300][1020,420]","interactions":["CHECKABLE","CLICKABLE","FOCUSABLE"],"state":["CHECKED"]},
  {"text":"Sound","resource-id":"com.example:id/sound","class":"android.widget.CheckBox","bounds":"[60,440][1020,560]","interactions":["CHECKABLE","CLICKABLE","FOCUSABLE"],"state":[]}
]}]
'@

$cases = @()
$xml = ConvertFrom-AndroidCliLayout -Json $captured
$doc = [xml]$xml
$notify = $doc.SelectSingleNode("//node[@resource-id='com.example:id/notify']")
$sound = $doc.SelectSingleNode("//node[@resource-id='com.example:id/sound']")
$cases += @{ name = 'state CHECKED reads as checked'; ok = ($notify.GetAttribute('checked') -eq 'true') }
$cases += @{ name = 'unchecked control stays unchecked'; ok = ($sound.GetAttribute('checked') -eq 'false') }
$cases += @{ name = 'checkable comes from interactions'; ok = ($notify.GetAttribute('checkable') -eq 'true') }

# Fallback: the legacy `states` key still counts.
$legacy = '[{"text":"x","class":"android.widget.CheckBox","bounds":"[0,0][1,1]","interactions":["CHECKABLE"],"states":["CHECKED"]}]'
$legacyDoc = [xml](ConvertFrom-AndroidCliLayout -Json $legacy)
$cases += @{ name = 'legacy states key still reads as checked'; ok = ($legacyDoc.SelectSingleNode('//node').GetAttribute('checked') -eq 'true') }

$failed = @($cases | Where-Object { -not $_.ok })
foreach ($c in $cases) { Write-Host ("{0} {1}" -f $(if ($c.ok) { 'PASS' } else { 'FAIL' }), $c.name) }
if ($failed.Count -gt 0) { Write-Host "FAILED $($failed.Count) of $($cases.Count)"; exit 1 }
Write-Host "PASSED $($cases.Count) of $($cases.Count)"
exit 0
