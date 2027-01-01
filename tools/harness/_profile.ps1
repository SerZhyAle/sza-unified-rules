#requires -Version 7.0
<#
.SYNOPSIS
    The one seam between the shipped harness and the project it runs in (S2402).

.DESCRIPTION
    Dot-source this file from any harness script. It answers four questions the scripts used
    to answer with a literal: where the project root is, what the project's paths, vocabulary
    and lock domains are, which environment prefix the project uses, and how a harness script
    is invoked from that project. Every answer comes from <project root>/.sza-profile.json,
    merged over the defaults below; a missing profile means the defaults, including the dev-log
    default derived from the stamp (HARNESS-PROFILE rule 2).

    The project root is resolved, in order, from:
      1. $env:SZA_PROJECT_ROOT - set by a project's forwarder or by a runner.
      2. the current directory, walking upward to the first .sza-profile.json.
      3. this file's own directory, walking upward the same way - true when the harness sits
         inside the project tree rather than in the plugin cache.
      4. the current directory, walking upward to the first .git.
    A root that cannot be resolved is a terminating error naming the four attempts, never a
    guess: a harness that silently ran against the wrong tree would write journals there.

    Exit codes: none - this is a dot-sourced library and never calls `exit`.

.EXAMPLE
    . (Join-Path $PSScriptRoot '..\_profile.ps1')
    $journal = Get-SzaPath 'journal'
    $id = Get-SzaEnv 'AGENT_ID'            # $env:<prefix>_AGENT_ID
    . (Get-SzaHarnessScript 'locks/agent-lock.ps1')
#>

# Deliberately NO Set-StrictMode here. This file is dot-sourced, and a strict-mode switch in a
# dot-sourced file changes the CALLER's scope for the rest of its run: a script that legitimately
# reads an absent property to mean "absent" would start throwing instead. That is not theoretical -
# it turned close-and-log.ps1's own `-DevLogs` validation, which tests `$parsed.desc` exactly to
# reject an entry missing it, into a crash with a different exit code. Each harness script sets its
# own strictness; the helpers below are written to be safe under either.
# The portfolio preflight has one repository for its entire script scope. Its libraries can reuse
# the already loaded profile there. Callers that re-source this file to switch projects keep the reset.
# On the path of a cold load the session state answers instead of Get-Variable, Join-Path, Split-Path, Test-Path and
# Get-Location: the same answers without a command lookup and, for the first of them, a module load (CANONR-1293).
if ($ExecutionContext.SessionState.PSVariable.Get('local:SzaReuseProfile') -and
    $ExecutionContext.SessionState.PSVariable.Get('local:SzaHarnessRoot')) { return }
# CANONR-1207: a script that Invoke-WithSpecCatalogReuse (spec_catalog/_lib.ps1) runs in this process sees the
# functions below in its caller's scope and needs only their `$script:` values in its own. The token names the
# harness copy and the project it was made for; under any other the file loads in full.
$SzaReuseToken = $ExecutionContext.SessionState.PSVariable.GetValue('SzaSpecCatalogReuse')
if ($null -ne $SzaReuseToken -and $SzaReuseToken.HarnessRoot -ceq $PSScriptRoot -and
    $SzaReuseToken.Context -ceq (Get-SzaReuseContext)) {
    foreach ($SzaReuseName in $SzaReuseToken.State.Keys) {
        Set-Variable -Name $SzaReuseName -Value $SzaReuseToken.State[$SzaReuseName] -Scope Script
    }
    return
}
$Script:SzaHarnessRoot = $PSScriptRoot
if (-not $Script:SzaHarnessRoot) { $Script:SzaHarnessRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
$Script:SzaProfileFileName = '.sza-profile.json'
$Script:SzaProjectRootCache = $null
$Script:SzaProfileCache = $null
$Script:SzaProfileDefaultObjects = $null
$Script:SzaTicketIdPatternsCache = $null

function Get-SzaReuseContext {
    # What decides which project and profile this process reads.
    return (@($env:SZA_PROJECT_ROOT, $env:SZA_PROFILE_PATH, $ExecutionContext.SessionState.Path.CurrentLocation.Path) -join '|')
}
$Script:SzaProfileContext = Get-SzaReuseContext

function New-SzaReuseToken {
    # The values this file (and lib/filedo-cli.ps1) keeps in the script scope, for a nested script that skips the
    # load. The context is the one the values were loaded under, so a later project switch voids the token.
    $state = @{}
    foreach ($name in 'SzaHarnessRoot', 'SzaProfileFileName', 'SzaProjectRootCache', 'SzaProfileCache', 'SzaProfileDefaultObjects',
        'SzaTicketIdPatternsCache', 'SzaProfileDefaults', 'SzaDerivedPathKeys', 'SzaProfileContext',
        'SzaFileDoCliProbed', 'SzaFileDoCliCache', 'SzaFileDoCliFallbackReason', 'SzaFileDoFastType') {
        $held = Get-Variable -Name $name -Scope Script -ErrorAction Ignore
        if ($null -ne $held) { $state[$name] = $held.Value }
    }
    return @{ HarnessRoot = $Script:SzaHarnessRoot; Context = $Script:SzaProfileContext; State = $state; LibDir = '' }
}

function Reset-SzaProfileCache {
    $Script:SzaProjectRootCache = $null
    $Script:SzaProfileCache = $null
    $Script:SzaTicketIdPatternsCache = $null
    $Script:SzaProfileContext = Get-SzaReuseContext
    $global:SzaProfileAppCache = $null
}
. "$Script:SzaHarnessRoot/../lib/schema-carrier.ps1"
if (-not $ExecutionContext.SessionState.InvokeProvider.Item.Exists('Function:\Get-SzaFileDoText')) {
    . "$Script:SzaHarnessRoot/lib/filedo-cli.ps1"
}

# Defaults describe the canon's own conventions. A project overrides any subset in its profile;
# arrays replace, objects merge key by key.
$Script:SzaProfileDefaults = [ordered]@{
    version     = '1'
    projectName = ''
    envPrefix   = 'SZA'
    paths       = [ordered]@{
        journal          = 'PLAN/spec-catalog.jsonl'
        journalArchive   = 'PLAN/spec-catalog-archive.jsonl'
        burnedIds        = 'PLAN/spec-catalog-burned-ids.jsonl'
        specsDir         = 'PLAN'
        specArchiveDir   = 'PLAN/archive'
        releaseQueue     = 'PLAN/RELEASE_QUEUE.md'
        releaseReady     = 'PLAN/RELEASE_READY.md'
        releaseQueueDone = 'PLAN/RELEASE_QUEUE_DONE.md'
        # The release ledger's folder (RELEASE-LEDGER rule 1, HARNESS-PROFILE 0.18 rule 14): channels.json,
        # builds.json, history.jsonl and the rendered RELEASES.md, written by releases/release-ledger.ps1.
        releasesDir      = 'docs/releases'
        tempDir          = 'temp'
        locksDir         = 'temp'
        leasesDir        = 'temp/SPEC-TICKET.LEASES'
        leaseHandoffDir  = 'temp/LEASE-HANDOFF'
        lockHandoffDir   = 'temp/LOCK-HANDOFF'
        agentChatDir     = 'temp/AGENT-CHAT'
        queueRunsDir     = 'temp/spec-queue'
        queueStopFile    = 'temp/STOP-SPEC-QUEUE'
        skipCache        = 'temp/spec-next-skip-cache.json'
        migrateDoneDir   = 'temp/done'
        # Read by batch/dev-monitor-snapshot.ps1, written by the PROJECT - a gate-telemetry lib, a
        # context hook and a watchdog, none of which the canon ships. Declared here because
        # Get-SzaProfileValue throws on an unknown key by design (S2705), so a consumer that never
        # wrote them would meet an exception instead of a path; every reader already treats an
        # absent file as an empty section, so a project without the producer needs no override.
        gateMetrics      = 'temp/metrics/gate-executions.jsonl'
        # Read by lib/tool-failure-journal.ps1 and by whatever the project points at it: one row
        # per refusing invocation, so "what did that command actually say" stays answerable after
        # the tool result has scrolled away. Project-relative for the same reason as every key
        # here - the harness copy is shared by every project on the machine.
        toolFailures     = 'temp/metrics/tool-failures.jsonl'
        contextSignalDir = 'temp/context-signal'
        watchdogLog      = 'temp/scratch/watchdog/watchdog.log'
        changelog        = 'dev/CHANGELOG.md'
        documentRegistry = 'docs/DOCUMENT_REGISTRY.jsonl'
        # HARNESS-PROFILE rule 21 (0.28): path to local contract pointers; empty auto-detects dev/contracts then docs/contracts.
        contractsDir     = ''
        # HARNESS-PROFILE rule 18: the registry of the local, ignored corpus (DOC-INTERNAL-QUALITY item K).
        # Empty means "this repository declares no local registry". A declared path is read by the
        # registry validator and query only when the file exists - a clone does not carry an ignored
        # file - and never by the renderer, which publishes no index of files a reader cannot open.
        localDocumentRegistry = ''
        docsMap          = 'docs/DOCS_MAP.md'
        sitemap          = 'sitemap.xml'
        allFeatures      = 'docs/ALL_FEATURES.jsonl'
        allFeaturesPrivate = 'docs/ALL_FEATURES_private.jsonl'
        allFeaturesSchema  = 'docs/ALL_FEATURES.schema.json'
        # Empty means "this repository declares no ungated-dimension ratchet", which is a legitimate
        # state and stays exit 0. A non-empty value is a promise the file exists: the ratchet counts
        # ONE inventory's records, so the baseline is project data and must resolve into the project.
        # Until S2434 it was read from the harness's own directory, where a shipped canon never put
        # it - the ratchet skipped silently under the word PASS in every consuming repository.
        allFeaturesFlavorsBaseline = ''
        featureMatrix    = ''
        commandsDir      = '.claude/commands'
        probeBaseline    = 'PLAN/probe-baseline.txt'
    }
    grammar     = [ordered]@{
        ticketIdPattern  = '^S\d{4}$'
        specFilePattern  = '^PLAN/(archive/)?S\d{4}_(?!spec_)'
        specFileTemplate = 'PLAN/{0}_{1}.md'
        # TASK-FLOW 0.37 (rule 2), HARNESS-PROFILE 0.20: the id shapes this repository used before its one prefix
        # migration (spec_catalog/rename-prefix.ps1). An id of such a shape still validates and still counts for the
        # next number; a new id is always allocated in ticketIdPattern. Empty: the repository never migrated.
        legacyTicketIdPatterns = @()
        statusVocabulary = @('Draft', 'Approved', 'Tactical', 'In Progress', 'Implemented', 'Verified',
            'Partial', 'Broken', 'BlockByOtherTask', 'BlockNeedUserTest', 'BlockQuestions', 'BlockExternal', 'Archived')
    }
    modules     = [ordered]@{
        default = 'main'
        names   = @('main')
    }
    locks       = [ordered]@{
        domains   = @(
            [ordered]@{ name = 'Build.Main'; type = 'Build'; rank = 1 }
            [ordered]@{ name = 'Code.Main'; type = 'Code'; rank = 2 }
            [ordered]@{ name = 'Code.Scripts'; type = 'Code'; rank = 3 }
        )
        # First matching rule wins. domain = a concrete domain, a bare type ("Code" = every
        # domain of that type, the fail-closed answer), or null (exempt: no domain at all).
        pathRules = @(
            [ordered]@{ pattern = '^PLAN/'; domain = $null }
            [ordered]@{ pattern = '^(scripts|dev|docs|\.claude|\.github)/'; domain = 'Code.Scripts' }
            [ordered]@{ pattern = '^(CLAUDE|AGENTS|README)\.md$'; domain = 'Code.Scripts' }
            [ordered]@{ pattern = '^src/'; domain = 'Code.Main' }
        )
        agentProcessNames = @('claude.exe', 'claude', 'codex.exe', 'codex')
    }
    probes      = [ordered]@{
        enabled      = $true
        # scanRoots: what the probe GATES walk (module roots). sourceRoots: what previews and
        # drift checks search (the source trees). Both project-relative.
        scanRoots    = @('src')
        sourceRoots  = @('src')
        sourceExtensions = @('.kt', '.java', '.py', '.ts', '.js', '.cs', '.go')
        openerRegex  = 'Timber\.(?<level>[iwed])\('
        formRegex    = '^Timber\.d\(\s*"S(?<num>\d{4}):'
        # {Id} is replaced with the regex-escaped ticket id.
        formRegexForId = '^Timber\.d\(\s*"{Id}:'
        # Per-line form of a probe, for a plain text search.
        tagRegex     = 'Timber\.d\("S\d{4}:'
        # Probe with its message captured, for the acceptance-probe contract (`ticket`, `message`).
        templateRegex = '^Timber\.d\(\s*"(?<ticket>S\d{4}):\s*(?<message>(?:\\.|[^"\\])*)"'
        # S2934: a probe must be ONE statement alone on its physical line, matched against the
        # trimmed opener line. A probe is deleted in BULK - 176 files in one sweep at the consumer's
        # 2.60.9021.951 release - and a line-wise delete is only safe when dropping the line drops
        # exactly the probe: `}.also { Timber.d(..) }` was also the closing brace of a `when`, so
        # removing it broke the build hundreds of lines away. Judged by the entry gate, so the shape
        # is refused at the moment the probe appears, and by the consumer's tree gate, which reads
        # this same key - one definition of the sentence, per S1621.
        ownLineRegex = '^Timber\.d\(.*\)$'
        callTemplate = 'Timber.d("{Id}: {Message}")'
        callName     = 'Timber.d'
        # S2934: the command that clears a ticket's probes. {Id} is replaced with the ticket id.
        # Used by the exit gate when removeOnExit is true; with it false, the refusal prints the
        # command so the owner can run it by hand. Empty = this project has no remover, and the
        # refusal falls back to naming the probe form.
        removeCommand = ''
        # S4270: when true, a transition OUT of BlockNeedUserTest (and archive.ps1 of a ticket still
        # in it) runs removeCommand for that ticket first, under the code-domain lock of the files
        # that carry its probes, then check-probe-absent.ps1 judges the result. false = refuse and
        # print the command, exactly as before S4270. true with an empty removeCommand is refused.
        removeOnExit  = $false
    }
    hooks       = [ordered]@{
        # Each entry: { script, args } - args may carry {Module}. Run after a closing transition
        # that changed source, in order; a missing script is reported, not fatal.
        postClose        = @()
        deviceReady      = ''
        deviceReadyArgs  = @()
        # all_features/scan_surface.ps1: the class catalogue it joins against, per module.
        moduleCatalog    = ''
        moduleCatalogSync = ''
    }
    runner      = [ordered]@{
        # HARNESS-PROFILE 0.26 rule 17: usd is one number or a map by level; a ticket with no level takes `hard`.
        passCeiling = [ordered]@{ minutes = 45; usd = [ordered]@{ light = 10; medium = 10; hard = 15 } }
        command          = 'claude'
        # What a queue child is told when the project names nothing, or names a command it does not
        # have (Resolve-SzaPromptTemplate). The plugin's lifecycle skill runs in every repository that
        # has the sza plugin; until 2026-10-28 this was '/spec-all {Id}', a command only FMS_A has.
        promptTemplate   = '/sza:spec-to-audit {Id} - the ticket is {specPath} in {repoRoot}. Use only {updatePath} -Id {Id} -Status <s> for status changes. Follow the skill''s "Unattended pass" section for this headless pass.'
        decisionStatuses = @('Draft', 'Approved', 'Tactical', 'In Progress', 'Partial', 'Broken', 'BlockQuestions')
        cheapStatuses    = @('Implemented', 'BlockNeedUserTest')
        cheapTierMax     = 3
        # The three cut lines of -ModelPolicy shape (S2696), which decides by the work's shape
        # before its status: these statuses always take the strong model, a tier at or above
        # strongTierMin takes it too, and tiers 1..shapeCheapTierMax take the cheap one whatever
        # the status. Declared here rather than left to each project because Get-SzaProfileValue
        # throws on an unknown path by design, so a consumer that never wrote them would meet an
        # exception on its first ticket instead of a policy (S2705). A project whose boundary sits
        # elsewhere overrides all three in its own profile.
        alwaysStrongStatuses = @('BlockQuestions')
        strongTierMin        = 4
        shapeCheapTierMax    = 2
        # The model alias each declared complexity level launches, read by -ModelPolicy shape from the
        # spec's own `**Complexity:** <level> - <reason>` header line. Declared here for the same
        # reason as the three cut lines above: Get-SzaProfileValue throws on an unknown path. The
        # values are aliases the runner's argsTemplate turns into a model id, so a project that pins
        # a generation (`claude-{model}-5-5`) keeps pinning it and only this map names the tier.
        complexityModels     = [ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
        # The reasoning effort a queue child launches with, by the model the runner chose (S0041, rule 12
        # of HARNESS-PROFILE 0.16). The shipped default is the owner's 2026-09-30 child decision, recorded
        # in FastMediaSorter Android's .claude/runner/model-effort.json: haiku xhigh, sonnet xhigh, opus
        # medium. Consulted only when the pass's agent record names no effort (rule 42) - every non-Claude
        # record carries one - and a model the map does not name launches with none, which is what the
        # absent key meant before 0.16: the flag is dropped from the template and the CLI's own default
        # (for Claude, the owner's interactive settings) stands. Resolved instance first by the runner's
        # Get-InstanceSetting, so a project pins a per-instance map the same way as argsTemplate.
        effortByModel        = [ordered]@{ haiku = 'xhigh'; sonnet = 'xhigh'; opus = 'medium' }
        # The child invocation, per runner instance. A key is the -Instance name; the value may
        # carry `command`, `argsTemplate`, `headlessMatch`, `promptTemplate`, `complexityModels`,
        # `effortByModel` and `modelPolicy`, each falling back to the shared value beside it
        # (HARNESS-PROFILE rules 8 and 9; the shared promptTemplate and complexityModels are
        # declared above, which is what lets the runner read them without a throw, rule 4).
        # An instance map (complexityModels, effortByModel) owns the whole map: a level or a model
        # it omits is not looked up in the shared one. Empty is the honest default: every instance
        # launches the same command, which is what a single-provider project wants and what this
        # file described before S2698.
        instances        = [ordered]@{}
        # The argument vector handed to the child, as a template. The substitutions are {prompt},
        # {permissionMode}, {model} and {effort}; an element carrying {model} or {effort} is dropped
        # together with the flag before it when no value was chosen, because an empty element in
        # ArgumentList is a real empty argument rather than an absent one. Templated rather than
        # appended: a second provider spells the model flag differently and takes the prompt in a
        # different position, so the part that varies is the whole vector, not its tail.
        argsTemplate     = @('-p', '{prompt}', '--permission-mode', '{permissionMode}', '--model', '{model}', '--effort', '{effort}')
        # How a queue child is told from the operator's own interactive session, matched against
        # the process command line. The default is the headless flag of the default command; an
        # instance running another agent overrides it, or -Stop, -Kill and the "a stop is still
        # draining" guard all stop seeing that instance's children.
        headlessMatch    = '\s-p\s'
        # What the runner does when a child ends on the account's usage limit (S4265), read by
        # batch/_limit-hold.ps1. Declared here because Get-SzaProfileValue throws on an unknown
        # path by design (S2705): a consumer that never wrote them would meet an exception on the
        # first limit instead of a wait.
        #   limitResumeMarginSeconds - how long past the reported reset time the runner stays
        #                              quiet; the limit window does not refresh at the exact second.
        #   limitPollMinutes         - the wait when the limit carried no reset time. After it the
        #                              runner launches one child as the probe.
        # Neither is a cap on sleeping: a weekly limit is a wait of days and that is the design.
        limitResumeMarginSeconds = 120
        limitPollMinutes         = 30
    }
    commands    = [ordered]@{
        statusCommands = [ordered]@{
            'Draft'            = @('/spec-all {Id}')
            'Approved'         = @('/spec-tech {Id}', '/spec-dev {Id}')
            'Tactical'         = @('/spec-dev {Id}')
            'In Progress'      = @('/spec-dev {Id}')
            'Partial'          = @('/spec-fix {Id}', '/spec-check {Id}')
            'Broken'           = @('/spec-fix {Id}', '/spec-check {Id}')
            'BlockByOtherTask' = @('/spec-tech {Id}', '/spec-dev {Id}')
            'Implemented'      = @('/spec-test-device {Id}', '/spec-check {Id}')
        }
        aliases = @()
        # S0040: the compile-only command an unattended pass runs ONCE before it sets Implemented or
        # BlockNeedUserTest after editing compiled source (HARNESS-PROFILE rule 11, amendment
        # 2026-11-11). Empty means "this repository declares no compile-only command" - exactly what
        # a profile that omits the key reads as - and the pass says so in its note instead of running
        # or inventing one. Declared by each repository; it authorizes no other run above 5 s.
        compileCheck    = ''
        # Rule 22 (CANONR-0688): why a repository with compiled sources declares no compileCheck.
        compileCheckSkipReason = ''
    }
    # Rule 23 (CANONR-0711): the closing gate of the ticket's '## Release note' (TASK-FLOW 57 item D).
    releaseNote = [ordered]@{
        gate            = $false
        nonProductPaths = @('^dev/', '^\.claude/', '^(CLAUDE|AGENTS|GEMINI)\.md$', '^docs/(contracts|releases)/')
    }
    # Rule 24 (CANONR-0716): published documentation and its picture scripts, closed before window-freeze
    # (TASK-FLOW 57 item E). Folder prefix ('site/'), wildcard or file; both empty = nothing is refused.
    publishedDocs = [ordered]@{ paths = @(); scripts = @() }
    inventory   = [ordered]@{
        dimensionName        = 'dimensions'
        dimensions           = @()
        # Optional second dimension of a record: { name, values }. Empty name = none.
        secondary            = [ordered]@{ name = ''; values = @() }
        noChangePlaceholders = @('no changes', 'без изменений')
    }
    site        = [ordered]@{
        baseUrl       = ''
        locales       = @('en')
        defaultLocale = 'en'
        # HARNESS-PROFILE rule 19: document_registry/generate.ps1 writes a commit-date <lastmod> per
        # sitemap <url>; false keeps the output without it.
        sitemapLastmod = $true
    }
    harness     = [ordered]@{
        # How a harness script is spoken of in this project's hints: a map from a harness-relative
        # path (or "<cluster>/*") to the project-relative path the operator types. Absent entries
        # print the absolute harness path.
        entryPoints = [ordered]@{}
        invokePrefix = 'pwsh -NoProfile -File'
    }
    # HARNESS-PROFILE rule 10: this repository's override of the portfolio registry's console and
    # analysis values, because a build is quiet for long in one repository and not in another. Read
    # by the portfolio (portfolio/lib/registry.ps1, Resolve-PqConsoleSetting and
    # Resolve-PqAnalysisThreshold) from the profile as written, and by no per-repository runner. The
    # tree declares the names the profile may carry, so a typo is an error there (rule 4), and every
    # value is $null: "this repository says nothing", which leaves the registry's value - and, below
    # it, the built-in default - in force. A number here would mask the registry for every
    # repository that has no portfolio object, which is the opposite of an override.
    portfolio   = [ordered]@{
        console  = [ordered]@{ quietMinutes = $null; stallMinutes = $null }
        analysis = [ordered]@{ thresholds = [ordered]@{} }
    }
    # HARNESS-PROFILE rule 20 (0.27): shared Android device testing configuration.
    # Every key is optional and merges key-by-key; non-Android repositories declare nothing.
    android     = [ordered]@{
        packageId        = ''
        debugPackageId   = ''
        defaultModule    = ''
        defaultFlavor    = ''
        modules          = [ordered]@{}
        screens          = [ordered]@{}
        state            = [ordered]@{ dataStoreFiles = @() }
        log              = [ordered]@{ extraPatterns = @() }
        protectedSerials = @()
    }
    # HARNESS-PROFILE rule 21 (0.28), REPO-LAYOUT 0.13 rule 11: temp/ retention and root protection overrides.
    temp        = [ordered]@{
        archiveAfterDays      = 7
        compressAfterDays     = 30
        deleteAfterDays       = 90
        protectedDirs         = @()
        protectedFiles        = @()
        protectedFilePatterns = @()
    }
}

$Script:SzaDerivedPathKeys = @('journal', 'journalArchive', 'burnedIds', 'releaseQueue', 'releaseReady', 'releaseQueueDone')

function Get-SzaDerivedDefaults {
    <#
    .SYNOPSIS
        The defaults that follow a project's specs folder, archive folder and id pattern (HARNESS-PROFILE rule 15):
        @{ paths = @{ <the six keys above> }; grammar = @{ specFileTemplate; specFilePattern } }.
    .DESCRIPTION
        A pure function of its arguments and the shipped default tree - no profile, no project root, no cache - so a
        reader that parses a profile on its own may call it. A key it cannot derive (an empty specs folder, an empty
        id pattern) is left out and the caller keeps the shipped literal. paths.probeBaseline is deliberately not
        derived: a repository keeps that file where it already is.
    #>
    param([AllowEmptyString()][string]$SpecsDir, [AllowEmptyString()][string]$SpecArchiveDir, [AllowEmptyString()][string]$TicketIdPattern,
        [AllowEmptyCollection()][string[]]$LegacyTicketIdPatterns = @())
    $out = [ordered]@{ paths = [ordered]@{}; grammar = [ordered]@{} }
    $specs = ([string]$SpecsDir).Replace('\', '/').Trim().TrimEnd('/')
    if (-not $specs) { return $out }
    $shipped = ([string]$Script:SzaProfileDefaults.paths.specsDir) + '/'
    foreach ($key in $Script:SzaDerivedPathKeys) {
        $literal = [string]$Script:SzaProfileDefaults.paths[$key]
        if ($literal.StartsWith($shipped, [System.StringComparison]::Ordinal)) { $out.paths[$key] = $specs + '/' + $literal.Substring($shipped.Length) }
    }
    $template = [string]$Script:SzaProfileDefaults.grammar.specFileTemplate
    if ($template.StartsWith($shipped, [System.StringComparison]::Ordinal)) { $out.grammar['specFileTemplate'] = $specs + '/' + $template.Substring($shipped.Length) }
    $core = (([string]$TicketIdPattern).Trim() -replace '^\^', '') -replace '\$$', ''
    # TASK-FLOW 0.37: a migrated repository keeps the files of its closed tickets under their old ids.
    # Plain loops, not pipelines: this runs on every cold load.
    $legacyCores = @(foreach ($p in @($LegacyTicketIdPatterns)) {
        $c = (([string]$p).Trim() -replace '^\^', '') -replace '\$$', ''
        if ($c) { $c }
    })
    if ($core -and $legacyCores.Count -gt 0) { $core = '(?:' + ((@($core) + $legacyCores) -join '|') + ')' }
    if ($core) {
        $archive = ([string]$SpecArchiveDir).Replace('\', '/').Trim().TrimEnd('/')
        $head = '^' + [regex]::Escape($specs) + '/'
        if ($archive -and $archive.StartsWith($specs + '/', [System.StringComparison]::OrdinalIgnoreCase)) {
            $head = '^' + [regex]::Escape($specs) + '/(' + [regex]::Escape($archive.Substring($specs.Length + 1)) + '/)?'
        } elseif ($archive -and -not $archive.Equals($specs, [System.StringComparison]::OrdinalIgnoreCase)) {
            $head = '^(?:' + [regex]::Escape($specs) + '|' + [regex]::Escape($archive) + ')/'
        }
        $out.grammar['specFilePattern'] = $head + $core + '_(?!spec_)'
    }
    return $out
}

function Add-SzaDerivedDefaults {
    <# Fills, in the merged tree, the derived keys the profile file did not carry (rule 15). Both sections are copied
       before they are written: a section the profile does not name is still the SAME object as the shipped default
       tree, and writing into it would change the defaults for the rest of the process. #>
    param($Merged, $Declared)
    if (-not ($Merged -is [System.Collections.IDictionary])) { return }
    if (-not ($Merged['paths'] -is [System.Collections.IDictionary]) -or -not ($Merged['grammar'] -is [System.Collections.IDictionary])) { return }
    $derived = Get-SzaDerivedDefaults -SpecsDir ([string]$Merged['paths']['specsDir']) -SpecArchiveDir ([string]$Merged['paths']['specArchiveDir']) -TicketIdPattern ([string]$Merged['grammar']['ticketIdPattern']) `
        -LegacyTicketIdPatterns $Merged['grammar']['legacyTicketIdPatterns']   # empty entries are skipped there
    foreach ($section in 'paths', 'grammar') {
        $own = $null
        if (Test-SzaHasProperty -Object $Declared -Name $section) { $own = $Declared.$section }
        $copy = [ordered]@{}
        foreach ($k in @($Merged[$section].Keys)) { $copy[$k] = $Merged[$section][$k] }
        foreach ($key in @($derived[$section].Keys)) {
            if (-not (Test-SzaHasProperty -Object $own -Name $key)) { $copy[$key] = $derived[$section][$key] }
        }
        $Merged[$section] = $copy
    }
}

function Get-SzaHarnessRoot { return $Script:SzaHarnessRoot }

function Test-SzaProfilePathSet {
    # One FileDO exists call for the loader's own sets. It calls the compiled route directly, because the first call of
    # the general Test-SzaFileDoPaths costs about 70 ms of a cold load; anything that route cannot take goes to it.
    param([Parameter(Mandatory)][string[]]$Path, [string]$PathType = 'Any')
    $full = [string[]]::new($Path.Count)
    $plain = $true
    for ($i = 0; $i -lt $Path.Count; $i++) {
        $full[$i] = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path[$i])
        if ($full[$i].EndsWith('\') -and $full[$i].Contains(' ')) { $plain = $false }
    }
    if ($plain) {
        $run = Invoke-SzaFileDoFastExists -Paths $full -PathType $PathType -Step 'exists-set'
        if ($null -ne $run -and $run.Ok) { return $run.Answers }
    }
    return Test-SzaFileDoPaths -Path $full -PathType $PathType
}

function Read-SzaProfileFileSet {
    # The texts of the loader's files in one FileDO call, $false for a file that is not there; $null when the compiled
    # route cannot answer (FileDO off, a resident server, a folder or a locked file) and the caller asks step by step.
    param([Parameter(Mandatory)][string[]]$Path)
    $session = $ExecutionContext.SessionState
    if ($null -ne $session.PSVariable.GetValue('global:SzaFileDoMcpClient') -or
        $null -ne $session.PSVariable.GetValue('global:SzaFileDoTextStore')) { return $null }
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) { return $null }
    $fast = Get-SzaFileDoFast
    if ($null -eq $fast) { return $null }
    $full = [string[]]::new($Path.Count)
    for ($i = 0; $i -lt $Path.Count; $i++) { $full[$i] = $session.Path.GetUnresolvedProviderPathFromPSPath($Path[$i]) }
    # A long-lived process may hold a build of filedo-fast.cs from before this method.
    try { $run = $fast::ReadTexts($cli, $full) } catch { return $null }
    if ($null -eq $run -or -not $run.Ok) { return $null }
    return , $run.Answers
}

function Find-SzaMarkerUpward {
    param([Parameter(Mandatory)][string]$Start, [Parameter(Mandatory)][string]$Marker)
    $dir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Start)
    $chain = [System.Collections.Generic.List[string]]::new()
    while ($dir) {
        $chain.Add($dir)
        $parent = [IO.Path]::GetDirectoryName($dir)
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    if ($chain.Count -eq 0) { return $null }
    # The start itself goes first in the same call: a missing start answers $null. A start that is a file needs no
    # test of its own - nothing exists under it, so the walk continues at its folder.
    $asked = [System.Collections.Generic.List[string]]::new()
    $asked.Add($chain[0])
    foreach ($d in $chain) { $asked.Add([IO.Path]::Combine($d, $Marker)) }
    $found = @(Test-SzaProfilePathSet -Path $asked.ToArray())
    if (-not $found[0]) { return $null }
    for ($i = 0; $i -lt $chain.Count; $i++) {
        if ($found[$i + 1]) { return $chain[$i] }
    }
    return $null
}

function Get-SzaRegistryRow {
    <#
    .SYNOPSIS
        TASK-FLOW 0.104 section 79: the portfolio registry record that carries a `prefix` and whose `path` is -Path
        (with -Ancestor: -Path or a folder above it, the nearest first). $null when there is none or the registry
        cannot be read. Asked only for a folder without a profile.
    #>
    param([Parameter(Mandatory)][string]$Path, [switch]$Ancestor)
    $portfolio = $env:SZA_PORTFOLIO_ROOT
    if ([string]::IsNullOrWhiteSpace($portfolio)) { $portfolio = [IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'), '.sza', 'portfolio') }
    $file = [IO.Path]::Combine($portfolio, 'repos.json')
    if (-not [IO.File]::Exists($file)) { return $null }
    try {
        $text = [IO.File]::ReadAllText($file)
        # Most registries have no such record: those are not parsed at all.
        if ($text -notmatch '"prefix"\s*:') { return $null }
        $repos = @(($text | ConvertFrom-Json -AsHashtable)['repos'])
    } catch { return $null }
    $want = [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    $best = $null
    $bestLength = -1
    foreach ($r in $repos) {
        if ($r -isnot [System.Collections.IDictionary]) { continue }
        if ([string]$r['prefix'] -cnotmatch '^[A-Z][A-Z0-9]{5}$' -or [string]::IsNullOrWhiteSpace([string]$r['path'])) { continue }
        $root = ([string]$r['path']).Replace('/', [IO.Path]::DirectorySeparatorChar).TrimEnd('\', '/')
        $inside = $want -ieq $root -or ($Ancestor -and $want.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase))
        if ($inside -and $root.Length -gt $bestLength) {
            $best = [pscustomobject]@{ key = [string]$r['key']; path = $root; prefix = [string]$r['prefix'] }
            $bestLength = $root.Length
        }
    }
    return $best
}

function Get-SzaProjectRoot {
    <#
    .SYNOPSIS
        Absolute project root, resolved once per process by the four-step rule in the header.
    #>
    if ($Script:SzaProjectRootCache) { return $Script:SzaProjectRootCache }
    $explicit = $env:SZA_PROJECT_ROOT
    if (-not [string]::IsNullOrWhiteSpace($explicit)) {
        if (-not (Test-SzaFileDoPath -Path $explicit -PathType Container)) {
            throw "sza-profile: SZA_PROJECT_ROOT points at '$explicit', which is not a directory."
        }
        $Script:SzaProjectRootCache = (Resolve-Path -LiteralPath $explicit).Path
        return $Script:SzaProjectRootCache
    }
    $cwd = $ExecutionContext.SessionState.Path.CurrentLocation.Path
    $found = Find-SzaMarkerUpward -Start $cwd -Marker $Script:SzaProfileFileName
    # Before the harness folder's own profile: a project of one registry row has no marker of its own.
    if (-not $found) {
        $row = Get-SzaRegistryRow -Path $cwd -Ancestor
        if ($row) { $found = $row.path }
    }
    if (-not $found) { $found = Find-SzaMarkerUpward -Start $Script:SzaHarnessRoot -Marker $Script:SzaProfileFileName }
    if (-not $found) { $found = Find-SzaMarkerUpward -Start $cwd -Marker '.git' }
    if (-not $found) {
        throw ("sza-profile: cannot resolve the project root - SZA_PROJECT_ROOT is unset, no {0} above '{1}' " +
            "or above '{2}', and no .git above '{1}'. Run from inside the project or set SZA_PROJECT_ROOT.") -f
            $Script:SzaProfileFileName, $cwd, $Script:SzaHarnessRoot
    }
    $Script:SzaProjectRootCache = $found
    return $found
}

function Merge-SzaProfileNode {
    # Defaults are ordered hashtables; the profile arrives as PSCustomObject from ConvertFrom-Json.
    # Objects merge key by key, everything else (arrays, scalars, null) replaces.
    param($Default, $Override)
    $defaultIsMap = ($Default -is [System.Collections.IDictionary])
    $overrideIsMap = ($Override -is [System.Collections.IDictionary]) -or ($Override -is [pscustomobject] -and -not ($Override -is [string]))
    if (-not ($defaultIsMap -and $overrideIsMap)) { return $Override }
    $out = [ordered]@{}
    foreach ($k in $Default.Keys) { $out[$k] = $Default[$k] }
    # An object with zero properties has no `.Properties.Name` to index under StrictMode - which is
    # exactly what an empty `{}` in a profile is, and what the template's own empty sections are.
    $overrideKeys = if ($Override -is [System.Collections.IDictionary]) { @($Override.Keys) } else {
        $ks = [Collections.Generic.List[string]]::new()
        foreach ($p in $Override.PSObject.Properties) { $ks.Add($p.Name) }
        $ks.ToArray()
    }
    foreach ($k in $overrideKeys) {
        # Read with a plain assignment, never `$v = if (..) {..} else {..}`: the output of an `if`
        # EXPRESSION goes through the pipeline, which unrolls an empty array to nothing, so an
        # empty list in the profile would arrive as $null - and `@($null).Count` is 1, which is how
        # "this project declares no aliases" became one blank alias row. The same reason keeps the
        # array branch below out of a returned value: `[object[]]@(..)` stored by an expression is
        # the only shape that survives.
        $v = $null
        if ($Override -is [System.Collections.IDictionary]) { $v = $Override[$k] } else { $v = $Override.PSObject.Properties[$k].Value }
        if ($v -is [array]) { $out[$k] = [object[]]@($v); continue }
        if ($out.Contains($k)) { $out[$k] = Merge-SzaProfileNode -Default $out[$k] -Override $v }
        else { $out[$k] = $v }
    }
    return $out
}

function ConvertTo-SzaProfileObject {
    # Ordered hashtables become PSCustomObjects so callers read `$p.paths.journal` uniformly.
    param($Node)
    if ($Node -is [System.Collections.IDictionary]) {
        $o = [ordered]@{}
        foreach ($k in $Node.Keys) {
            # Same rule as in Merge-SzaProfileNode: an array is built by an expression and stored,
            # never returned from a call, so an empty one survives as an empty one.
            $child = $Node[$k]
            if ($child -is [array]) {
                $arr = [Collections.Generic.List[object]]::new()
                foreach ($item in $child) { $arr.Add((ConvertTo-SzaProfileObject $item)) }
                $o[$k] = [object[]]$arr.ToArray()
                continue
            }
            $o[$k] = ConvertTo-SzaProfileObject $child
        }
        return [pscustomobject]$o
    }
    if ($Node -is [array]) {
        $arr = [Collections.Generic.List[object]]::new()
        foreach ($item in $Node) { $arr.Add((ConvertTo-SzaProfileObject $item)) }
        return [object[]]$arr.ToArray()
    }
    return $Node
}

function Get-SzaProfile {
    <#
    .SYNOPSIS
        The merged profile as one object tree, read once per process.
    #>
    if ($Script:SzaProfileCache) { return $Script:SzaProfileCache }
    $root = Get-SzaProjectRoot
    $path = [IO.Path]::Combine($root, $Script:SzaProfileFileName)
    $hasOverridePath = -not [string]::IsNullOrWhiteSpace($env:SZA_PROFILE_PATH)
    # A test or a migration may point at another profile file without touching the project's.
    if ($hasOverridePath) { $path = $env:SZA_PROFILE_PATH }
    $stampPath = [IO.Path]::Combine($root, '.sza-canon.json')
    # Cross-scope in-process cache keyed on stamp + profile path, length, and mtime (CANONR-1219).
    $stampFi = [IO.FileInfo]::new($stampPath)
    $profFi = [IO.FileInfo]::new($path)
    $cacheKey = '{0}|{1}|{2}|{3}|{4}|{5}|{6}' -f $root, $path, $stampFi.Exists, $(if ($stampFi.Exists) { $stampFi.Length } else { -1 }), $(if ($stampFi.Exists) { $stampFi.LastWriteTimeUtc.Ticks } else { -1 }), $(if ($profFi.Exists) { $profFi.Length } else { -1 }), $(if ($profFi.Exists) { $profFi.LastWriteTimeUtc.Ticks } else { -1 })
    $appCache = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaProfileAppCache')
    if ($null -ne $appCache -and $appCache.Key -ceq $cacheKey) {
        $Script:SzaProfileCache = $appCache.Profile
        return $Script:SzaProfileCache
    }
    # HARNESS-PROFILE rule 2 and the 2026-10-17 amendment: a dev-log must never
    # inherit a root changelog or structured inventory's format by accident.
    $changelog = 'dev/CHANGELOG.md'
    # One FileDO read answers for both files: their text, or that a file is not there. Without that answer one exists
    # call and a read of each file do the same.
    $texts = Read-SzaProfileFileSet -Path $stampPath, $path
    if ($null -ne $texts) {
        $stampExists = $texts[0] -is [string]
        $profExists = $texts[1] -is [string]
    } else {
        $present = @(Test-SzaProfilePathSet -Path $stampPath, $path -PathType Leaf)
        $stampExists = $present[0]
        $profExists = $present[1]
    }
    if ($hasOverridePath -and -not $profExists) { throw "sza-profile: SZA_PROFILE_PATH points at '$path', which does not exist." }
    if ($stampExists) {
        try {
            if ($null -ne $texts) { $stampText = $texts[0] } else { $stampText = Get-SzaFileDoText -Path $stampPath }
            $stamp = $stampText | ConvertFrom-Json -AsHashtable
            if ($stamp -isnot [System.Collections.IDictionary]) { throw 'expected a JSON object' }
        } catch {
            throw "sza-profile: stamp '$stampPath' is not valid JSON object data - $($_.Exception.Message)"
        }
        Assert-SzaSchemaCarrier $stamp 'schemaVersion' 'REPO-STAMP'
        if ($stamp['ledgerShape'] -eq '2' -and -not [string]::IsNullOrWhiteSpace([string]$stamp['ledgerFile'])) {
            $changelog = [string]$stamp['ledgerFile']
        } elseif ($stamp['ledgerShape'] -in @('4', 'none')) {
            $changelog = ''
        }
    }
    $json = $null
    if ($profExists) {
        try {
            if ($null -ne $texts) { $profText = $texts[1] } else { $profText = Get-SzaFileDoText -Path $path }
            $json = $profText | ConvertFrom-Json
        } catch {
            throw "sza-profile: '$path' is not valid JSON - $($_.Exception.Message)"
        }
        Assert-SzaSchemaCarrier $json 'version' 'HARNESS-PROFILE'
        if ((Test-SzaHasProperty $json 'runner') -and (Test-SzaHasProperty $json.runner 'passCeiling')) {
            $ceiling = $json.runner.passCeiling
            if ($null -ne $ceiling -and $ceiling -isnot [pscustomobject]) {
                if ($ceiling -isnot [ValueType] -or $ceiling -is [bool] -or $ceiling -ne 0) {
                    throw 'sza-profile: runner.passCeiling requires an object, zero or null.'
                }
            } elseif ($null -ne $ceiling) {
                $checks = [Collections.Generic.List[object]]::new()
                foreach ($key in @('minutes', 'usd')) {
                    if (-not (Test-SzaHasProperty $ceiling $key)) { continue }
                    $value = $ceiling.$key
                    # HARNESS-PROFILE 0.26: usd may be a map with one value per level, and only those three keys.
                    if ($key -eq 'usd' -and $value -is [pscustomobject]) {
                        foreach ($level in @($value.PSObject.Properties | ForEach-Object { $_.Name })) {
                            if ($level -cnotin @('light', 'medium', 'hard')) {
                                throw "sza-profile: runner.passCeiling.usd.$level names no level - use light, medium or hard."
                            }
                            $checks.Add(@("usd.$level", $value.$level))
                        }
                        continue
                    }
                    $checks.Add(@($key, $value))
                }
                foreach ($check in $checks) {
                    $value = $check[1]
                    if ($null -ne $value -and ($value -isnot [ValueType] -or $value -is [bool] -or
                        $value -lt 0 -or -not [double]::IsFinite([double]$value))) {
                        throw "sza-profile: runner.passCeiling.$($check[0]) requires a positive number, zero or null."
                    }
                }
            }
        }
    }
    # TASK-FLOW 0.104 section 79: without a profile the registry row gives the id grammar.
    if (-not $profExists) {
        $row = Get-SzaRegistryRow -Path $root
        if ($row) { $json = [pscustomobject]@{ grammar = [pscustomobject]@{ ticketIdPattern = '^' + $row.prefix + '-\d{4}$' } } }
    }
    $pathsNode = Merge-SzaProfileNode -Default $Script:SzaProfileDefaults['paths'] -Override ([pscustomobject]@{ changelog = $changelog })
    $grammarNode = $Script:SzaProfileDefaults['grammar']
    if ($null -ne $json) {
        if (Test-SzaHasProperty $json 'paths') { $pathsNode = Merge-SzaProfileNode -Default $pathsNode -Override $json.paths }
        if (Test-SzaHasProperty $json 'grammar') { $grammarNode = Merge-SzaProfileNode -Default $grammarNode -Override $json.grammar }
        $derivedTarget = [ordered]@{ paths = $pathsNode; grammar = $grammarNode }
        Add-SzaDerivedDefaults -Merged $derivedTarget -Declared $json   # no profile file: nothing to do, the shipped tree derives to itself
        $pathsNode = $derivedTarget['paths']
        $grammarNode = $derivedTarget['grammar']
    }
    $out = [ordered]@{}
    foreach ($k in $Script:SzaProfileDefaults.Keys) {
        if ($k -ceq 'paths') { $out[$k] = ConvertTo-SzaProfileObject $pathsNode }
        elseif ($k -ceq 'grammar') { $out[$k] = ConvertTo-SzaProfileObject $grammarNode }
        elseif ($null -ne $json -and (Test-SzaHasProperty $json $k)) {
            $out[$k] = ConvertTo-SzaProfileObject (Merge-SzaProfileNode -Default $Script:SzaProfileDefaults[$k] -Override $json.$k)
        }
        else {
            # A shipped section is converted on its first use only, then shared by every scope of this runspace.
            # Never share PSCustomObject instances across runspaces (concurrent PSObject.Properties reads throw NullArray).
            if ($null -eq $Script:SzaProfileDefaultObjects) {
                $Script:SzaProfileDefaultObjects = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaProfileDefaultObjects')
                if ($null -eq $Script:SzaProfileDefaultObjects) {
                    $Script:SzaProfileDefaultObjects = @{}
                    $global:SzaProfileDefaultObjects = $Script:SzaProfileDefaultObjects
                }
            }
            if (-not $Script:SzaProfileDefaultObjects.ContainsKey($k)) {
                $v = $Script:SzaProfileDefaults[$k]
                if ($v -is [System.Collections.IDictionary]) { $Script:SzaProfileDefaultObjects[$k] = ConvertTo-SzaProfileObject $v }
                elseif ($v -is [array]) { $Script:SzaProfileDefaultObjects[$k] = [object[]](ConvertTo-SzaProfileObject $v) }
                else { $Script:SzaProfileDefaultObjects[$k] = $v }
            }
            $out[$k] = $Script:SzaProfileDefaultObjects[$k]
        }
    }
    if ($null -ne $json) {
        foreach ($p in $json.PSObject.Properties) {
            if (-not $out.Contains($p.Name)) { $out[$p.Name] = ConvertTo-SzaProfileObject $p.Value }
        }
    }
    $Script:SzaProfileCache = [pscustomobject]$out
    $global:SzaProfileAppCache = @{ Key = $cacheKey; Profile = $Script:SzaProfileCache }
    return $Script:SzaProfileCache
}

function Test-SzaHasProperty {
    # StrictMode-safe: an object with zero properties has no `.Properties.Name` to index.
    param($Object, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Object) { return $false }
    if ($Object -is [System.Collections.IDictionary]) { return $Object.Contains($Name) }
    return ($null -ne $Object.PSObject.Properties[$Name])
}

function Get-SzaProfileValue {
    <#
    .SYNOPSIS
        One value by dotted path, e.g. 'grammar.ticketIdPattern'. Throws on an unknown key so a
        typo cannot read as "not configured".
    #>
    param([Parameter(Mandatory)][string]$Path)
    $node = Get-SzaProfile
    foreach ($part in ($Path -split '\.')) {
        if (-not (Test-SzaHasProperty -Object $node -Name $part)) {
            throw "sza-profile: no profile value at '$Path' (stopped at '$part')."
        }
        $node = $node.$part
    }
    # A bare return is correct for both shapes here, and the two idioms that look safer are not:
    # `@(f)` around a function returning an empty array is already 0, while `,$node` and
    # `Write-Output -NoEnumerate` both hand the caller a one-element wrapper instead of the list.
    return $node
}

function Get-SzaPath {
    <#
    .SYNOPSIS
        Absolute path for a `paths.<Key>` entry. A relative value is joined onto the project root;
        an absolute one is returned as is. Separators are normalised for this OS.
    .PARAMETER Relative
        Return the profile's own (project-relative) string instead - for messages and journals.
    #>
    param([Parameter(Mandatory)][string]$Key, [switch]$Relative)
    $value = [string](Get-SzaProfileValue "paths.$Key")
    if ([string]::IsNullOrWhiteSpace($value)) { throw "sza-profile: paths.$Key is empty in the profile." }
    if ($Relative) { return $value }
    if ([System.IO.Path]::IsPathRooted($value)) { return $value }
    $joined = Join-Path (Get-SzaProjectRoot) $value
    return $joined.Replace('/', [System.IO.Path]::DirectorySeparatorChar)
}

function Get-SzaLedgerFileRef {
    <#
    .SYNOPSIS
        The `file` of a ticket's ledger row, as the row writes it (project-relative), or '' when no row names one.
    .DESCRIPTION
        Active journal first, then the archive journal. A missing or unreadable journal is an empty answer, never an
        error: the callers are readers that fall back to a directory search (TASK-FLOW rule 70, S0084 - a finished
        ticket's spec file leaves paths.specsDir with its status, so a reader that assumes the specs directory finds
        nothing, and the row is the one record that says where the file went).
    #>
    param([Parameter(Mandatory)][string]$Id, [string]$RepoRoot = '')
    if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Get-SzaProjectRoot }
    $needle = '"id"\s*:\s*"' + [regex]::Escape($Id) + '"'
    foreach ($key in 'journal', 'journalArchive') {
        try {
            $rel = Get-SzaPath $key -Relative
            $path = if ([System.IO.Path]::IsPathRooted($rel)) { $rel } else { Join-Path $RepoRoot $rel }
            if (-not (Test-SzaFileDoPath -Path $path -PathType Leaf)) { continue }
            foreach ($line in @(Get-SzaFileDoTextLines -Path $path)) {
                if ($line -notmatch $needle) { continue }
                $row = $line | ConvertFrom-Json
                $idProp = $row.PSObject.Properties['id']
                $fileProp = $row.PSObject.Properties['file']
                if ($idProp -and $fileProp -and [string]$idProp.Value -ceq $Id -and -not [string]::IsNullOrWhiteSpace([string]$fileProp.Value)) {
                    return [string]$fileProp.Value
                }
            }
        } catch { }
    }
    return ''
}

function Get-SzaSpecHomes {
    <#
    .SYNOPSIS
        The existing directories a ticket's spec file may live in, most likely first, each once: the directory the ledger
        row's `file` names (-FileRef, the caller's row), then paths.specsDir, then paths.specArchiveDir.
    .DESCRIPTION
        Reads no ledger itself - a caller that holds the row passes its `file`, one that does not gets it from
        Get-SzaLedgerFileRef. Relative values join onto -RepoRoot (default: the project root).
    #>
    param([string]$FileRef = '', [string]$RepoRoot = '')
    if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Get-SzaProjectRoot }
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($FileRef)) {
        $ref = $FileRef.Replace('/', [System.IO.Path]::DirectorySeparatorChar)
        $abs = if ([System.IO.Path]::IsPathRooted($ref)) { $ref } else { Join-Path $RepoRoot $ref }
        $candidates.Add([System.IO.Path]::GetDirectoryName($abs))
    }
    foreach ($key in 'specsDir', 'specArchiveDir') {
        try {
            $rel = Get-SzaPath $key -Relative
            $candidates.Add($(if ([System.IO.Path]::IsPathRooted($rel)) { $rel } else { Join-Path $RepoRoot $rel }))
        } catch { }
    }
    $seen = @{}
    $homes = New-Object System.Collections.Generic.List[string]
    foreach ($candidate in $candidates) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
        $full = [System.IO.Path]::GetFullPath($candidate).TrimEnd('\', '/')
        if ($seen.ContainsKey($full.ToLowerInvariant())) { continue }
        $seen[$full.ToLowerInvariant()] = $true
        if (Test-SzaFileDoPath -Path $full -PathType Container) { $homes.Add($full) }
    }
    return $homes.ToArray()
}

function Find-SzaSpecFile {
    <#
    .SYNOPSIS
        The spec file of a ticket as a FileInfo, or $null: the ledger row's own `file` when it exists, else the first
        `<Id>*.md` in the row's directory, paths.specsDir, then paths.specArchiveDir (TASK-FLOW rule 70).
    #>
    param([Parameter(Mandatory)][string]$Id, [string]$FileRef = '', [string]$RepoRoot = '')
    if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Get-SzaProjectRoot }
    if ([string]::IsNullOrWhiteSpace($FileRef)) { $FileRef = Get-SzaLedgerFileRef -Id $Id -RepoRoot $RepoRoot }
    if (-not [string]::IsNullOrWhiteSpace($FileRef)) {
        $ref = $FileRef.Replace('/', [System.IO.Path]::DirectorySeparatorChar)
        $abs = if ([System.IO.Path]::IsPathRooted($ref)) { $ref } else { Join-Path $RepoRoot $ref }
        # native-guard: returns the FileInfo object, reads nothing; runs before the wrapper loads (filedo:FILEDO-1439)
        if (Test-Path -LiteralPath $abs -PathType Leaf) { return (Get-Item -LiteralPath $abs) }
    }
    foreach ($dir in @(Get-SzaSpecHomes -FileRef $FileRef -RepoRoot $RepoRoot)) {
        $found = Get-SzaFileDoChildFiles -Path $dir -Filter "$Id*.md" | Select-Object -First 1
        if ($found) { return $found }
    }
    return $null
}

function Get-SzaSpecTitleFromFile {
    <#
    .SYNOPSIS
        The title of a ticket read from its spec file's first level-1 heading, or '' - the fallback of a reader whose
        ledger row carries no name. The file is found through Find-SzaSpecFile, so a spec that already moved into the
        archive directory still answers.
    #>
    param([Parameter(Mandatory)][string]$Id, [string]$FileRef = '', [string]$RepoRoot = '')
    $file = Find-SzaSpecFile -Id $Id -FileRef $FileRef -RepoRoot $RepoRoot
    if (-not $file) { return '' }
    # ReadAllLines, not a foreach over ReadLines: leaving the loop by return keeps the spec open in a long-lived
    # runner, and the agent's write of the same spec is then refused.
    foreach ($line in @(Get-SzaFileDoTextLines -Path $file.FullName)) {
        if ($line -match '^#\s+(?:' + [regex]::Escape($Id) + '\s*[-:]\s*)?(?<title>.+)$') {
            return $Matches['title'].Trim()
        }
    }
    return ''
}

function Test-SzaSlashCommand {
    <#
    .SYNOPSIS
        Whether a Claude Code session started in -Root can run the slash command -Name.
    .DESCRIPTION
        A plain name is a project or user command (<commandsDir>/<name>.md, ~/.claude/commands/<name>.md)
        or skill (.claude/skills/<name>/SKILL.md, ~/.claude/skills/<name>/SKILL.md). 'sza:<skill>' is the
        plugin's own skill, looked up beside this harness; a harness copied out of the plugin cannot see
        that folder and answers true, because the plugin is installed at user scope. Any other
        '<plugin>:<name>' is not checked and answers true.
    #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Root, [string]$CommandsDir = '.claude/commands')
    if ($Name -match '^(?<plugin>[^:]+):(?<skill>.+)$') {
        if ($Matches['plugin'] -cne 'sza') { return $true }
        $skillsDir = Join-Path (Split-Path -Parent (Split-Path -Parent $Script:SzaHarnessRoot)) 'skills'
        if (-not (Test-SzaFileDoPath -Path $skillsDir -PathType Container)) { return $true }
        return (Test-SzaFileDoPath -Path (Join-Path $skillsDir "$($Matches['skill'])\SKILL.md") -PathType Leaf)
    }
    $userDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    $commands = if ([System.IO.Path]::IsPathRooted($CommandsDir)) { $CommandsDir } else { Join-Path $Root $CommandsDir }
    $candidates = @(
        (Join-Path $commands "$Name.md"),
        (Join-Path $Root ".claude\skills\$Name\SKILL.md"),
        (Join-Path $userDir "commands\$Name.md"),
        (Join-Path $userDir "skills\$Name\SKILL.md"))
    return (@(Test-SzaFileDoPaths -Path $candidates -PathType Leaf) -contains $true)
}

function Resolve-SzaPromptTemplate {
    <#
    .SYNOPSIS
        The prompt template a queue child is actually sent: @{ template; replaced; command }.
    .DESCRIPTION
        A template that opens with /<name> keeps its form only when Test-SzaSlashCommand finds that
        command; otherwise it is replaced by the shared default, the plugin's lifecycle skill, and
        replaced names the missing command. The CLI reports no error for an unknown command - the child
        gets the text as a plain prompt and improvises a pipeline of its own (S0038 in StreamsPlayer_mob,
        2026-10-28, sent '/spec-all' that the repository never had). A plain-text template passes as is.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Template, [string]$Root = (Get-SzaProjectRoot), [string]$CommandsDir = '')
    $default = [string]$Script:SzaProfileDefaults.runner.promptTemplate
    if ([string]::IsNullOrWhiteSpace($Template)) { return @{ template = $default; replaced = $false; command = '' } }
    if ($Template -notmatch '^/(?<name>[A-Za-z0-9_:-]+)') { return @{ template = $Template; replaced = $false; command = '' } }
    $name = $Matches['name']
    if (-not $CommandsDir) { $CommandsDir = [string](Get-SzaProfileValue 'paths.commandsDir') }
    if (Test-SzaSlashCommand -Name $name -Root $Root -CommandsDir $CommandsDir) { return @{ template = $Template; replaced = $false; command = $name } }
    return @{ template = $default; replaced = $true; command = $name }
}

function Get-SzaEnvName {
    <#
    .SYNOPSIS
        The full environment-variable name for a harness variable: '<envPrefix>_<Suffix>'.
    #>
    param([Parameter(Mandatory)][string]$Suffix)
    return ('{0}_{1}' -f (Get-SzaProfileValue 'envPrefix'), $Suffix)
}

function Get-SzaEnv {
    param([Parameter(Mandatory)][string]$Suffix)
    return [System.Environment]::GetEnvironmentVariable((Get-SzaEnvName $Suffix))
}

function Set-SzaEnv {
    # $null or '' removes the variable, matching `$env:X = $null`.
    param([Parameter(Mandatory)][string]$Suffix, [AllowNull()][AllowEmptyString()][string]$Value)
    [System.Environment]::SetEnvironmentVariable((Get-SzaEnvName $Suffix), $Value)
}

function Get-SzaHarnessScript {
    <#
    .SYNOPSIS
        Absolute path of a sibling harness script by its harness-relative path.
    #>
    param([Parameter(Mandatory)][string]$RelativePath)
    $p = Join-Path $Script:SzaHarnessRoot ($RelativePath -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    if (-not (Test-SzaFileDoPath -Path $p -PathType Leaf)) { throw "sza-profile: harness script '$RelativePath' is missing at '$p'." }
    return $p
}

function Get-SzaInvocation {
    <#
    .SYNOPSIS
        How the operator invokes a harness script in THIS project, for hints and messages:
        the profile's entry point when one is mapped, the absolute harness path otherwise.
    #>
    param([Parameter(Mandatory)][string]$RelativePath, [string]$Arguments = '')
    $map = Get-SzaProfileValue 'harness.entryPoints'
    $prefix = [string](Get-SzaProfileValue 'harness.invokePrefix')
    $target = $null
    if (Test-SzaHasProperty -Object $map -Name $RelativePath) { $target = [string]$map.$RelativePath }
    if (-not $target) {
        $cluster = ($RelativePath -split '/')[0]
        $wild = "$cluster/*"
        if (Test-SzaHasProperty -Object $map -Name $wild) {
            $target = ([string]$map.$wild) -replace '\*$', (Split-Path $RelativePath -Leaf)
        }
    }
    if (-not $target) { $target = Join-Path $Script:SzaHarnessRoot $RelativePath }
    $line = "$prefix $target"
    if ($Arguments) { $line += " $Arguments" }
    return $line
}

function Get-SzaHook {
    <#
    .SYNOPSIS
        Absolute path of a project hook script named in `hooks.<Key>`, or $null when unset.
    #>
    param([Parameter(Mandatory)][string]$Key)
    $value = Get-SzaProfileValue "hooks.$Key"
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) { return $null }
    $s = [string]$value
    if ([System.IO.Path]::IsPathRooted($s)) { return $s }
    return (Join-Path (Get-SzaProjectRoot) $s)
}

# Show-SzaHelp, the -Help switch of a harness CLI. Loaded on the first call: the dot-source puts the real function
# into this call's scope, over the stub.
function Show-SzaHelp {
    param([Parameter(Mandatory)][string]$Path)
    . (Join-Path $PSScriptRoot '_help.ps1')
    Show-SzaHelp -Path $Path
}

# CANONR-1574: the refusal of a -Status word the profile vocabulary does not hold, or $null for a known word. The
# text is the one the former ValidateSet attribute printed (ticket gate vector row 1).
function Get-SzaStatusRefusal {
    param([AllowEmptyString()][string]$Status)
    $words = @(Get-SzaProfileValue 'grammar.statusVocabulary')
    if ($words -contains $Status) { return $null }
    return ("Cannot validate argument on parameter 'Status'. The argument `"$Status`" does not belong to the set `"$($words -join ',')`" " +
        'specified by the ValidateSet attribute. Supply an argument that is in the set and then try the command again.')
}

function Test-SzaStatusName {
    param([Parameter(Mandatory)][string]$Status)
    return ((Get-SzaProfileValue 'grammar.statusVocabulary') -contains $Status)
}

function Get-SzaAgentProcesses {
    <#
    .SYNOPSIS
        Live agent-runtime processes (locks.agentProcessNames), with CommandLine, or @().
        Windows-only by construction (Win32_Process); elsewhere it answers empty and the callers
        that read it treat "no headless child" as the honest answer.
    #>
    $names = @((Get-SzaProfileValue 'locks.agentProcessNames') | ForEach-Object { [string]$_ })
    if ($names.Count -eq 0) { return @() }
    if (-not (Test-SzaFileDoCliOperation 'query processes') -and -not (Get-Command Get-CimInstance -ErrorAction SilentlyContinue)) { return @() }
    $nameSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$names, [System.StringComparer]::OrdinalIgnoreCase)
    try {
        return @(Get-SzaFileDoProcesses -Details | Where-Object { $nameSet.Contains([string]$_.Name) } | ForEach-Object {
            [pscustomobject]@{
                ProcessId       = $_.ProcessId
                ParentProcessId = $_.ParentProcessId
                Name            = $_.Name
                Path            = $_.Path
                CommandLine     = $_.CommandLine
                CPU             = $_.CPU
                CreationDate    = if ($null -ne $_.StartedAtUtc) { ([datetime]$_.StartedAtUtc).ToLocalTime() } else { $null }
            }
        })
    } catch {
        return @()
    }
}

function Get-SzaTicketIdFragment {
    <#
    .SYNOPSIS
        The ticket-id pattern without its ^ and $ anchors, for embedding in a larger regex.
    #>
    # TASK-FLOW 0.37: after a prefix migration the fragment is a group of every shape, so the old ids still match.
    $cores = @((Get-SzaTicketIdPatterns) | ForEach-Object { ($_ -replace '^\^', '') -replace '\$$', '' })
    if ($cores.Count -eq 1) { return $cores[0] }
    return '(?:' + ($cores -join '|') + ')'
}

function Test-SzaTicketId {
    <#
    .SYNOPSIS
        Whether a string is a ticket id under the profile's grammar.ticketIdPattern (default '^S\d{4}$').
        Case-insensitive, as the -match it replaces always was.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Id)
    foreach ($p in (Get-SzaTicketIdPatterns)) {
        if ([regex]::IsMatch([string]$Id, $p, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) { return $true }
    }
    return $false
}

function Get-SzaTicketIdPatterns {
    <#
    .SYNOPSIS
        Every id shape this repository has carried: grammar.ticketIdPattern first, then grammar.legacyTicketIdPatterns
        (TASK-FLOW 0.37 rule 2 - a prefix migration keeps the old ids of closed tickets and the aliases of renamed ones).
    #>
    if ($null -ne $Script:SzaTicketIdPatternsCache) { return $Script:SzaTicketIdPatternsCache }
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add([string](Get-SzaProfileValue 'grammar.ticketIdPattern'))
    foreach ($p in @(Get-SzaProfileValue 'grammar.legacyTicketIdPatterns')) {
        if ($p -and -not $out.Contains([string]$p)) { $out.Add([string]$p) }
    }
    # Enumerated on purpose: every caller wraps the call in @() or walks it with foreach.
    $Script:SzaTicketIdPatternsCache = $out.ToArray()
    return $Script:SzaTicketIdPatternsCache
}

function Get-SzaLegacyTicketIdSpecs {
    <# Prefix and width of each legacy id shape of the allocatable form '^<prefix>\d{N}$'; another form is skipped. #>
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($p in @(Get-SzaProfileValue 'grammar.legacyTicketIdPatterns')) {
        $m = [regex]::Match([string]$p, '^\^(?<prefix>[A-Za-z][A-Za-z0-9-]*)\\d\{(?<width>[1-9][0-9]*)\}\$$')
        if ($m.Success) { $out.Add([pscustomobject]@{ pattern = [string]$p; prefix = $m.Groups['prefix'].Value; width = [int]$m.Groups['width'].Value }) }
    }
    return $out.ToArray()
}

function Get-SzaTicketIdSpec {
    <#
    .SYNOPSIS
        The id grammar split into what an id is made of: a fixed literal prefix and a fixed-width decimal
        (TASK-FLOW rule 2). '^S\d{4}$' is S + 4 digits, '^SP-\d{4}$' is SP- + 4 digits. Only allocation and
        number parsing need this; a pattern of another shape still validates ids (Test-SzaTicketId) but
        cannot allocate one, so it throws here and says why.
    #>
    $pattern = [string](Get-SzaProfileValue 'grammar.ticketIdPattern')
    $m = [regex]::Match($pattern, '^\^(?<prefix>[A-Za-z][A-Za-z0-9-]*)\\d\{(?<width>[1-9][0-9]*)\}\$$')
    if (-not $m.Success) {
        throw "sza-profile: grammar.ticketIdPattern '$pattern' cannot allocate ids - it must be '^<prefix>\d{N}`$', a literal prefix and a fixed-width decimal (TASK-FLOW rule 2)."
    }
    $prefix = $m.Groups['prefix'].Value
    $width = [int]$m.Groups['width'].Value
    return [pscustomobject]@{ pattern = $pattern; prefix = $prefix; width = $width; display = $prefix + ('#' * $width) }
}

function Get-SzaTicketIdDisplay {
    <# The grammar as a person reads it: S#### by default, SP-#### for a project that numbers SP-0001. #>
    try { return (Get-SzaTicketIdSpec).display } catch { return [string](Get-SzaProfileValue 'grammar.ticketIdPattern') }
}

function ConvertTo-SzaTicketNumber {
    <# The number inside an id, or $null when the string is not an id of this grammar. #>
    param([AllowNull()][AllowEmptyString()][string]$Id)
    $spec = Get-SzaTicketIdSpec
    $m = [regex]::Match([string]$Id, '^' + [regex]::Escape($spec.prefix) + '(?<n>\d{' + $spec.width + '})$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($m.Success) { return [int]$m.Groups['n'].Value }
    # TASK-FLOW 0.37: an id of a legacy shape keeps its number, so the next id continues after it.
    foreach ($l in (Get-SzaLegacyTicketIdSpecs)) {
        $m = [regex]::Match([string]$Id, '^' + [regex]::Escape($l.prefix) + '(?<n>\d{' + $l.width + '})$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($m.Success) { return [int]$m.Groups['n'].Value }
    }
    return $null
}

function Format-SzaTicketId {
    <# The id for a number: the prefix and the number zero-padded to the grammar's width. #>
    param([Parameter(Mandatory)][int]$Number)
    $spec = Get-SzaTicketIdSpec
    return $spec.prefix + ([string]$Number).PadLeft($spec.width, '0')
}

function Get-SzaProbeFormRegexForId {
    <#
    .SYNOPSIS
        The profile's probe form pinned to one ticket id (probes.formRegexForId with {Id} filled).
    #>
    param([Parameter(Mandatory)][string]$Id)
    $template = [string](Get-SzaProfileValue 'probes.formRegexForId')
    return [regex]($template.Replace('{Id}', [regex]::Escape($Id)))
}

function Get-SzaProbeCallExample {
    <#
    .SYNOPSIS
        A probe call as the operator would write it for this ticket, from probes.callTemplate.
    #>
    param([Parameter(Mandatory)][string]$Id, [string]$Message = '..')
    $template = [string](Get-SzaProfileValue 'probes.callTemplate')
    return $template.Replace('{Id}', $Id).Replace('{Message}', $Message)
}
