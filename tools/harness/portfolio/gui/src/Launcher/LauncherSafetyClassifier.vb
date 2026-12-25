Option Explicit On
Option Strict On

Imports System.Text.RegularExpressions

''' <summary>
''' Result of evaluating whether a launcher action or custom preset is one-way, destructive,
''' or explicitly marked for confirmation before execution.
''' Force flags (--force, -Force, -y, --yes) never bypass these safety checks.
''' </summary>
Public Class LauncherSafetyAssessment
    Public Property RequiresConfirmation As Boolean = False
    Public Property IsOneWayOrDestructive As Boolean = False
    Public Property IsPresetRequired As Boolean = False
    Public Property IsDeployWithoutDryRun As Boolean = False
    Public Property MatchedKeywords As New List(Of String)()
    Public Property Reason As String = ""
    Public Property ConfirmationTitle As String = ""
    Public Property ConfirmationDetails As String = ""

    ''' <summary>
    ''' Safety checks on destructive or one-way actions can never be bypassed by force flags.
    ''' </summary>
    Public ReadOnly Property CanForceBypass As Boolean
        Get
            Return False
        End Get
    End Property

    Public Function Clone() As LauncherSafetyAssessment
        Dim copy As New LauncherSafetyAssessment With {
            .RequiresConfirmation = RequiresConfirmation,
            .IsOneWayOrDestructive = IsOneWayOrDestructive,
            .IsPresetRequired = IsPresetRequired,
            .IsDeployWithoutDryRun = IsDeployWithoutDryRun,
            .Reason = If(Reason, ""),
            .ConfirmationTitle = If(ConfirmationTitle, ""),
            .ConfirmationDetails = If(ConfirmationDetails, ""),
            .MatchedKeywords = New List(Of String)()
        }
        If MatchedKeywords IsNot Nothing Then
            copy.MatchedKeywords.AddRange(MatchedKeywords)
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Single source of truth for destructive, release, publish, tag, push, store, and preset-gated
''' confirmation classification shared by discovery, custom presets, execution, and UI dialogs.
''' </summary>
Public NotInheritable Class LauncherSafetyClassifier
    Private Shared ReadOnly DeployScriptRegex As New Regex(
        "(?i)(?:^|[\s\\/\-_.:""'])deploy\.ps1(?:\b|$)",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly DeployWordRegex As New Regex(
        "(?i)(?:^|[\s\\/\-_.:""'])deploy(?:$|[\s\\/\-_.:""'])",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly DryRunFlagRegex As New Regex(
        "(?i)(?:^|\s)(?:-DryRun|--dry-run)(?:\b|$)",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly OneWayActionRegex As New Regex(
        "(?i)(?:^|[\s\\/\-_.:""'])(?:release|publish|upload|submit|ship|push|tag|msstore|winget|google-play|play-publish|play-store|play-upload|play-release|play-console|store-publish|store-submission|store-submit|delete|destroy|wipe|reset|purge|uninstall|format)(?:$|[\s\\/\-_.:""'])",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly PlayPhraseRegex As New Regex(
        "(?i)(?:\bgoogle\s+play\b|\bplay\s+(?:store|console|publish|upload|submit|release)\b|\b(?:publish|upload|submit|release)\s+(?:to\s+)?(?:google\s+)?play\b|(?:^|[\s\\/\-_.:""'])play\.ps1(?:\b|$)|\bpublish(?:[A-Za-z0-9_]*Play[A-Za-z0-9_]*|Bundle|Apk)\b)",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly GitTagOrPushRegex As New Regex(
        "(?i)\bgit\s+(?:push|tag)\b",
        RegexOptions.Compiled Or RegexOptions.CultureInvariant)

    Private Shared ReadOnly TrimBoundaryChars As Char() = {
        " "c, ControlChars.Tab, "\"c, "/"c, "-"c, "_"c, "."c, ":"c, """"c, "'"c
    }

    Private Sub New()
    End Sub

    Public Shared Function HasDryRunFlag(commandLine As String) As Boolean
        If String.IsNullOrWhiteSpace(commandLine) Then Return False
        Return DryRunFlagRegex.IsMatch(commandLine)
    End Function

    Public Shared Function IsDeployWithoutDryRun(name As String, commandLine As String) As Boolean
        Dim combined = If(name, "") & " " & If(commandLine, "")
        If String.IsNullOrWhiteSpace(combined) Then Return False
        Return DeployScriptRegex.IsMatch(combined) AndAlso Not HasDryRunFlag(commandLine)
    End Function

    ''' <summary>
    ''' Classifies whether an action requires an explicit confirmation card before execution.
    ''' Passing --force, -Force, -y, or --yes inside commandLine never suppresses classification.
    ''' </summary>
    Public Shared Function Classify(
        name As String,
        commandLine As String,
        Optional requireConfirmationPreset As Boolean = False,
        Optional confirmationWarning As String = "") As LauncherSafetyAssessment

        Dim assessment As New LauncherSafetyAssessment With {
            .IsPresetRequired = requireConfirmationPreset
        }

        Dim safeName = If(name, "").Trim()
        Dim safeCmd = If(commandLine, "").Trim()
        Dim combined = (safeName & " " & safeCmd).Trim()
        Dim warning = If(confirmationWarning, "").Trim()

        Dim hasDeploy = combined.Length > 0 AndAlso DeployScriptRegex.IsMatch(combined)
        Dim hasDryRun = HasDryRunFlag(safeCmd)
        Dim deployNoDryRun = hasDeploy AndAlso Not hasDryRun
        assessment.IsDeployWithoutDryRun = deployNoDryRun

        Dim scrubbed = combined
        If hasDeploy AndAlso hasDryRun Then
            scrubbed = DeployScriptRegex.Replace(scrubbed, " ")
            scrubbed = DeployWordRegex.Replace(scrubbed, " ")
        End If

        Dim keywords As New List(Of String)()
        Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim addKeyword As Action(Of String) = Sub(raw As String)
                                                  Dim cleaned = If(raw, "").Trim(TrimBoundaryChars).ToLowerInvariant()
                                                  If cleaned.Length > 0 AndAlso seen.Add(cleaned) Then
                                                      keywords.Add(cleaned)
                                                  End If
                                              End Sub

        If deployNoDryRun Then
            addKeyword("deploy.ps1 (without -DryRun)")
        End If

        If scrubbed.Length > 0 Then
            For Each m As Match In GitTagOrPushRegex.Matches(scrubbed)
                If m.Success Then addKeyword(m.Value)
            Next
            For Each m As Match In PlayPhraseRegex.Matches(scrubbed)
                If m.Success Then addKeyword(m.Value)
            Next
            For Each m As Match In OneWayActionRegex.Matches(scrubbed)
                If m.Success Then addKeyword(m.Value)
            Next
        End If

        Dim baseDestructive = scrubbed.Length > 0 AndAlso ProjectWorkspaceState.IsDestructiveScriptCommand("", scrubbed)
        If baseDestructive AndAlso keywords.Count = 0 Then
            Dim baseReason = ProjectWorkspaceState.GetDestructiveScriptReason("", scrubbed)
            Dim kwMatch = Regex.Match(baseReason, "'([^']+)'")
            If kwMatch.Success Then
                addKeyword(kwMatch.Groups(1).Value)
            Else
                addKeyword("destructive")
            End If
        End If

        assessment.MatchedKeywords = keywords
        assessment.IsOneWayOrDestructive = deployNoDryRun OrElse baseDestructive OrElse keywords.Count > 0
        assessment.RequiresConfirmation = assessment.IsOneWayOrDestructive OrElse requireConfirmationPreset

        If assessment.RequiresConfirmation Then
            If deployNoDryRun Then
                assessment.ConfirmationTitle = "Confirm one-way deploy action"
                assessment.Reason = If(warning.Length > 0,
                                       warning,
                                       "Running deploy.ps1 without -DryRun performs a one-way publish or commit step.")
            ElseIf assessment.IsOneWayOrDestructive Then
                assessment.ConfirmationTitle = "Confirm destructive or publish action"
                If warning.Length > 0 Then
                    assessment.Reason = warning
                ElseIf keywords.Count > 0 Then
                    assessment.Reason = $"Command performs a potentially destructive or one-way action ({String.Join(", ", keywords)})."
                Else
                    assessment.Reason = "Command performs a potentially destructive or one-way action."
                End If
            Else
                assessment.ConfirmationTitle = "Confirm preset execution"
                assessment.Reason = If(warning.Length > 0,
                                       warning,
                                       "This preset requires explicit confirmation before running.")
            End If

            Dim label = If(safeName.Length > 0, safeName, safeCmd)
            assessment.ConfirmationDetails = $"Action: {label}{Environment.NewLine}Reason: {assessment.Reason}{Environment.NewLine}Review the command carefully before continuing - force flags cannot skip this check."
        End If

        Return assessment
    End Function

    Public Shared Function ClassifyAction(
        action As LauncherAction,
        Optional effectiveCommandLineOverride As String = Nothing) As LauncherSafetyAssessment

        If action Is Nothing Then Return New LauncherSafetyAssessment()
        Dim effectiveCmd = If(effectiveCommandLineOverride IsNot Nothing, effectiveCommandLineOverride, action.CommandLine)
        Dim presetFlag = action.IsCustomPreset AndAlso action.RequireConfirmation
        Dim assessment = Classify(action.Name, effectiveCmd, presetFlag, action.ConfirmationReason)

        If Not assessment.RequiresConfirmation AndAlso action.RequireConfirmation Then
            assessment.IsPresetRequired = True
            assessment.RequiresConfirmation = True
            assessment.ConfirmationTitle = "Confirm action execution"
            assessment.Reason = If(String.IsNullOrWhiteSpace(action.ConfirmationReason),
                                   "This action requires explicit confirmation before running.",
                                   action.ConfirmationReason.Trim())
            assessment.ConfirmationDetails = $"Action: {If(String.IsNullOrWhiteSpace(action.Name), effectiveCmd, action.Name)}{Environment.NewLine}Reason: {assessment.Reason}"
        End If

        Return assessment
    End Function

    Public Shared Function ApplyToAction(
        action As LauncherAction,
        Optional effectiveCommandLineOverride As String = Nothing) As LauncherSafetyAssessment

        If action Is Nothing Then Return New LauncherSafetyAssessment()
        Dim assessment = ClassifyAction(action, effectiveCommandLineOverride)
        If assessment.RequiresConfirmation Then
            action.RequireConfirmation = True
            If String.IsNullOrWhiteSpace(action.ConfirmationReason) OrElse assessment.IsDeployWithoutDryRun Then
                action.ConfirmationReason = assessment.Reason
            End If
        End If
        Return assessment
    End Function

    Public Shared Function RequiresExplicitConfirmation(
        action As LauncherAction,
        Optional effectiveCommandLineOverride As String = Nothing) As Boolean

        Return ClassifyAction(action, effectiveCommandLineOverride).RequiresConfirmation
    End Function
End Class
