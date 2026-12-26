Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization

''' <summary>
''' Input control kind rendered by the Guided Skill Launch Card for a SkillFieldDescriptor.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SkillFieldKind
    ProjectPicker = 0
    TicketPicker = 1
    TextInput = 2
    RuntimePicker = 3
    ChoicePicker = 4
    Toggle = 5
End Enum

''' <summary>
''' High-level execution mode for a workflow skill entry in the command palette.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SkillExecutionMode
    InteractiveSession = 0
    VoiceCapture = 1
    DraftCapture = 2
End Enum

''' <summary>
''' Selectable option inside a ChoicePicker skill field.
''' </summary>
Public Class SkillFieldOption
    Public Property Value As String = ""
    Public Property Label As String = ""
    Public Property Description As String = ""

    Public Function Clone() As SkillFieldOption
        Return New SkillFieldOption With {
            .Value = If(Value, ""),
            .Label = If(Label, ""),
            .Description = If(Description, "")
        }
    End Function
End Class

''' <summary>
''' Focused input field definition for a guided workflow skill launch card (2-3 fields per skill).
''' </summary>
Public Class SkillFieldDescriptor
    Public Property Key As String = ""
    Public Property Label As String = ""
    Public Property Kind As SkillFieldKind = SkillFieldKind.TextInput
    Public Property IsRequired As Boolean = False
    Public Property DefaultValue As String = ""
    Public Property Placeholder As String = ""
    Public Property HelpText As String = ""
    Public Property Options As New List(Of SkillFieldOption)()
    Public Property DependsOnFieldKey As String = ""
    Public Property TriggersDestructiveOnValue As String = ""

    Public Function Clone() As SkillFieldDescriptor
        Dim copy As New SkillFieldDescriptor With {
            .Key = If(Key, ""),
            .Label = If(Label, ""),
            .Kind = Kind,
            .IsRequired = IsRequired,
            .DefaultValue = If(DefaultValue, ""),
            .Placeholder = If(Placeholder, ""),
            .HelpText = If(HelpText, ""),
            .Options = New List(Of SkillFieldOption)(),
            .DependsOnFieldKey = If(DependsOnFieldKey, ""),
            .TriggersDestructiveOnValue = If(TriggersDestructiveOnValue, "")
        }
        If Options IsNot Nothing Then
            For Each opt In Options
                If opt IsNot Nothing Then
                    copy.Options.Add(opt.Clone())
                End If
            Next
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Read-only YAML frontmatter parsed from an installed skills/*/SKILL.md file.
''' </summary>
Public Class SkillFrontmatterInfo
    Public Property SkillName As String = ""
    Public Property Description As String = ""
    Public Property FilePath As String = ""
    Public Property DisableModelInvocation As Boolean = False

    Public Function Clone() As SkillFrontmatterInfo
        Return New SkillFrontmatterInfo With {
            .SkillName = If(SkillName, ""),
            .Description = If(Description, ""),
            .FilePath = If(FilePath, ""),
            .DisableModelInvocation = DisableModelInvocation
        }
    End Function
End Class

''' <summary>
''' Structured definition of one guided workflow skill displayed in the command palette and launch card.
''' </summary>
Public Class SkillDescriptor
    Public Property Id As String = ""
    Public Property SkillName As String = ""
    Public Property AlternateSkillNames As New List(Of String)()
    Public Property Title As String = ""
    Public Property Summary As String = ""
    Public Property TooltipDescription As String = ""
    Public Property SlashCommandTemplate As String = ""
    Public Property PromptTemplate As String = ""
    Public Property ExecutionMode As SkillExecutionMode = SkillExecutionMode.InteractiveSession
    Public Property DefaultScope As SessionScopeKind = SessionScopeKind.Project
    Public Property DefaultRuntime As SessionRuntimeKind = SessionRuntimeKind.Claude
    Public Property SafetyKind As PaletteSafetyKind = PaletteSafetyKind.Routine
    Public Property SafetyWarning As String = ""
    Public Property IsBuiltIn As Boolean = True
    Public Property RequiresVoiceHook As Boolean = False
    Public Property CanonicalRepoRoleRequired As String = ""
    Public Property Keywords As New List(Of String)()
    Public Property Fields As New List(Of SkillFieldDescriptor)()
    Public Property DiscoveredSkillFile As String = ""

    ''' <summary>
    ''' Evaluates the effective safety classification after applying field-driven escalations
    ''' (for example, canon consolidation with deploy enabled escalates to DestructiveOneWay).
    ''' </summary>
    Public Function ResolveEffectiveSafetyKind(fieldValues As IDictionary(Of String, String)) As PaletteSafetyKind
        Dim effective = SafetyKind
        If fieldValues Is Nothing OrElse Fields Is Nothing Then Return effective

        For Each field In Fields
            If field Is Nothing OrElse String.IsNullOrWhiteSpace(field.TriggersDestructiveOnValue) Then Continue For
            Dim rawValue = LookupFieldValue(fieldValues, field.Key)
            If String.IsNullOrWhiteSpace(rawValue) Then Continue For
            If MatchesDestructiveTrigger(rawValue.Trim(), field.TriggersDestructiveOnValue.Trim()) Then
                Return PaletteSafetyKind.DestructiveOneWay
            End If
        Next

        Return effective
    End Function

    ''' <summary>
    ''' Returns the plain-language safety warning banner text for the effective field values.
    ''' </summary>
    Public Function ResolveEffectiveSafetyWarning(fieldValues As IDictionary(Of String, String)) As String
        Dim effective = ResolveEffectiveSafetyKind(fieldValues)
        If effective = PaletteSafetyKind.Routine Then Return ""

        If effective = PaletteSafetyKind.DestructiveOneWay AndAlso
           SafetyKind <> PaletteSafetyKind.DestructiveOneWay AndAlso
           String.Equals(SkillName, "consolidate", StringComparison.OrdinalIgnoreCase) Then
            Return "Public deploy enabled: this consolidation run can commit, push, bump the canon version, and update consumer plugins. Explicit confirmation is required."
        End If

        If Not String.IsNullOrWhiteSpace(SafetyWarning) Then
            Return SafetyWarning.Trim()
        End If

        If effective = PaletteSafetyKind.DestructiveOneWay Then
            Return "This action can publish public changes, push tags, or make irreversible updates. Explicit confirmation is required."
        End If
        Return "This workflow requires explicit owner confirmation before starting."
    End Function

    ''' <summary>
    ''' Converts this skill definition into a palette index item, preserving honest muted availability reasons.
    ''' </summary>
    Public Function ToPaletteItem(Optional availability As SkillAvailabilityResult = Nothing) As PaletteItem
        Dim isAvailable = True
        Dim mutedReason = ""

        If availability IsNot Nothing Then
            isAvailable = availability.IsAvailable
            mutedReason = If(availability.IsAvailable, "", If(availability.MutedReason, "").Trim())
        ElseIf RequiresVoiceHook AndAlso Not PaletteVoiceHooks.IsVoiceAvailable Then
            isAvailable = False
            mutedReason = SkillCatalogService.VoiceNotConfiguredReason
        End If

        Dim subtitle = If(Not String.IsNullOrWhiteSpace(Summary), Summary.Trim(), If(TooltipDescription, "").Trim())
        Dim item As New PaletteItem With {
            .Id = If(Id, "").Trim(),
            .Title = If(Title, "").Trim(),
            .Subtitle = subtitle,
            .Category = PaletteCategory.WorkflowSkills,
            .Kind = PaletteItemKind.WorkflowSkill,
            .IsArchived = False,
            .IsOpenActive = True,
            .IsAvailable = isAvailable,
            .UnavailableReason = mutedReason,
            .SafetyKind = SafetyKind,
            .SafetyWarning = If(SafetyWarning, "").Trim(),
            .ActionPayload = If(Id, "").Trim()
        }

        If Not String.IsNullOrWhiteSpace(SkillName) Then
            item.Keywords.Add(SkillName.Trim())
        End If
        If AlternateSkillNames IsNot Nothing Then
            For Each alt In AlternateSkillNames
                If Not String.IsNullOrWhiteSpace(alt) Then
                    item.Keywords.Add(alt.Trim())
                End If
            Next
        End If
        If Keywords IsNot Nothing Then
            For Each kw In Keywords
                If Not String.IsNullOrWhiteSpace(kw) Then
                    item.Keywords.Add(kw.Trim())
                End If
            Next
        End If

        Return item
    End Function

    Public Function Clone() As SkillDescriptor
        Dim copy As New SkillDescriptor With {
            .Id = If(Id, ""),
            .SkillName = If(SkillName, ""),
            .AlternateSkillNames = New List(Of String)(),
            .Title = If(Title, ""),
            .Summary = If(Summary, ""),
            .TooltipDescription = If(TooltipDescription, ""),
            .SlashCommandTemplate = If(SlashCommandTemplate, ""),
            .PromptTemplate = If(PromptTemplate, ""),
            .ExecutionMode = ExecutionMode,
            .DefaultScope = DefaultScope,
            .DefaultRuntime = DefaultRuntime,
            .SafetyKind = SafetyKind,
            .SafetyWarning = If(SafetyWarning, ""),
            .IsBuiltIn = IsBuiltIn,
            .RequiresVoiceHook = RequiresVoiceHook,
            .CanonicalRepoRoleRequired = If(CanonicalRepoRoleRequired, ""),
            .Keywords = New List(Of String)(),
            .Fields = New List(Of SkillFieldDescriptor)(),
            .DiscoveredSkillFile = If(DiscoveredSkillFile, "")
        }
        If AlternateSkillNames IsNot Nothing Then
            copy.AlternateSkillNames.AddRange(AlternateSkillNames)
        End If
        If Keywords IsNot Nothing Then
            copy.Keywords.AddRange(Keywords)
        End If
        If Fields IsNot Nothing Then
            For Each field In Fields
                If field IsNot Nothing Then
                    copy.Fields.Add(field.Clone())
                End If
            Next
        End If
        Return copy
    End Function

    Private Shared Function LookupFieldValue(values As IDictionary(Of String, String), key As String) As String
        If values Is Nothing OrElse String.IsNullOrWhiteSpace(key) Then Return ""
        Dim exact As String = Nothing
        If values.TryGetValue(key, exact) Then
            Return If(exact, "")
        End If
        For Each kv As KeyValuePair(Of String, String) In values
            If String.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase) Then
                Return If(kv.Value, "")
            End If
        Next
        Return ""
    End Function

    Private Shared Function MatchesDestructiveTrigger(actual As String, trigger As String) As Boolean
        If String.Equals(actual, trigger, StringComparison.OrdinalIgnoreCase) Then Return True
        If String.Equals(trigger, "true", StringComparison.OrdinalIgnoreCase) Then
            Return String.Equals(actual, "yes", StringComparison.OrdinalIgnoreCase) OrElse
                   String.Equals(actual, "1", StringComparison.OrdinalIgnoreCase) OrElse
                   String.Equals(actual, "on", StringComparison.OrdinalIgnoreCase)
        End If
        Return False
    End Function
End Class

''' <summary>
''' Read-only catalog of the 10 built-in guided SZA workflow skills (each with 2-3 focused fields)
''' enriched by frontmatter discovery across installed skills/*/SKILL.md files via FileDoCli.
''' </summary>
Public NotInheritable Class SkillCatalogService
    Public Const SkillSpecAllId As String = "skill:spec-all"
    Public Const SkillSpecQuizId As String = "skill:spec-quiz"
    Public Const SkillSpecDraftId As String = "skill:spec-draft"
    Public Const SkillVoiceCaptureId As String = "skill:voice-capture"
    Public Const SkillScenId As String = "skill:scen"
    Public Const SkillReleaseId As String = "skill:release"
    Public Const SkillStorePublishId As String = "skill:store-publish"
    Public Const SkillContractSyncId As String = "skill:contract-sync"
    Public Const SkillConsolidateId As String = "skill:consolidate"
    Public Const SkillLabRunId As String = "skill:lab-run"

    Public Const VoiceNotConfiguredReason As String = "Voice capture is not configured yet. Enable a voice input provider in settings to dictate tasks."

    Private Shared ReadOnly DefaultInstanceLock As New Object()
    Private Shared _defaultInstance As SkillCatalogService

    Private ReadOnly _skillsRoots As New List(Of String)()

    Public Sub New(Optional skillsRoots As IEnumerable(Of String) = Nothing)
        If skillsRoots IsNot Nothing Then
            For Each root In skillsRoots
                If Not String.IsNullOrWhiteSpace(root) Then
                    _skillsRoots.Add(root.Trim())
                End If
            Next
        Else
            Dim canonRoot = PqCli.CanonRoot
            If Not String.IsNullOrWhiteSpace(canonRoot) Then
                _skillsRoots.Add(Path.Combine(canonRoot, "skills"))
            End If
        End If
    End Sub

    Public Shared ReadOnly Property DefaultInstance As SkillCatalogService
        Get
            SyncLock DefaultInstanceLock
                If _defaultInstance Is Nothing Then
                    _defaultInstance = New SkillCatalogService()
                End If
                Return _defaultInstance
            End SyncLock
        End Get
    End Property

    ''' <summary>
    ''' Returns fresh clones of all 10 built-in guided workflow skill descriptors (each with 2-3 fields).
    ''' </summary>
    Public Function GetBuiltInSkills() As List(Of SkillDescriptor)
        Dim skills As New List(Of SkillDescriptor)(10)

        ' 1. Single-ticket run (spec-all / spec-to-audit)
        skills.Add(New SkillDescriptor With {
            .Id = SkillSpecAllId,
            .SkillName = "spec-all",
            .AlternateSkillNames = New List(Of String) From {"spec-to-audit"},
            .Title = "Single-Ticket Run",
            .Summary = "Run one ticket through spec, plan, implementation, verification, and audit.",
            .TooltipDescription = "Runs one ticket through the full SZA lifecycle to audit.",
            .SlashCommandTemplate = "/sza:spec-all {ticket}",
            .PromptTemplate = "Work ticket {ticket} in {project} through the full lifecycle to audit.",
            .ExecutionMode = SkillExecutionMode.InteractiveSession,
            .DefaultScope = SessionScopeKind.Ticket,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.Routine,
            .Keywords = New List(Of String) From {"ticket", "lifecycle", "audit", "spec-all", "spec-to-audit", "implement"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                MakeProjectField(isRequired:=True, helpText:="Repository that owns the target ticket."),
                MakeTicketField(isRequired:=True, dependsOn:="project", helpText:="Ticket id to run through the lifecycle."),
                MakeRuntimeField(helpText:="AI runtime/provider used for the interactive session.")
            }
        })

        ' 2. Project or portfolio quiz (spec-quiz)
        skills.Add(New SkillDescriptor With {
            .Id = SkillSpecQuizId,
            .SkillName = "spec-quiz",
            .AlternateSkillNames = New List(Of String) From {"sq"},
            .Title = "Project or Portfolio Quiz",
            .Summary = "Clear open questions and approvals for one project or the whole portfolio.",
            .TooltipDescription = "Clears BlockQuestions by applying researched recommendations and asking the owner the rest.",
            .SlashCommandTemplate = "/sza:spec-quiz {scopeArg}",
            .PromptTemplate = "Run an interactive quiz to clear open blocking questions ({scopeArg}).",
            .ExecutionMode = SkillExecutionMode.InteractiveSession,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.Routine,
            .Keywords = New List(Of String) From {"quiz", "questions", "approvals", "spec-quiz", "sq", "unblock"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                New SkillFieldDescriptor With {
                    .Key = "scope",
                    .Label = "Scope",
                    .Kind = SkillFieldKind.ChoicePicker,
                    .IsRequired = True,
                    .DefaultValue = "project",
                    .HelpText = "Choose whether to quiz one project or the entire portfolio.",
                    .Options = New List(Of SkillFieldOption) From {
                        New SkillFieldOption With {.Value = "project", .Label = "Single project", .Description = "Quiz blocking questions in the selected project."},
                        New SkillFieldOption With {.Value = "portfolio", .Label = "Whole portfolio", .Description = "Quiz blocking questions across all registered projects."}
                    }
                },
                MakeProjectField(isRequired:=False, helpText:="Target project (used when Scope is Single project)."),
                MakeRuntimeField(helpText:="AI runtime/provider used for the quiz session.")
            }
        })

        ' 3. New draft capture (spec-draft)
        skills.Add(New SkillDescriptor With {
            .Id = SkillSpecDraftId,
            .SkillName = "spec-draft",
            .Title = "New Draft Capture",
            .Summary = "Capture an idea or bug verbatim as a Draft ticket in a project queue.",
            .TooltipDescription = "Parks a new idea or bug verbatim as a Draft specification.",
            .SlashCommandTemplate = "/sza:spec-draft {remarks}",
            .PromptTemplate = "Capture this idea or bug verbatim as a Draft ticket in {project}: {remarks}",
            .ExecutionMode = SkillExecutionMode.DraftCapture,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.Routine,
            .Keywords = New List(Of String) From {"draft", "new", "ticket", "bug", "idea", "capture", "spec-draft"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                MakeProjectField(isRequired:=True, helpText:="Target project queue for the new Draft ticket."),
                New SkillFieldDescriptor With {
                    .Key = "remarks",
                    .Label = "Task summary / remarks",
                    .Kind = SkillFieldKind.TextInput,
                    .IsRequired = True,
                    .Placeholder = "Describe the bug or idea verbatim..",
                    .HelpText = "Captured verbatim in the new Draft ticket."
                },
                MakeRuntimeField(helpText:="AI runtime/provider used if opening an interactive capture session.")
            }
        })

        ' 4. Voice task capture (PaletteVoiceHooks / SessionVoiceInputRegistry)
        skills.Add(New SkillDescriptor With {
            .Id = SkillVoiceCaptureId,
            .SkillName = "voice-capture",
            .Title = "Voice Task Capture",
            .Summary = "Dictate a new task or search query by voice using the configured voice hook.",
            .TooltipDescription = "Routes voice capture through PaletteVoiceHooks and SessionVoiceInputRegistry.",
            .SlashCommandTemplate = "",
            .PromptTemplate = "Capture a task dictated by voice.",
            .ExecutionMode = SkillExecutionMode.VoiceCapture,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.Routine,
            .RequiresVoiceHook = True,
            .Keywords = New List(Of String) From {"voice", "mic", "microphone", "dictate", "speech", "capture"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                MakeProjectField(isRequired:=False, helpText:="Optional default project for the dictated task."),
                MakeTicketField(isRequired:=False, dependsOn:="project", helpText:="Optional related ticket id.")
            }
        })

        ' 5. Live UX scenario (scen)
        skills.Add(New SkillDescriptor With {
            .Id = SkillScenId,
            .SkillName = "scen",
            .Title = "Live UX Scenario",
            .Summary = "Walk a live scenario as a novice user and file bug or UX tickets.",
            .TooltipDescription = "Runs a live scenario on device, stage, or web and visually inspects each screen.",
            .SlashCommandTemplate = "/sza:scen {remarks}",
            .PromptTemplate = "Run this live UX scenario in {project} and inspect each screen as a novice: {remarks}",
            .ExecutionMode = SkillExecutionMode.InteractiveSession,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.Routine,
            .Keywords = New List(Of String) From {"scenario", "ux", "walk", "novice", "scen", "live"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                MakeProjectField(isRequired:=True, helpText:="Project whose app or site will be walked live."),
                New SkillFieldDescriptor With {
                    .Key = "remarks",
                    .Label = "Scenario description",
                    .Kind = SkillFieldKind.TextInput,
                    .IsRequired = True,
                    .Placeholder = "Describe the user flow to walk live..",
                    .HelpText = "Exact steps or goal to evaluate as a novice."
                },
                MakeRuntimeField(helpText:="AI runtime/provider used for the scenario session.")
            }
        })

        ' 6. Release preparation (release - DestructiveOneWay)
        skills.Add(New SkillDescriptor With {
            .Id = SkillReleaseId,
            .SkillName = "release",
            .Title = "Release Preparation",
            .Summary = "Run release preflight, version tag, release notes, and public publish flow.",
            .TooltipDescription = "Public release workflow: preflight, tag, notes, publish, and proof.",
            .SlashCommandTemplate = "/sza:release {remarks}",
            .PromptTemplate = "Prepare and run the approved release workflow for {project}. Remarks: {remarks}",
            .ExecutionMode = SkillExecutionMode.InteractiveSession,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.DestructiveOneWay,
            .SafetyWarning = "Public release guardrail: this workflow can create version tags, publish to public channels, and update release ledgers. Explicit confirmation is required before starting.",
            .Keywords = New List(Of String) From {"release", "publish", "tag", "preflight", "version", "notes"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                MakeProjectField(isRequired:=True, helpText:="Project to prepare or release."),
                New SkillFieldDescriptor With {
                    .Key = "remarks",
                    .Label = "Version or release notes",
                    .Kind = SkillFieldKind.TextInput,
                    .IsRequired = False,
                    .Placeholder = "Optional version note or channel scope..",
                    .HelpText = "Optional target version note or preflight focus."
                },
                MakeRuntimeField(helpText:="AI runtime/provider used for the release session.")
            }
        })

        ' 7. Store staging (store-publish - DestructiveOneWay)
        skills.Add(New SkillDescriptor With {
            .Id = SkillStorePublishId,
            .SkillName = "store-publish",
            .Title = "Store Staging",
            .Summary = "Stage or publish artifacts and listings for GitHub, winget, MS Store, or Play.",
            .TooltipDescription = "Stages and publishes builds or listings to external store channels.",
            .SlashCommandTemplate = "/sza:store-publish {mode}",
            .PromptTemplate = "Run store staging for {project} targeting channel '{mode}'.",
            .ExecutionMode = SkillExecutionMode.InteractiveSession,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.DestructiveOneWay,
            .SafetyWarning = "Store-channel guardrail: this workflow targets external public store channels (GitHub Release, winget, Microsoft Store, or Google Play). Explicit confirmation is required before starting.",
            .Keywords = New List(Of String) From {"store", "publish", "staging", "winget", "msstore", "google-play", "github"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                MakeProjectField(isRequired:=True, helpText:="Project whose package or listing will be staged."),
                New SkillFieldDescriptor With {
                    .Key = "mode",
                    .Label = "Store channel",
                    .Kind = SkillFieldKind.ChoicePicker,
                    .IsRequired = True,
                    .DefaultValue = "github",
                    .HelpText = "Select the target store or release channel.",
                    .Options = New List(Of SkillFieldOption) From {
                        New SkillFieldOption With {.Value = "github", .Label = "GitHub Release", .Description = "GitHub Release assets and notes."},
                        New SkillFieldOption With {.Value = "winget", .Label = "winget", .Description = "Windows Package Manager manifest PR."},
                        New SkillFieldOption With {.Value = "msstore", .Label = "Microsoft Store", .Description = "Partner Center / MS Store submission."},
                        New SkillFieldOption With {.Value = "google-play", .Label = "Google Play", .Description = "Google Play Console track and listing."}
                    }
                },
                MakeRuntimeField(helpText:="AI runtime/provider used for store staging.")
            }
        })

        ' 8. Contract sync (contract-sync)
        skills.Add(New SkillDescriptor With {
            .Id = SkillContractSyncId,
            .SkillName = "contract-sync",
            .Title = "Contract Sync",
            .Summary = "Check, sync, or propose updates to shared contracts against the catalog.",
            .TooltipDescription = "Syncs shared contracts, copies, pointers, registry, and proposals.",
            .SlashCommandTemplate = "/sza:contract-sync {mode}",
            .PromptTemplate = "Run contract sync for {project} in mode '{mode}'.",
            .ExecutionMode = SkillExecutionMode.InteractiveSession,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.Routine,
            .Keywords = New List(Of String) From {"contracts", "sync", "catalog", "proposal", "contract-sync"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                MakeProjectField(isRequired:=True, helpText:="Project whose contracts will be checked or synced."),
                New SkillFieldDescriptor With {
                    .Key = "mode",
                    .Label = "Mode",
                    .Kind = SkillFieldKind.ChoicePicker,
                    .IsRequired = True,
                    .DefaultValue = "check",
                    .HelpText = "Choose read-only check, sync, or new proposal draft.",
                    .Options = New List(Of SkillFieldOption) From {
                        New SkillFieldOption With {.Value = "check", .Label = "Check", .Description = "Read-only drift and version check."},
                        New SkillFieldOption With {.Value = "sync", .Label = "Sync", .Description = "Update local pointers and copies from catalog."},
                        New SkillFieldOption With {.Value = "propose", .Label = "Propose", .Description = "Draft a new contract proposal."}
                    }
                },
                MakeRuntimeField(helpText:="AI runtime/provider used for contract sync.")
            }
        })

        ' 9. Canon consolidation (consolidate - ConfirmRequired; DestructiveOneWay when deploy=true)
        skills.Add(New SkillDescriptor With {
            .Id = SkillConsolidateId,
            .SkillName = "consolidate",
            .Title = "Canon Consolidation",
            .Summary = "Consolidate open contract proposals and canon tickets, with optional deploy.",
            .TooltipDescription = "Runs a canon consolidation round on open proposals and canon tickets.",
            .SlashCommandTemplate = "/sza:consolidate {deployArg}",
            .PromptTemplate = "Run a canon consolidation round ({deployArg}). Remarks: {remarks}",
            .ExecutionMode = SkillExecutionMode.InteractiveSession,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.ConfirmRequired,
            .SafetyWarning = "Canon consolidation modifies the shared contracts catalog and closes accepted proposals. Explicit confirmation is required before starting.",
            .CanonicalRepoRoleRequired = "canon-home",
            .Keywords = New List(Of String) From {"consolidate", "canon", "proposals", "deploy", "round"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                New SkillFieldDescriptor With {
                    .Key = "deploy",
                    .Label = "Deploy after round",
                    .Kind = SkillFieldKind.Toggle,
                    .IsRequired = False,
                    .DefaultValue = "false",
                    .HelpText = "When enabled, escalates to one-way confirmation (commits, pushes, and bumps version).",
                    .TriggersDestructiveOnValue = "true"
                },
                New SkillFieldDescriptor With {
                    .Key = "remarks",
                    .Label = "Round remarks",
                    .Kind = SkillFieldKind.TextInput,
                    .IsRequired = False,
                    .Placeholder = "Optional focus or proposal filter..",
                    .HelpText = "Optional scope notes for this consolidation round."
                },
                MakeRuntimeField(helpText:="AI runtime/provider used for consolidation.")
            }
        })

        ' 10. Lab run (lab-run - ConfirmRequired)
        skills.Add(New SkillDescriptor With {
            .Id = SkillLabRunId,
            .SkillName = "lab-run",
            .Title = "Lab Run",
            .Summary = "Run a cross-device lab scenario, lease nodes, measure, and file findings.",
            .TooltipDescription = "Executes a standing named lab scenario across leased devices and nodes.",
            .SlashCommandTemplate = "/sza:lab-run {remarks}",
            .PromptTemplate = "Run cross-device lab scenario for {project}: {remarks}",
            .ExecutionMode = SkillExecutionMode.InteractiveSession,
            .DefaultScope = SessionScopeKind.Project,
            .DefaultRuntime = SessionRuntimeKind.Claude,
            .SafetyKind = PaletteSafetyKind.ConfirmRequired,
            .SafetyWarning = "Standing lab run: leases lab devices and nodes and runs an extended scenario without editing product code. Explicit confirmation is required before starting.",
            .Keywords = New List(Of String) From {"lab", "scenario", "exchange", "devices", "lab-run", "measure"},
            .Fields = New List(Of SkillFieldDescriptor) From {
                MakeProjectField(isRequired:=True, helpText:="Project owning the lab scenario or target app."),
                New SkillFieldDescriptor With {
                    .Key = "remarks",
                    .Label = "Scenario id / scope",
                    .Kind = SkillFieldKind.TextInput,
                    .IsRequired = True,
                    .Placeholder = "Enter scenario id or lab goal..",
                    .HelpText = "Required scenario id or explicit lab goal."
                },
                MakeRuntimeField(helpText:="AI runtime/provider used for the lab run.")
            }
        })

        Return skills
    End Function

    ''' <summary>
    ''' Returns all built-in skills enriched with discovered SKILL.md frontmatter, plus optional additional
    ''' discovered skills not already represented by built-in names or aliases.
    ''' </summary>
    Public Function GetAllSkills(Optional includeDiscovered As Boolean = True) As List(Of SkillDescriptor)
        Dim skills = GetBuiltInSkills()
        Dim discovered = DiscoverInstalledFrontmatter()
        If discovered.Count = 0 Then Return skills

        Dim byName As New Dictionary(Of String, SkillDescriptor)(StringComparer.OrdinalIgnoreCase)
        For Each sk In skills
            If Not String.IsNullOrWhiteSpace(sk.SkillName) Then
                byName(sk.SkillName.Trim()) = sk
            End If
            If sk.AlternateSkillNames IsNot Nothing Then
                For Each alt In sk.AlternateSkillNames
                    If Not String.IsNullOrWhiteSpace(alt) Then
                        byName(alt.Trim()) = sk
                    End If
                Next
            End If
        Next

        For Each fm In discovered
            If fm Is Nothing OrElse String.IsNullOrWhiteSpace(fm.SkillName) Then Continue For
            Dim key = fm.SkillName.Trim()
            Dim existing As SkillDescriptor = Nothing
            If byName.TryGetValue(key, existing) Then
                If String.IsNullOrWhiteSpace(existing.DiscoveredSkillFile) Then
                    existing.DiscoveredSkillFile = fm.FilePath
                End If
                If Not String.IsNullOrWhiteSpace(fm.Description) Then
                    existing.TooltipDescription = fm.Description
                End If
            ElseIf includeDiscovered Then
                Dim extra As New SkillDescriptor With {
                    .Id = "skill:" & key,
                    .SkillName = key,
                    .Title = FormatDisplayTitle(key),
                    .Summary = If(String.IsNullOrWhiteSpace(fm.Description), "Installed workflow skill.", fm.Description),
                    .TooltipDescription = If(fm.Description, ""),
                    .SlashCommandTemplate = "/sza:" & key,
                    .PromptTemplate = $"Run workflow skill '{key}' for {{project}}.",
                    .ExecutionMode = SkillExecutionMode.InteractiveSession,
                    .DefaultScope = SessionScopeKind.Project,
                    .DefaultRuntime = SessionRuntimeKind.Claude,
                    .SafetyKind = PaletteSafetyKind.Routine,
                    .IsBuiltIn = False,
                    .DiscoveredSkillFile = fm.FilePath,
                    .Keywords = New List(Of String) From {key, "discovered", "skill"},
                    .Fields = New List(Of SkillFieldDescriptor) From {
                        MakeProjectField(isRequired:=True, helpText:="Target project for this workflow skill."),
                        MakeRuntimeField(helpText:="AI runtime/provider used for the interactive session.")
                    }
                }
                skills.Add(extra)
                byName(key) = extra
            End If
        Next

        Return skills
    End Function

    ''' <summary>
    ''' Looks up a skill by canonical id (e.g. 'skill:spec-all'), skill name, or alternate alias.
    ''' </summary>
    Public Function GetSkillById(skillIdOrName As String) As SkillDescriptor
        If String.IsNullOrWhiteSpace(skillIdOrName) Then Return Nothing
        Dim needle = skillIdOrName.Trim()
        Dim stripped = If(needle.StartsWith("skill:", StringComparison.OrdinalIgnoreCase), needle.Substring(6).Trim(), needle)

        Dim all = GetAllSkills(includeDiscovered:=True)
        For Each sk In all
            If String.Equals(sk.Id, needle, StringComparison.OrdinalIgnoreCase) Then Return sk.Clone()
            If String.Equals(sk.SkillName, stripped, StringComparison.OrdinalIgnoreCase) Then Return sk.Clone()
            If sk.AlternateSkillNames IsNot Nothing Then
                For Each alt In sk.AlternateSkillNames
                    If String.Equals(alt, stripped, StringComparison.OrdinalIgnoreCase) Then Return sk.Clone()
                Next
            End If
        Next
        Return Nothing
    End Function

    ''' <summary>
    ''' Converts catalog skills into PaletteItem entries for PaletteIndexService.
    ''' </summary>
    Public Function BuildPaletteItems(
        Optional availabilityEvaluator As Func(Of SkillDescriptor, SkillAvailabilityResult) = Nothing,
        Optional includeDiscovered As Boolean = False
    ) As List(Of PaletteItem)
        Dim skills = GetAllSkills(includeDiscovered:=includeDiscovered)
        Dim items As New List(Of PaletteItem)(skills.Count)
        For Each sk In skills
            Dim avail As SkillAvailabilityResult = Nothing
            If availabilityEvaluator IsNot Nothing Then
                Try
                    avail = availabilityEvaluator(sk.Clone())
                Catch
                    avail = Nothing
                End Try
            End If
            items.Add(sk.ToPaletteItem(avail))
        Next
        Return items
    End Function

    ''' <summary>
    ''' Scans configured skills roots read-only for */SKILL.md files and extracts YAML frontmatter.
    ''' </summary>
    Public Function DiscoverInstalledFrontmatter() As List(Of SkillFrontmatterInfo)
        Dim results As New List(Of SkillFrontmatterInfo)()
        Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        For Each root In _skillsRoots
            If String.IsNullOrWhiteSpace(root) OrElse Not Directory.Exists(root) Then Continue For
            Dim subdirs As String()
            Try
                subdirs = FileDoCli.ListChildDirectories(root)
            Catch
                Continue For
            End Try
            Array.Sort(subdirs, StringComparer.OrdinalIgnoreCase)

            For Each subDir In subdirs
                Dim skillFile = Path.Combine(subDir, "SKILL.md")
                If Not File.Exists(skillFile) Then Continue For
                Dim content = ReadSkillFileShared(skillFile)
                If String.IsNullOrWhiteSpace(content) Then Continue For
                Dim info = ParseSkillFrontmatter(content, skillFile)
                If info Is Nothing Then Continue For
                If String.IsNullOrWhiteSpace(info.SkillName) Then
                    info.SkillName = Path.GetFileName(subDir)
                End If
                If String.IsNullOrWhiteSpace(info.SkillName) Then Continue For
                If seen.Add(info.SkillName.Trim()) Then
                    results.Add(info)
                End If
            Next
        Next

        Return results
    End Function

    ''' <summary>
    ''' Parses minimal YAML frontmatter (name, description, disable-model-invocation) from SKILL.md text.
    ''' </summary>
    Public Shared Function ParseSkillFrontmatter(markdownText As String, Optional filePath As String = "") As SkillFrontmatterInfo
        If String.IsNullOrWhiteSpace(markdownText) Then Return Nothing
        Dim normalized = markdownText.Replace(ControlChars.CrLf, ControlChars.Lf.ToString()).Replace(ControlChars.Cr, ControlChars.Lf)
        If normalized.Length > 0 AndAlso normalized(0) = ChrW(&HFEFF) Then
            normalized = normalized.Substring(1)
        End If
        If Not normalized.StartsWith("---" & ControlChars.Lf, StringComparison.Ordinal) Then Return Nothing

        Dim lines = normalized.Split(ControlChars.Lf)
        Dim endIdx = -1
        For i = 1 To lines.Length - 1
            If lines(i).Trim() = "---" Then
                endIdx = i
                Exit For
            End If
        Next
        If endIdx < 0 Then Return Nothing

        Dim info As New SkillFrontmatterInfo With {
            .FilePath = If(filePath, "").Trim()
        }

        Dim iLine = 1
        While iLine < endIdx
            Dim line = lines(iLine)
            Dim colonPos = line.IndexOf(":"c)
            If colonPos <= 0 Then
                iLine += 1
                Continue While
            End If

            Dim key = line.Substring(0, colonPos).Trim().ToLowerInvariant()
            Dim rawVal = line.Substring(colonPos + 1).Trim()

            Dim resolvedVal As String
            If rawVal = "|" OrElse rawVal = ">" OrElse rawVal = "|-" OrElse rawVal = ">-" Then
                Dim blockParts As New List(Of String)()
                iLine += 1
                While iLine < endIdx
                    Dim nextLine = lines(iLine)
                    If nextLine.Length > 0 AndAlso (nextLine(0) = " "c OrElse nextLine(0) = ControlChars.Tab) Then
                        blockParts.Add(nextLine.Trim())
                        iLine += 1
                    Else
                        Exit While
                    End If
                End While
                resolvedVal = String.Join(" ", blockParts).Trim()
            Else
                resolvedVal = UnquoteYamlScalar(rawVal)
                iLine += 1
            End If

            Select Case key
                Case "name"
                    info.SkillName = resolvedVal
                Case "description"
                    info.Description = resolvedVal
                Case "disable-model-invocation"
                    info.DisableModelInvocation = String.Equals(resolvedVal, "true", StringComparison.OrdinalIgnoreCase)
            End Select
        End While

        If String.IsNullOrWhiteSpace(info.SkillName) AndAlso String.IsNullOrWhiteSpace(info.Description) Then
            Return Nothing
        End If
        Return info
    End Function

    Private Shared Function ReadSkillFileShared(filePath As String) As String
        Try
            Return FileDoCli.ReadAllText(filePath)
        Catch ex As IOException
            Try
                Using fs As New FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite Or FileShare.Delete)
                    Using sr As New StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks:=True)
                        Return sr.ReadToEnd()
                    End Using
                End Using
            Catch
                Return ""
            End Try
        Catch
            Return ""
        End Try
    End Function

    Private Shared Function UnquoteYamlScalar(value As String) As String
        If String.IsNullOrEmpty(value) Then Return ""
        If value.Length >= 2 Then
            If value.StartsWith("'", StringComparison.Ordinal) AndAlso value.EndsWith("'", StringComparison.Ordinal) Then
                Return value.Substring(1, value.Length - 2).Replace("''", "'")
            End If
            If value.StartsWith("""", StringComparison.Ordinal) AndAlso value.EndsWith("""", StringComparison.Ordinal) Then
                Return value.Substring(1, value.Length - 2).Replace("""""", """")
            End If
        End If
        Return value
    End Function

    Private Shared Function FormatDisplayTitle(skillName As String) As String
        If String.IsNullOrWhiteSpace(skillName) Then Return "Workflow Skill"
        Dim parts = skillName.Trim().Split({"-"c, "_"c}, StringSplitOptions.RemoveEmptyEntries)
        For i = 0 To parts.Length - 1
            Dim p = parts(i)
            If p.Length > 0 Then
                parts(i) = Char.ToUpperInvariant(p(0)).ToString(CultureInfo.InvariantCulture) & If(p.Length > 1, p.Substring(1), "")
            End If
        Next
        Return String.Join(" ", parts)
    End Function

    Private Shared Function MakeProjectField(isRequired As Boolean, helpText As String) As SkillFieldDescriptor
        Return New SkillFieldDescriptor With {
            .Key = "project",
            .Label = "Target project",
            .Kind = SkillFieldKind.ProjectPicker,
            .IsRequired = isRequired,
            .Placeholder = "Select a registered project..",
            .HelpText = helpText
        }
    End Function

    Private Shared Function MakeTicketField(isRequired As Boolean, dependsOn As String, helpText As String) As SkillFieldDescriptor
        Return New SkillFieldDescriptor With {
            .Key = "ticket",
            .Label = "Ticket",
            .Kind = SkillFieldKind.TicketPicker,
            .IsRequired = isRequired,
            .DependsOnFieldKey = If(dependsOn, ""),
            .Placeholder = "Select or type a ticket id..",
            .HelpText = helpText
        }
    End Function

    Private Shared Function MakeRuntimeField(helpText As String) As SkillFieldDescriptor
        Return New SkillFieldDescriptor With {
            .Key = "runtime",
            .Label = "AI runtime / provider",
            .Kind = SkillFieldKind.RuntimePicker,
            .IsRequired = False,
            .DefaultValue = SessionRuntimeKind.Claude.ToString(),
            .HelpText = helpText
        }
    End Function
End Class
