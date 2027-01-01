# The one-digit -> two-digit **Complexity:** grade of one ticket file (migrate-grade-scale.ps1). Dot-source it after
# filedo-cli.ps1. Only the digit is replaced, byte for byte, and the file's write time is restored.

# The byte offset and value of a one-digit grade in the first 40 lines, or $null. Latin-1 maps one byte to one
# character, so an index in the decoded line is an offset in the file whatever the file's own encoding.
function Find-OneDigitGrade([byte[]]$Bytes) {
    $latin1 = [Text.Encoding]::Latin1
    $start = 0
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) { $start = 3 }
    for ($line = 0; $line -lt 40 -and $start -lt $Bytes.Length; $line++) {
        $end = [Array]::IndexOf($Bytes, [byte]10, $start)
        if ($end -lt 0) { $end = $Bytes.Length }
        $text = $latin1.GetString($Bytes, $start, $end - $start)
        if ($text -cmatch '^\*\*Complexity:\*\*') {
            $m = [regex]::Match($text, '^\*\*Complexity:\*\*[ \t]*(?<n>[0-9])(?=(?:[ \t]+pinned)?(?:[ \t]+-(?:[ \t].*)?)?[ \t]*\r?$)', 'IgnoreCase')
            if (-not $m.Success) { return $null }
            return @{ offset = $start + $m.Groups['n'].Index; digit = [int]$m.Groups['n'].Value }
        }
        $start = $end + 1
    }
    return $null
}

# 'done' when it wrote, 'none' when there is no one-digit grade, 'moved' when the file changed while it was read.
# The resident ticket program is asked first (CANONR-1568).
function Set-PqOneDigitGrade([string]$Path) {
    . (Join-Path $PSScriptRoot '..\..\lib\ticket-header-line.ps1')
    $asked = Invoke-SzaProgramHeaderLine -Root (Get-SzaHeaderLineRoot $Path) -Change @{ Kind = 'GradeDigit'; Path = [IO.Path]::GetFullPath($Path) }
    if ($null -ne $asked -and $asked.lines.Count -eq 1) { return $asked.lines[0] }

    $stamp = Get-SzaFileDoLastWriteTimeUtc $Path
    $bytes = Read-SzaFileDoBytes -Path $Path
    $hit = Find-OneDigitGrade $bytes
    if ($null -eq $hit) { return 'none' }
    $grade = '{0:d2}' -f ($hit.digit * 10 + 5)
    $new = [byte[]]::new($bytes.Length + 1)
    [Array]::Copy($bytes, 0, $new, 0, $hit.offset)
    [Array]::Copy([Text.Encoding]::ASCII.GetBytes($grade), 0, $new, $hit.offset, 2)
    [Array]::Copy($bytes, $hit.offset + 1, $new, $hit.offset + 2, $bytes.Length - $hit.offset - 1)
    if ((Get-SzaFileDoLastWriteTimeUtc $Path) -ne $stamp) { return 'moved' }
    Set-SzaFileDoBytes -Path $Path -Bytes $new
    Set-SzaFileDoFileTime -Path $Path -LastWriteTimeUtc $stamp -Permanent -NoUndo
    return 'done'
}
