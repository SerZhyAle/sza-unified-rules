#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0348: the inbox publish-intent recognizer - a channel name alone is a mention, not a publish ask.
.DESCRIPTION
  Runs in-process against the shipped inbox-ingest lib; no scratch repository, no state.

  Cases:
    true-asks      - real publish/release phrasings on every channel still return the channel (the S0048
                     regression set of build-deliver case 5 included)
    false-mentions - CI/Actions/issue mentions and channel names without any publish/release verb return no
                     intent, including the phone packet shape this ticket was filed from

  Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\harness\portfolio\lib\inbox-ingest.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

try {
    Run-Case 'true-asks' {
        # the S0048 regression set: the recognized asks must keep their channel under the new verb guard
        Assert-That ((Get-InboxPublishIntent 'опубликуй MyProject in MS Store') -ceq 'ms-store') '"опубликуй in MS Store" was not recognized as ms-store'
        Assert-That ((Get-InboxPublishIntent 'выложи в стор новое') -ceq 'ms-store') '"выложи в стор" was not recognized as ms-store'
        Assert-That ((Get-InboxPublishIntent 'обнови, пожалуйста, winget') -ceq 'winget') 'the winget update ask was not recognized'
        # English phrasings and the github channel
        Assert-That ((Get-InboxPublishIntent 'release MyProject on GitHub') -ceq 'github') '"release on GitHub" was not recognized as github'
        Assert-That ((Get-InboxPublishIntent 'опубликуй новую версию на гитхабе') -ceq 'github') 'the Russian github ask was not recognized'
        Assert-That ((Get-InboxPublishIntent 'Publish v2 to the Microsoft Store') -ceq 'ms-store') 'the English store ask was not recognized'
        # an ask without a channel names no publish intent
        Assert-That ($null -eq (Get-InboxPublishIntent 'опубликуй новую версию')) 'an ask with no channel was given an intent'
    }

    Run-Case 'false-mentions' {
        # the packet this ticket was filed from: a CI report names GitHub and asks for nothing
        Assert-That ($null -eq (Get-InboxPublishIntent 'GitHub CI (FastMediaSorter_mob_v2, main 868af80): 5 runs failed')) 'the CI report was given a publish intent'
        # the non-publish collocations stay excluded even when a publish/release verb rides along elsewhere
        Assert-That ($null -eq (Get-InboxPublishIntent 'GitHub Actions workflow failed, посмотри лог релиза')) 'the Actions mention was given a publish intent'
        Assert-That ($null -eq (Get-InboxPublishIntent 'пофикси баг, который воспроизводится в github actions')) 'the Russian Actions mention was given a publish intent'
        Assert-That ($null -eq (Get-InboxPublishIntent 'look at the github issue about the crash, release blocker')) 'the issue mention was given a publish intent'
        # a channel name with no publish/release verb at all
        Assert-That ($null -eq (Get-InboxPublishIntent 'GitHub CI снова зелёный, сборка прошла')) 'a bare channel mention was given a publish intent'
        Assert-That ($null -eq (Get-InboxPublishIntent 'пофикси баг в кнопке')) 'a plain ticket was given an intent'
        Assert-That ($null -eq (Get-InboxPublishIntent 'winget')) 'a bare channel word was given a publish intent'
    }

    if ($failed) { throw "$failed of $run cases failed" }
    Write-Host "PASS: inbox publish intent - $run cases (true asks on every channel, CI/Actions/issue false positives)"
    exit 0
}
catch {
    Write-Host "FAIL: $($_.Exception.Message)"
    exit 1
}
