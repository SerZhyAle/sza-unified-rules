# Whose act is it: an agent's or the owner's (/spec-quiz --do, owner-acts.ps1).
#
# Dot-source this file; it defines functions only. The owner list is judged FIRST and always wins, so no wording of a
# ticket ("the agent may", "on the stage") turns one of these acts into agent work. An act that matches neither
# list is the owner's.

$script:OwnerActRules = @(
    @{ why = 'a release or publication'; pattern = 'releas|publi(sh|c)|\btag(ged|ging)?\b|\bpush|submi(t|ssion)|upload|deploy|\bstore\b|winget|partner center|play console|marketplace|\bpost\b(?!-)|\bsend\b' }
    @{ why = 'money'; pattern = '\bpay|\bbuy\b|purchas|billing|\bpric|subscri|\$\d|\bcredit' }
    @{ why = 'an account or a secret'; pattern = 'sign[ -]?(in|out|up|ing)|log[ -]?in|account|console|password|passphrase|token|secret|2fa|consent|api[ -]?key|certificate|keystore|captcha' }
    @{ why = 'a permission'; pattern = 'grant|permission|allow|approv|authori[sz]|\bUAC\b|\baccept(?!ance)' }
    @{ why = 'a switch left off'; pattern = 'enabl|turn(ed|ing)? (it )?(on|off)|switch|toggle|opt[ -]?in' }
    @{ why = 'a physical act or the owner''s own device'; pattern = 'by ear|listen|outdoor|\bwalk|\bdriv|\bcar\b|plug|cable|hardware|physical|\bowner|\byour\b|\bown (phone|watch|tablet|pc|data)|real (phone|watch|device)|SZAMEDIA' }
    @{ why = 'a destructive step'; pattern = 'delet|\bwip(e|ing)|uninstall|\b(re)?format(s|ting)?\b|factory|\berase|\bdrop\b|reset|force' }
)

$script:AgentActPattern = '\b(staging2?|stage (machine|vm)|on the stage|emulator|avd|windows sandbox|test (phone|device|machine|watch|tablet)|screenshot|captur|local build|build locally|compile)'

function Get-OwnerActClass([string] $Text) {
    # 'release build' names a build configuration, not a release.
    $Text = $Text -replace '(?i)\brelease[- ](build|binary|apk|variant|configuration)s?\b', 'optimized $1'
    foreach ($rule in $script:OwnerActRules) {
        if ($Text -match ('(?i)' + $rule.pattern)) { return @{ class = 'owner'; why = $rule.why } }
    }
    if ($Text -match ('(?i)' + $script:AgentActPattern)) { return @{ class = 'agent'; why = 'reversible work on a test machine or a local build' } }
    return @{ class = 'owner'; why = 'not recognised as reversible agent work' }
}

# The owner's acts are shown as sittings: everything of one kind that is done in one place, at one time. The id is
# the row key. The set is fixed, so the daily list cannot grow past it however many tickets wait.
$script:OwnerSittings = [ordered]@{
    'go'          = @{ title = 'Start the releases whose go is recorded in the ticket'; why = 'a release starts only from you, for the product and version you named' }
    'release'     = @{ title = 'Decide on releases, store submissions and public posts'; why = 'a release or publication' }
    'money'       = @{ title = 'Pay or change a subscription'; why = 'money' }
    'account'     = @{ title = 'Sign in, or work in a console under your account'; why = 'an account or a secret' }
    'permission'  = @{ title = 'Give a permission'; why = 'a permission' }
    'switch'      = @{ title = 'Turn on a switch you left off, for the check that needs it'; why = 'a switch left off' }
    'physical'    = @{ title = 'Hands, ears or your own device'; why = 'a physical act or the owner''s own device' }
    'destructive' = @{ title = 'Confirm a step that removes something'; why = 'a destructive step' }
    'unsorted'    = @{ title = 'Look through: no rule says an agent may do it'; why = 'not recognised as reversible agent work' }
}

# The sitting of an owner act (or of all acts of one ticket, joined). It only chooses the row: whether the act is the
# owner's was decided by Get-OwnerActClass, and no answer here makes it agent work.
function Get-OwnerActSitting([string] $Text) {
    # A version or a build named by the word 'release' says nothing about what the owner has to do.
    $Text = $Text -replace '(?i)\brelease[- ](build|binary|apk|variant|configuration|ticket)s?\b|\breleased\b|\b(last|next) release\b', ' '
    if ($Text -match '(?i)turned on by the owner|only the person (may )?turns? on') { return 'switch' }
    $best = 'unsorted'; $bestCount = 0
    foreach ($rule in $script:OwnerActRules) {
        $count = [regex]::Matches($Text, $rule.pattern, 'IgnoreCase').Count
        # 'reset' or 'delete' is often one step of a walk; it names the sitting only when nothing else does.
        if ($count -le $bestCount -or ($bestCount -and $rule.why -ceq 'a destructive step')) { continue }
        $bestCount = $count
        $best = @($script:OwnerSittings.Keys | Where-Object { $script:OwnerSittings[$_].why -ceq $rule.why })[0]
    }
    if ($best -ceq 'release' -and $Text -match '(?i)\b(owner go|go given) \d{4}-\d\d-\d\d') { return 'go' }
    return $best
}

# The day an act may start ('on or after 2026-12-29'), or '' when it names none.
function Get-OwnerActNotBefore([string] $Text) {
    if ($Text -match '(?i)\bon(?: or |/)after (\d{4}-\d\d-\d\d)') { return $Matches[1] }
    return ''
}
