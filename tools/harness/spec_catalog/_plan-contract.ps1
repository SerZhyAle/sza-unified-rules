# Shared plan/verification contract parser for high-grade Draft leaps (TASK-FLOW 0.72 section 48 item C).
#
# Dot-sourced, never invoked. Defines functions only, keeps no mutable state, and loads only the leaf
# parsers (_research-items.ps1 and lib/complexity-grade.ps1). Compatible with PowerShell 5.1 and 7+
# and safe under Set-StrictMode -Version Latest.

. (Join-Path $PSScriptRoot '_research-items.ps1')
. (Join-Path $PSScriptRoot 'lib\complexity-grade.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Set-SzaFileDoFileTime')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Get-SzaPlanContractGrade {
    param(
        [AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines
    )
    $compLine = Find-SzaComplexityLine -Lines $Lines
    $parsed = if ($compLine.index -ge 0) { ConvertFrom-SzaComplexityValue -Value $compLine.value } else { $null }
    $isRecognised = ($null -ne $parsed -and [bool]$parsed.recognised)
    $grade = if ($isRecognised) { [int]$parsed.grade } else { 50 }
    $label = if ($isRecognised) { "$grade" } else { '50 (default; missing or unrecognised)' }
    return [pscustomobject]@{
        Grade      = $grade
        Recognised = $isRecognised
        Label      = $label
    }
}

function Test-PlanFolderContract {
    param(
        [AllowEmptyCollection()][string[]] $Folders
    )
    $folderList = @($Folders)
    $folderCandidates = [string[]]@($folderList | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $folderExists = [Collections.Generic.Dictionary[string, bool]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($folderCandidates.Count -gt 0) {
        $folderFlags = @(Test-SzaFileDoPaths -Path $folderCandidates -PathType Container)
        for ($fi = 0; $fi -lt $folderCandidates.Count; $fi++) { $folderExists[$folderCandidates[$fi]] = [bool]$folderFlags[$fi] }
    }
    foreach ($folder in $folderList) {
        if ([string]::IsNullOrWhiteSpace($folder) -or -not $folderExists[$folder]) { continue }
        $files = @(Get-SzaFileDoChildFiles -Path $folder | Where-Object {
            $_.Name -imatch '^(?:PHASE_.*\.md|INDEX\.md)$'
        })
        foreach ($f in $files) {
            if ($f.Length -le 0) { continue }
            $text = Get-SzaFileDoText -Path $f.FullName
            if (-not [string]::IsNullOrWhiteSpace($text)) {
                return [pscustomobject]@{ Found = $true; Reason = ("tactical plan file '{0}'" -f $f.Name) }
            }
        }
    }
    return [pscustomobject]@{ Found = $false; Reason = '' }
}

function Test-SpecPlanContract {
    param(
        [AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines
    )
    $auditPatterns = @(Get-AuditSectionHeadingPattern)
    $planHeadingPattern = '(?i)\b(?:Phase\s+\d+|Tactical\s+Plan|Implementation\s+Plan|Plan|Files\s+Touched|Verification\s+Contract)\b'
    $stepMarkerPattern = '^\s*(?:[-*+]\s+)?\*\*Status:\*\*\s*`\[[ x~]\]`'
    $filesTouchedLinePattern = '^\s*(?:[-*+]\s+)?\*\*Files\s+touched:\*\*\s*\S'
    $filesTouchedHeaderPattern = '^\s*(?:[-*+]\s+)?\*\*Files\s+touched:\*\*\s*$'
    $domainsLinePattern = '^\s*(?:[-*+]\s+)?\*\*Domains:\*\*\s*\S'
    $checkLinePattern = '^\s*(?:[-*+]\s+)?\*\*Check:\*\*\s*\S'

    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    $inAudit = $false
    $auditLevel = 0
    $inPlanSection = $false
    $planSectionLevel = 0
    $planSectionHeading = ''
    $awaitFilesTouchedBody = $false

    for ($i = 0; $i -lt @($Lines).Count; $i++) {
        $line = [string]$Lines[$i]
        $trimmed = $line.Trim()
        $isHr = ($trimmed -match '^([-*_])\1{2,}$')
        $isContent = [bool]($trimmed -and -not $isHr)

        if ($inFence) {
            if ($trimmed -match ('^{0}{{{1},}}\s*$' -f [regex]::Escape($fenceChar), $fenceLen)) {
                $inFence = $false
                $fenceChar = ''
                $fenceLen = 0
                continue
            }
            if (-not $inAudit -and $inPlanSection -and $isContent) {
                return [pscustomobject]@{ Found = $true; Reason = ("spec section '{0}' (line {1})" -f $planSectionHeading, ($i + 1)) }
            }
            continue
        }

        if ($trimmed -match '^(`{3,}|~{3,})') {
            $inFence = $true
            $fenceChar = $Matches[1].Substring(0, 1)
            $fenceLen = $Matches[1].Length
            $awaitFilesTouchedBody = $false
            continue
        }

        if ($line -match '^(#{1,6})\s+(.+?)\s*$') {
            $level = $Matches[1].Length
            $heading = $Matches[2].Trim()
            $awaitFilesTouchedBody = $false

            if ($inAudit -and $level -le $auditLevel) {
                $inAudit = $false
                $auditLevel = 0
            }
            if ($inPlanSection -and $level -le $planSectionLevel) {
                $inPlanSection = $false
                $planSectionLevel = 0
                $planSectionHeading = ''
            }
            if (-not $inAudit -and $level -ge 2) {
                foreach ($ap in $auditPatterns) {
                    if ($heading -match $ap) {
                        $inAudit = $true
                        $auditLevel = $level
                        break
                    }
                }
                if ($inAudit) { continue }
            }
            if (-not $inAudit -and -not $inPlanSection) {
                $isPlanHeading = ($level -ge 2 -and $heading -match $planHeadingPattern) -or
                                 ($level -eq 1 -and $heading -match '(?i)^Phase\s+\d+\b')
                if ($isPlanHeading) {
                    $inPlanSection = $true
                    $planSectionLevel = $level
                    $planSectionHeading = $heading
                }
            }
            continue
        }

        if ($inAudit) { continue }

        if ($inPlanSection -and $isContent) {
            return [pscustomobject]@{ Found = $true; Reason = ("spec section '{0}' (line {1})" -f $planSectionHeading, ($i + 1)) }
        }
        if ($awaitFilesTouchedBody) {
            if ($isContent) {
                return [pscustomobject]@{ Found = $true; Reason = ("'**Files touched:**' block (line {0})" -f ($i + 1)) }
            }
            continue
        }
        if ($line -imatch $stepMarkerPattern) {
            return [pscustomobject]@{ Found = $true; Reason = ("step status marker (line {0})" -f ($i + 1)) }
        }
        if ($line -imatch $filesTouchedLinePattern) {
            return [pscustomobject]@{ Found = $true; Reason = ("'**Files touched:**' line (line {0})" -f ($i + 1)) }
        }
        if ($line -imatch $filesTouchedHeaderPattern) {
            $awaitFilesTouchedBody = $true
            continue
        }
        if ($line -imatch $domainsLinePattern) {
            return [pscustomobject]@{ Found = $true; Reason = ("'**Domains:**' line (line {0})" -f ($i + 1)) }
        }
        if ($line -imatch $checkLinePattern) {
            return [pscustomobject]@{ Found = $true; Reason = ("'**Check:**' line (line {0})" -f ($i + 1)) }
        }
    }

    return [pscustomobject]@{ Found = $false; Reason = '' }
}
