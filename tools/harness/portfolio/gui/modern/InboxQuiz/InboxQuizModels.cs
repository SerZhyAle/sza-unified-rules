#nullable enable
// CANONR-1031 (child 1/6 of CANONR-0937): pure-.NET DTOs and enums for the PQShell Modern
// Inbox, Approvals, and Interactive Quiz Workbench. Zero WPF, zero I/O, zero network dependency.
using System;
using System.Collections.Generic;

namespace PQShell.Modern.InboxQuiz
{
    public enum InboxTabKind
    {
        SpecApprovals,
        Questions,
        OwnerActions,
        ManualTests,
        ExternalAndStalled,
    }

    public enum InboxSortMode
    {
        Impact,
        Oldest,
        Project,
    }

    public enum ManualTestPlatform
    {
        All,
        Android,
        Windows,
        Web,
        Other,
    }

    public enum OwnerSittingKind
    {
        Go,
        Release,
        Money,
        Account,
        Permission,
        Switch,
        Physical,
        Destructive,
        Unsorted,
    }

    public enum StalledTicketKind
    {
        IdleHold,
        Quarantined,
        Dropped,
        QueueHold,
    }

    public enum InboxAgeBucket
    {
        Any,
        UnderOneDay,
        OneToSevenDays,
        OverSevenDays,
        OverThirtyDays,
    }

    public sealed class InboxFilterCriteria
    {
        public string ProjectKey { get; set; } = string.Empty;
        public InboxAgeBucket AgeBucket { get; set; } = InboxAgeBucket.Any;
        public double? MinAgeDays { get; set; }
        public double? MaxAgeDays { get; set; }
        public int? MinPriority { get; set; }
        public ManualTestPlatform Platform { get; set; } = ManualTestPlatform.All;
        public string SearchText { get; set; } = string.Empty;
        public InboxSortMode SortMode { get; set; } = InboxSortMode.Impact;
        public bool IncludeDeferredOwnerActions { get; set; }
        public bool IncludeNotYetDueOwnerActions { get; set; }
    }

    public sealed class SpecApprovalCardItem
    {
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public string SummaryLine { get; init; } = string.Empty;
        public string WhatItIs { get; init; } = string.Empty;
        public string WhoNeedsIt { get; init; } = string.Empty;
        public string WhatUserWillSee { get; init; } = string.Empty;
        public string NotIncluded { get; init; } = string.Empty;
        public string SizeAndRisk { get; init; } = string.Empty;
        public string OpenChoices { get; init; } = string.Empty;
        public string FullMarkdownPath { get; init; } = string.Empty;
        public DateTimeOffset? UpdatedAtUtc { get; init; }
        public double AgeDays { get; init; }
        public int Priority { get; init; }
        public int FreesCount { get; init; }
        public IReadOnlyList<string> UnblockChain { get; init; } = Array.Empty<string>();
        public string StatusNote { get; init; } = string.Empty;
        public string QuestionBlockState { get; init; } = "none";
    }

    public sealed class QuizQuestionOption
    {
        public string Label { get; init; } = string.Empty;
        public string Consequence { get; init; } = string.Empty;
        public bool IsRecommended { get; init; }
        public string RawText { get; init; } = string.Empty;
    }

    public sealed class QuizQuestionItem
    {
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public string QuestionText { get; init; } = string.Empty;
        public string ShareKey { get; init; } = string.Empty;
        public IReadOnlyList<QuizQuestionOption> Options { get; init; } = Array.Empty<QuizQuestionOption>();
        public DateTimeOffset? UpdatedAtUtc { get; init; }
        public double AgeDays { get; init; }
        public int Priority { get; init; }
        public int FreesCount { get; init; }
        public IReadOnlyList<string> UnblockChain { get; init; } = Array.Empty<string>();
        public string BlockState { get; init; } = "none";
    }

    public sealed class SharedQuizQuestionGroup
    {
        public string ShareKey { get; init; } = string.Empty;
        public string QuestionText { get; init; } = string.Empty;
        public IReadOnlyList<QuizQuestionOption> Options { get; init; } = Array.Empty<QuizQuestionOption>();
        public IReadOnlyList<string> AffectedTickets { get; init; } = Array.Empty<string>();
        public IReadOnlyList<QuizQuestionItem> Items { get; init; } = Array.Empty<QuizQuestionItem>();
        public bool IsShared => AffectedTickets.Count > 1;
        public int MaxPriority { get; init; }
        public DateTimeOffset? OldestUtc { get; init; }
        public double MaxAgeDays { get; init; }
        public int TotalFreesCount { get; init; }
        public IReadOnlyList<string> UnblockChain { get; init; } = Array.Empty<string>();
    }

    public sealed class OwnerActionItem
    {
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public string Status { get; init; } = string.Empty;
        public string StatusNote { get; init; } = string.Empty;
        public IReadOnlyList<string> ActionTexts { get; init; } = Array.Empty<string>();
        public string PrimaryActionText { get; init; } = string.Empty;
        public OwnerSittingKind SittingKind { get; init; }
        public string SittingKey { get; init; } = string.Empty;
        public string OwnerClassWhy { get; init; } = string.Empty;
        public string NotBeforeDate { get; init; } = string.Empty;
        public bool IsNotYetDue { get; init; }
        public bool IsDeferred { get; init; }
        public string DeferFingerprint { get; init; } = string.Empty;
        public DateTimeOffset? UpdatedAtUtc { get; init; }
        public double AgeDays { get; init; }
        public int Priority { get; init; }
        public int FreesCount { get; init; }
        public IReadOnlyList<string> UnblockChain { get; init; } = Array.Empty<string>();
    }

    public sealed class OwnerSittingGroup
    {
        public OwnerSittingKind SittingKind { get; init; }
        public string SittingKey { get; init; } = string.Empty;
        public string SittingTitle { get; init; } = string.Empty;
        public IReadOnlyList<OwnerActionItem> Items { get; init; } = Array.Empty<OwnerActionItem>();
        public int TotalFreesCount { get; init; }
        public int DeferredCount { get; init; }
        public int NotYetDueCount { get; init; }
        public int MaxPriority { get; init; }
        public double MaxAgeDays { get; init; }
    }

    public sealed class ManualDeviceTestItem
    {
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public ManualTestPlatform Platform { get; init; } = ManualTestPlatform.Other;
        public IReadOnlyList<string> DeviceChecks { get; init; } = Array.Empty<string>();
        public DateTimeOffset? UpdatedAtUtc { get; init; }
        public int Priority { get; init; }
        public double AgeDays { get; init; }
        public int FreesCount { get; init; }
        public IReadOnlyList<string> UnblockChain { get; init; } = Array.Empty<string>();
        public string BuildHintPath { get; init; } = string.Empty;
    }

    public sealed class ExternalChannelConfig
    {
        public string Kind { get; init; } = string.Empty;
        public string Id { get; init; } = string.Empty;
        public string StoreId { get; init; } = string.Empty;
        public string Track { get; init; } = string.Empty;
    }

    public sealed class ExternalTargetInfo
    {
        public string Kind { get; init; } = string.Empty;
        public string Key { get; init; } = string.Empty;
        public string Ref { get; init; } = string.Empty;
        public string VersionHint { get; init; } = string.Empty;
        public bool ListingOnly { get; init; }
    }

    public sealed class ExternalWaitItem
    {
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public string StatusNote { get; init; } = string.Empty;
        public IReadOnlyList<ExternalTargetInfo> Targets { get; init; } = Array.Empty<ExternalTargetInfo>();
        public DateTimeOffset? UpdatedAtUtc { get; init; }
        public double AgeDays { get; init; }
        public int Priority { get; init; }
        public int FreesCount { get; init; }
        public IReadOnlyList<string> UnblockChain { get; init; } = Array.Empty<string>();
    }

    public sealed class StalledTicketItem
    {
        public string Repo { get; init; } = string.Empty;
        public string TicketId { get; init; } = string.Empty;
        public string TicketRef { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public string Status { get; init; } = string.Empty;
        public StalledTicketKind StallKind { get; init; }
        public string Reason { get; init; } = string.Empty;
        public DateTimeOffset? UpdatedAtUtc { get; init; }
        public double AgeDays { get; init; }
        public int Priority { get; init; }
        public int FreesCount { get; init; }
        public IReadOnlyList<string> UnblockChain { get; init; } = Array.Empty<string>();
    }

    public sealed class InboxTabCounts
    {
        public int SpecApprovals { get; init; }
        public int Questions { get; init; }
        public int QuestionTickets { get; init; }
        public int OwnerActions { get; init; }
        public int DeferredOwnerActions { get; init; }
        public int ManualTests { get; init; }
        public int ExternalWaits { get; init; }
        public int StalledTickets { get; init; }
        public int ExternalAndStalled => ExternalWaits + StalledTickets;
        public int TotalWaiting => SpecApprovals + Questions + OwnerActions + ManualTests + ExternalAndStalled;
    }

    public sealed class InboxWorkbenchSnapshot
    {
        public string PortfolioRoot { get; init; } = string.Empty;
        public DateTimeOffset CapturedAtUtc { get; init; } = DateTimeOffset.UtcNow;
        public InboxFilterCriteria AppliedFilter { get; init; } = new InboxFilterCriteria();
        public IReadOnlyList<string> AvailableProjects { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> SkippedRepos { get; init; } = Array.Empty<string>();
        public InboxTabCounts Counts { get; init; } = new InboxTabCounts();
        public IReadOnlyList<SpecApprovalCardItem> SpecApprovals { get; init; } = Array.Empty<SpecApprovalCardItem>();
        public IReadOnlyList<SharedQuizQuestionGroup> QuestionGroups { get; init; } = Array.Empty<SharedQuizQuestionGroup>();
        public IReadOnlyList<OwnerSittingGroup> OwnerSittings { get; init; } = Array.Empty<OwnerSittingGroup>();
        public IReadOnlyList<ManualDeviceTestItem> ManualTests { get; init; } = Array.Empty<ManualDeviceTestItem>();
        public IReadOnlyList<ExternalWaitItem> ExternalWaits { get; init; } = Array.Empty<ExternalWaitItem>();
        public IReadOnlyList<StalledTicketItem> StalledTickets { get; init; } = Array.Empty<StalledTicketItem>();
    }

    public sealed class ParsedBlockQuestion
    {
        public string Text { get; init; } = string.Empty;
        public IReadOnlyList<QuizQuestionOption> Options { get; init; } = Array.Empty<QuizQuestionOption>();
    }

    public sealed class ParsedApprovalSummary
    {
        public string SummaryLine { get; init; } = string.Empty;
        public string WhatItIs { get; init; } = string.Empty;
        public string WhoNeedsIt { get; init; } = string.Empty;
        public string WhatUserWillSee { get; init; } = string.Empty;
        public string NotIncluded { get; init; } = string.Empty;
        public string SizeAndRisk { get; init; } = string.Empty;
        public string OpenChoices { get; init; } = string.Empty;
    }

    public sealed class ParsedQuestionBlock
    {
        public string Version { get; init; } = string.Empty;
        public string Date { get; init; } = string.Empty;
        public string Answered { get; init; } = string.Empty;
        public bool IsAnswered => !string.IsNullOrEmpty(Answered);
        public IReadOnlyList<string> Questions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<ParsedBlockQuestion> QuestionDetails { get; init; } = Array.Empty<ParsedBlockQuestion>();
        public IReadOnlyList<string> MalformedQuestions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> Actions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> Approvals { get; init; } = Array.Empty<string>();
        public IReadOnlyList<ParsedApprovalSummary> ApprovalDetails { get; init; } = Array.Empty<ParsedApprovalSummary>();
    }

    public sealed class ParsedDecisionEntry
    {
        public string Subject { get; init; } = string.Empty;
        public string Answer { get; init; } = string.Empty;
    }

    public sealed class ParsedDecisionBlock
    {
        public string Date { get; init; } = string.Empty;
        public IReadOnlyList<ParsedDecisionEntry> Entries { get; init; } = Array.Empty<ParsedDecisionEntry>();
    }

    public sealed class ParsedOpenQuizSources
    {
        public IReadOnlyList<string> NoteQuestions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> BlockQuestions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<ParsedBlockQuestion> BlockQuestionDetails { get; init; } = Array.Empty<ParsedBlockQuestion>();
        public IReadOnlyList<string> NoteActions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> OwnerActions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> BlockActions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> DeferredActions { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> NoteApprovals { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> OwnerApprovals { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> BlockApprovals { get; init; } = Array.Empty<string>();
        public IReadOnlyList<ParsedApprovalSummary> BlockApprovalDetails { get; init; } = Array.Empty<ParsedApprovalSummary>();
        public string BlockState { get; init; } = "none";
        public string BlockReason { get; init; } = string.Empty;
        public string EntryDay { get; init; } = string.Empty;
    }

    public sealed class OwnerActClassification
    {
        public bool IsOwner { get; init; }
        public string ClassName => IsOwner ? "owner" : "agent";
        public string Why { get; init; } = string.Empty;
    }

    public sealed class OwnerSittingInfo
    {
        public OwnerSittingKind Kind { get; init; }
        public string Key { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string Why { get; init; } = string.Empty;
    }
}
