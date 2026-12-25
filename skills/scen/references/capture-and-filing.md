# `/scen` reference - visual lens, verification recipes, and ticket templates

Loaded on demand by [SKILL.md](../SKILL.md).

## 1. Seven-point visual and UX inspection checklist

Inspect every captured screenshot visually (never XML alone) through the laziest non-technical user's eyes:

1. **Clipping & system-bar insets**
   - Dialog buttons sliced vertically or pushed past the viewport (`bounds` bottom `<` top or outside screen height).
   - Bottom row of a list or bottom action buttons bleeding behind the 3-button / gesture navigation bar.
   - Top overlays (`countdown`, title, toolbar icons) touching or overlapping the Android status bar, cutout, or battery pill.
   - Watch round displays: text or controls clipped at the circular edge.
2. **Overlaps & alignment**
   - Floating status badges, track labels, or captions rendered underneath semi-transparent control pills.
   - Multiple floating indicators colliding in one corner (for example countdown + help icon + battery).
   - Controls squished below minimum comfortable touch height (~48 dp on Android; watch for tiny bars like `57px` height).
   - Chevrons, switches, or checkboxes drifting left/right when a selected value is short vs long.
   - Flat square edges of an underlying dialog peeking out behind a narrower rounded child dialog.
3. **Wrapping & dead space**
   - Titles, filenames, or badges crushed into vertical ladders or mid-extension wraps (`FILE.JP / G`, `Sor / ted`, `Clo / ud`).
   - Full-height empty right gutters reserved permanently for idle floating jump buttons.
   - Excessive vertical whitespace inside folder rows, collapsed cards, or numeric input rows.
   - Duplicate info lines back-to-back (for example server address shown twice; duplicate heading in toolbar and body).
4. **State, counters & auto-refresh**
   - Stale header counts kept on screen while rescanning after a setting change.
   - Transient setup errors (for example post-enrollment key re-sealing failure) with no waiting message or auto-retry.
   - False warnings shown when zero servers/items are configured.
   - Newly added/attached items not scrolled into view.
5. **Novice copy, jargon & affordances**
   - Internal/technical codes, stiff phrasing, or inconsistent terminology across screens (for example `"Import by barcode"`
     vs `"Scan QR"`).
   - Double punctuation or formatting glitches (`"Artist - - Title"`, truncated labels).
   - Opposite or confusing control conventions (switches on the left vs right; solid pill `Close` vs text `Cancel`;
     status icon showing Play while playing and Pause while paused).
   - Irrelevant menu items for the current content or folder type (for example `Text Settings` on a photo; recording/note
     creation inside a remote photo share).
   - Ambiguous settings groups (for example two separate audio-looking sections with unclear difference).
6. **Side effects & accidental touch traps**
   - Tapping safe-looking empty space during fullscreen playback/slideshow triggers copy, move, rename, or delete.
   - Opening a command panel or dialog silently pauses/stops/releases background music without resuming.
   - Stacked picker lists unrelated resource/media types (for example videos/documents inside a music source picker).
7. **Stability (ANR / crash)**
   - Slow or frozen transitions returning from viewers/players to large lists (10k-100k+ items).
   - Second freeze immediately after tapping `Wait` on an ANR dialog.

## 2. Multi-form-factor walk log shape (`ux_walk_<target>_log.md`)

Record in the session scratch folder:

```markdown
# <Target> <Orientation/Form Factor> UX Walk Log (<yyyy-MM-dd>)

- **Device:** <Model> (`<serial/host>`, `<OS>`, `<WxH>` `<orientation>`, `<locale>`)
- **App:** `<package>` v`<version>` (`<debug|release|store>`)
- **Scenario:** <one-paragraph summary of owner-dictated goal>
- **Lease:** Claimed `<target>`; released (`exit 0`).
- **Secret hygiene:** <count> credential-bearing temporary dumps deleted (or `none`).

## Improvements Verified (vs prior build/device)
1. ..

## Prior Tickets Also Reproduced (not re-filed)
- `<ID>`: <brief symptom + screenshot filename>

## Screenshots Inspected
- `<path>` - <screen + exact defect/UX note>

## Final Verification Proof
- Screen: `<activity/window>` (`<screenshot>`)
- Runtime signal: `<dumpsys audio / log / exit code>`
```

## 3. Android verification and ANR-capture recipes

Use your repo's `adb.ps1` (or `tools/harness.ps1 devices/android-device`).

**Wait for long load/rescan in one bounded loop (no multi-turn polling):**

```powershell
for ($i = 0; $i -lt 18; $i++) {
    $dump = pwsh -NoProfile -File scripts/devtest/adb.ps1 uidump -Device <serial> -Ids -NoIdle | Out-String
    if ($dump -notmatch 'Loading\.\.') { Write-Host "LOADED after attempt $i"; break }
    if (Get-Command filedo -ErrorAction SilentlyContinue) {
        filedo wait --for 5s --json | Out-Null
        if ($LASTEXITCODE -ne 0) { Start-Sleep -Seconds 5 } # fallback for older FileDO lacking --for
    } else {
        Start-Sleep -Seconds 5 # filedo unavailable
    }
}
```

**Verify background audio playback:**

```powershell
pwsh -NoProfile -File scripts/devtest/adb.ps1 shell -Device <serial> -Cmd 'dumpsys audio' |
    Select-String 'AudioPlaybackConfiguration.*state:started|com\.example\.app|event:(started|paused|stopped)' |
    Select-Object -Last 10
```

Look for `AudioPlaybackConfiguration ... u/pid:<uid>/<pid> state:started` on the target app.

**Capture ANR / freeze evidence BEFORE closing or force-stopping:**

```powershell
pwsh -NoProfile -File scripts/devtest/adb.ps1 shot -Device <serial>
pwsh -NoProfile -File scripts/devtest/adb.ps1 shell -Device <serial> -Cmd 'logcat -d -b system -b events' |
    Select-String 'am_anr|ANR in|Input dispatching|<package>.*%' | Select-Object -Last 30
pwsh -NoProfile -File scripts/devtest/adb.ps1 shell -Device <serial> -Cmd 'dumpsys activity exit-info <package>' |
    Select-Object -First 40
```

**Scrub credential-bearing temporary UI dumps:**

```powershell
Select-String -Path temp/scratch/uitree_<serial>_*.xml -Pattern '<password-fragment>|password="true".*text="[^"]+"' |
    Select-Object -ExpandProperty Filename -Unique
```

Delete every listed file permanently (skipping the Recycle Bin) without printing the matched secret text: `filedo delete <file>.. --yes --permanent --no-undo --json` (native fallback when FileDO is absent: `Remove-Item -Force`).

## 4. Ticket templates and sequential filing

Write each ticket body to a UTF-8 file in the session scratch folder (never inline on the command line), named
`<key>-<slug>.txt`: sessions and subagents share that folder, and a generic name lets one run file another's text.

### Bugfix (`Draft`, priority `90`)

- Slug: `bugfix-<surface-or-root-cause>`
- Body (English, factual, technical details allowed):
  - Device, OS, resolution/orientation, app package & version.
  - Numbered defects grouped by root cause/surface, each with exact screenshot path(s), observed bounds/text, and log
    excerpts (ANR timestamps, CPU%, `piid` stop lines).
  - Clear `Expected:` section.

### UX / Visual / Copy improvement (`Draft`, priority `50`)

- Slug: `ux-<surface-area>`
- Flags: none (`Draft`, no `-AwaitApproval`, so `pq` robots pick it up immediately; reserve `-AwaitApproval` only for major new features or changes reversing an explicit owner decision).
- Body (English, **owner-readable, ZERO class names, method names, view ids, or file paths**):
  - Starts with `DO: <concrete desired outcome in plain language>.`
  - Context line naming device/form factor and build version.
  - Short bullet list describing what a user sees today and how it should look/read/behave instead.

### Sequential batch filing loop

File sequentially so ledger/catalog writes never race:

```powershell
$sd = '<resolved-plugin-root>/tools/harness/portfolio/spec-draft.ps1'
$dir = '<scratch-tickets-dir>'
$calls = @(
    @{ Slug = 'bugfix-example'; File = "$dir\<key>-bugfix-example.txt"; Priority = 90 },
    @{ Slug = 'ux-example'; File = "$dir\<key>-ux-example.txt"; Priority = 50 }
)
$failed = 0
foreach ($c in $calls) {
    & pwsh -NoProfile -File $sd -Project <key> -Slug $c.Slug -TextFile $c.File -Priority $c.Priority
    if ($LASTEXITCODE -ne 0) { Write-Host "FAILED ($LASTEXITCODE) on $($c.Slug)"; $failed++ }
}
exit $failed
```

Never quote `position=0/0` in the final reply.
