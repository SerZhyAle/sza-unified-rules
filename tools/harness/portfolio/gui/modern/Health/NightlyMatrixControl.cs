#nullable enable
// CANONR-1041 (child 4/5 of CANONR-0939): Nightly Runs Matrix pure-.NET view-model/controller
// and WPF + Sza.UiKit 0.19.1 control listing every watched project with status badge, last run
// time, red streak, linked bug ticket, expandable failing test list, and one-click actions.
// Zero hardcoded hex colors, zero raw WPF control instantiations, zero WinForms, zero network APIs.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
#if !PQSHELL_HEALTH_CORE_ONLY
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Ui;
using Sza.UiKit.Controls;
using Sza.UiKit.Model;
#endif

namespace PQShell.Modern.Health
{
    public sealed class NightlyMatrixActionEventArgs : EventArgs
    {
        public NightlyMatrixActionEventArgs(string actionName, string repoKey, bool succeeded, string message)
        {
            ActionName = actionName ?? string.Empty;
            RepoKey = repoKey ?? string.Empty;
            Succeeded = succeeded;
            Message = message ?? string.Empty;
        }

        public string ActionName { get; }
        public string RepoKey { get; }
        public bool Succeeded { get; }
        public string Message { get; }
    }

    /// <summary>Projected display state for one row in the Nightly Runs Matrix.</summary>
    public sealed class NightlyMatrixRowViewModel
    {
        public NightlyProjectRow Row { get; init; } = new NightlyProjectRow();
        public string RepoKey { get; init; } = string.Empty;
        public HealthHubTone Tone { get; init; } = HealthHubThemeAdapter.ForNightlyState(NightlyRunState.NeverRan);
        public string StatusBadge { get; init; } = string.Empty;
        public string LastRunText { get; init; } = string.Empty;
        public string RedStreakText { get; init; } = string.Empty;
        public string LinkedTicketText { get; init; } = string.Empty;
        public bool HasLinkedTicket { get; init; }
        public bool IsAwaitingNextNightRun => Row.IsAwaitingNextNightRun;
        public string StatusSummary { get; init; } = string.Empty;
        public IReadOnlyList<string> Failures { get; init; } = Array.Empty<string>();
        public string Diagnostic { get; init; } = string.Empty;
        public bool CanExpand { get; init; }
        public bool IsExpanded { get; init; }
        public bool IsSelected { get; init; }
        public bool CanCopyFailures { get; init; }
        public bool CanOpenLinkedTicket { get; init; }
        public bool CanDraftBugTicket { get; init; }
        public bool CanStartFixSession { get; init; }
        public bool CanTriggerNightlyCheck { get; init; }
    }

    /// <summary>
    /// Pure-.NET controller for the Nightly Runs Matrix. Handles actionable state ordering,
    /// selection, per-project expansion, and one-click Action Bridge delegation.
    /// </summary>
    public sealed class NightlyMatrixController
    {
        private readonly HealthActionBridgeService? actionBridge;
        private readonly Action<string>? copyToClipboard;
        private readonly List<NightlyProjectRow> rawRows = new List<NightlyProjectRow>();
        private readonly HashSet<string> expandedProjects = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        private IReadOnlyList<NightlyMatrixRowViewModel> rows = Array.Empty<NightlyMatrixRowViewModel>();
        private string? selectedRepoKey;
        private string lastActionFeedback = string.Empty;

        public NightlyMatrixController(
            HealthActionBridgeService? actionBridge = null,
            Action<string>? copyToClipboard = null)
        {
            this.actionBridge = actionBridge;
            this.copyToClipboard = copyToClipboard;
        }

        public event EventHandler? StateChanged;
        public event EventHandler<NightlyMatrixActionEventArgs>? ActionCompleted;

        public IReadOnlyList<NightlyMatrixRowViewModel> Rows => rows;
        public string? SelectedRepoKey => selectedRepoKey;

        public NightlyMatrixRowViewModel? SelectedRow
        {
            get
            {
                if (string.IsNullOrWhiteSpace(selectedRepoKey))
                {
                    return null;
                }

                for (int i = 0; i < rows.Count; i++)
                {
                    if (string.Equals(rows[i].RepoKey, selectedRepoKey, StringComparison.OrdinalIgnoreCase))
                    {
                        return rows[i];
                    }
                }

                return null;
            }
        }

        public IReadOnlyCollection<string> ExpandedProjects => expandedProjects.ToArray();
        public string LastActionFeedback => lastActionFeedback;

        public void UpdateRows(IReadOnlyList<NightlyProjectRow>? sourceRows)
        {
            rawRows.Clear();
            if (sourceRows != null)
            {
                for (int i = 0; i < sourceRows.Count; i++)
                {
                    NightlyProjectRow item = sourceRows[i];
                    if (item != null && !string.IsNullOrWhiteSpace(item.RepoKey))
                    {
                        rawRows.Add(item);
                    }
                }
            }

            rawRows.Sort(CompareRows);

            var validKeys = new HashSet<string>(rawRows.Select(r => r.RepoKey), StringComparer.OrdinalIgnoreCase);
            expandedProjects.RemoveWhere(k => !validKeys.Contains(k));

            if (rawRows.Count == 0)
            {
                selectedRepoKey = null;
            }
            else if (string.IsNullOrWhiteSpace(selectedRepoKey) || !validKeys.Contains(selectedRepoKey))
            {
                selectedRepoKey = rawRows[0].RepoKey;
            }

            RebuildViewModels();
            RaiseStateChanged();
        }

        public void SelectRepo(string? repoKey)
        {
            string? next = string.IsNullOrWhiteSpace(repoKey) ? null : repoKey.Trim();
            if (string.Equals(selectedRepoKey, next, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            if (next != null && !rawRows.Any(r => string.Equals(r.RepoKey, next, StringComparison.OrdinalIgnoreCase)))
            {
                return;
            }

            selectedRepoKey = next;
            RebuildViewModels();
            RaiseStateChanged();
        }

        public void SelectRowIndex(int index)
        {
            if (rows.Count == 0)
            {
                return;
            }

            int clamped = Math.Clamp(index, 0, rows.Count - 1);
            SelectRepo(rows[clamped].RepoKey);
        }

        public void MoveSelection(int delta)
        {
            if (rows.Count == 0)
            {
                return;
            }

            int current = FindRowIndex(selectedRepoKey);
            if (current < 0)
            {
                current = 0;
            }

            SelectRowIndex(current + delta);
        }

        public bool ToggleExpand(string repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return false;
            }

            string trimmed = repoKey.Trim();
            if (!rawRows.Any(r => string.Equals(r.RepoKey, trimmed, StringComparison.OrdinalIgnoreCase)))
            {
                return false;
            }

            bool nowExpanded;
            if (expandedProjects.Contains(trimmed))
            {
                expandedProjects.Remove(trimmed);
                nowExpanded = false;
            }
            else
            {
                expandedProjects.Add(trimmed);
                nowExpanded = true;
            }

            RebuildViewModels();
            RaiseStateChanged();
            return nowExpanded;
        }

        public void SetExpanded(string repoKey, bool expanded)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return;
            }

            string trimmed = repoKey.Trim();
            bool changed = expanded ? expandedProjects.Add(trimmed) : expandedProjects.Remove(trimmed);
            if (!changed)
            {
                return;
            }

            RebuildViewModels();
            RaiseStateChanged();
        }

        public void ExpandAllRed()
        {
            bool changed = false;
            for (int i = 0; i < rawRows.Count; i++)
            {
                NightlyProjectRow r = rawRows[i];
                if (IsProblemRow(r) && expandedProjects.Add(r.RepoKey))
                {
                    changed = true;
                }
            }

            if (changed)
            {
                RebuildViewModels();
                RaiseStateChanged();
            }
        }

        public void CollapseAll()
        {
            if (expandedProjects.Count == 0)
            {
                return;
            }

            expandedProjects.Clear();
            RebuildViewModels();
            RaiseStateChanged();
        }

        public bool CopyFailures(string? repoKey = null)
        {
            NightlyMatrixRowViewModel? vm = ResolveTarget(repoKey);
            if (vm == null)
            {
                return RecordBoolAction("copy-failures", string.Empty, false, "No nightly project selected.");
            }

            string text = actionBridge != null
                ? actionBridge.BuildCopyFailuresText(vm.Row)
                : BuildFallbackCopyText(vm.Row);

            if (string.IsNullOrWhiteSpace(text))
            {
                return RecordBoolAction("copy-failures", vm.RepoKey, false, "No failure details to copy.");
            }

            if (copyToClipboard == null)
            {
                return RecordBoolAction("copy-failures", vm.RepoKey, false, "Clipboard is not available.");
            }

            try
            {
                copyToClipboard(text);
                return RecordBoolAction("copy-failures", vm.RepoKey, true, $"Copied failing tests for {vm.RepoKey}.");
            }
            catch (Exception ex)
            {
                return RecordBoolAction("copy-failures", vm.RepoKey, false, $"Could not copy failures: {ex.Message}");
            }
        }

        public HealthHookResult OpenLinkedTicket(string? repoKey = null)
        {
            NightlyMatrixRowViewModel? vm = ResolveTarget(repoKey);
            if (vm == null)
            {
                return RecordHookAction("open-ticket", string.Empty, HealthHookResult.Unavailable("No nightly project selected."));
            }

            if (!vm.HasLinkedTicket)
            {
                return RecordHookAction("open-ticket", vm.RepoKey, HealthHookResult.Unavailable($"No ticket is linked to {vm.RepoKey}."));
            }

            if (actionBridge == null)
            {
                return RecordHookAction("open-ticket", vm.RepoKey, HealthHookResult.Unavailable("Action bridge is not available."));
            }

            HealthHookResult result = actionBridge.OpenLinkedTicket(vm.Row);
            return RecordHookAction("open-ticket", vm.RepoKey, result);
        }

        public HealthHookResult DraftBugTicket(string? repoKey = null)
        {
            NightlyMatrixRowViewModel? vm = ResolveTarget(repoKey);
            if (vm == null)
            {
                return RecordHookAction("draft-bug-ticket", string.Empty, HealthHookResult.Unavailable("No nightly project selected."));
            }

            if (actionBridge == null)
            {
                return RecordHookAction("draft-bug-ticket", vm.RepoKey, HealthHookResult.Unavailable("Action bridge is not available."));
            }

            HealthHookResult result = actionBridge.OpenDraftBugTicket(vm.Row);
            return RecordHookAction("draft-bug-ticket", vm.RepoKey, result);
        }

        public HealthHookResult StartFixSession(string? repoKey = null)
        {
            NightlyMatrixRowViewModel? vm = ResolveTarget(repoKey);
            if (vm == null)
            {
                return RecordHookAction("start-fix-session", string.Empty, HealthHookResult.Unavailable("No nightly project selected."));
            }

            if (actionBridge == null)
            {
                return RecordHookAction("start-fix-session", vm.RepoKey, HealthHookResult.Unavailable("Action bridge is not available."));
            }

            HealthHookResult result = actionBridge.StartFixSession(vm.Row);
            return RecordHookAction("start-fix-session", vm.RepoKey, result);
        }

        public HealthHookResult TriggerNightlyCheck(string? repoKey = null)
        {
            NightlyMatrixRowViewModel? vm = ResolveTarget(repoKey);
            if (vm == null)
            {
                return RecordHookAction("trigger-nightly-check", string.Empty, HealthHookResult.Unavailable("No nightly project selected."));
            }

            if (actionBridge == null)
            {
                return RecordHookAction("trigger-nightly-check", vm.RepoKey, HealthHookResult.Unavailable("Action bridge is not available."));
            }

            HealthHookResult result = actionBridge.TriggerNightlyCheck(vm.Row);
            return RecordHookAction("trigger-nightly-check", vm.RepoKey, result);
        }

        private NightlyMatrixRowViewModel? ResolveTarget(string? repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return SelectedRow;
            }

            string trimmed = repoKey.Trim();
            for (int i = 0; i < rows.Count; i++)
            {
                if (string.Equals(rows[i].RepoKey, trimmed, StringComparison.OrdinalIgnoreCase))
                {
                    return rows[i];
                }
            }

            return null;
        }

        private int FindRowIndex(string? repoKey)
        {
            if (string.IsNullOrWhiteSpace(repoKey))
            {
                return -1;
            }

            for (int i = 0; i < rows.Count; i++)
            {
                if (string.Equals(rows[i].RepoKey, repoKey, StringComparison.OrdinalIgnoreCase))
                {
                    return i;
                }
            }

            return -1;
        }

        private void RebuildViewModels()
        {
            bool canOpenTicketHook = actionBridge?.Hooks.CanOpenTicket ?? false;
            bool canDraftHook = actionBridge?.Hooks.CanOpenDraftSpecDialog ?? false;
            bool canLaunchAiHook = actionBridge?.Hooks.CanLaunchAiSession ?? false;
            bool canTriggerHook = actionBridge?.Hooks.CanTriggerNightlyCheck ?? false;

            var built = new NightlyMatrixRowViewModel[rawRows.Count];
            for (int i = 0; i < rawRows.Count; i++)
            {
                NightlyProjectRow r = rawRows[i];
                HealthHubTone tone = HealthHubThemeAdapter.ForNightlyState(r.State);
                string ticket = (r.TicketId ?? string.Empty).Trim();
                bool hasTicket = ticket.Length > 0;
                IReadOnlyList<string> failures = r.Failures ?? Array.Empty<string>();
                bool hasFailures = failures.Count > 0;
                bool canExpand = IsProblemRow(r) || hasFailures || !string.IsNullOrWhiteSpace(r.Diagnostic);

                built[i] = new NightlyMatrixRowViewModel
                {
                    Row = r,
                    RepoKey = r.RepoKey,
                    Tone = tone,
                    StatusBadge = tone.Badge,
                    LastRunText = HealthHubThemeAdapter.FormatLastRun(r.LastRunAt),
                    RedStreakText = r.IsLastResultRed || r.State == NightlyRunState.Red
                        ? HealthHubThemeAdapter.FormatRedStreak(r.RedStreak)
                        : string.Empty,
                    LinkedTicketText = hasTicket ? ticket : "None",
                    HasLinkedTicket = hasTicket,
                    StatusSummary = r.StatusSummary ?? string.Empty,
                    Failures = failures,
                    Diagnostic = r.Diagnostic ?? string.Empty,
                    CanExpand = canExpand,
                    IsExpanded = canExpand && expandedProjects.Contains(r.RepoKey),
                    IsSelected = string.Equals(r.RepoKey, selectedRepoKey, StringComparison.OrdinalIgnoreCase),
                    CanCopyFailures = copyToClipboard != null && (hasFailures || !string.IsNullOrWhiteSpace(r.Diagnostic) || IsProblemRow(r)),
                    CanOpenLinkedTicket = hasTicket && canOpenTicketHook,
                    CanDraftBugTicket = !hasTicket && canDraftHook,
                    CanStartFixSession = canLaunchAiHook && (IsProblemRow(r) || hasFailures),
                    CanTriggerNightlyCheck = canTriggerHook,
                };
            }

            rows = built;
        }

        private bool RecordBoolAction(string actionName, string repoKey, bool succeeded, string message)
        {
            lastActionFeedback = message;
            ActionCompleted?.Invoke(this, new NightlyMatrixActionEventArgs(actionName, repoKey, succeeded, message));
            RaiseStateChanged();
            return succeeded;
        }

        private HealthHookResult RecordHookAction(string actionName, string repoKey, HealthHookResult result)
        {
            string message = !string.IsNullOrWhiteSpace(result.Message)
                ? result.Message
                : (result.Handled ? $"{actionName} completed for {repoKey}." : $"{actionName} unavailable for {repoKey}.");
            lastActionFeedback = message;
            ActionCompleted?.Invoke(this, new NightlyMatrixActionEventArgs(actionName, repoKey, result.Handled, message));
            RaiseStateChanged();
            return result;
        }

        private void RaiseStateChanged()
        {
            StateChanged?.Invoke(this, EventArgs.Empty);
        }

        private static bool IsProblemRow(NightlyProjectRow row)
        {
            return row.State == NightlyRunState.Red ||
                row.State == NightlyRunState.StuckRunning ||
                row.State == NightlyRunState.Unreadable ||
                row.State == NightlyRunState.OldTree ||
                row.State == NightlyRunState.Stale ||
                row.IsLastResultRed;
        }

        private static int GetStateSortRank(NightlyProjectRow row)
        {
            if (row.State == NightlyRunState.Red || row.State == NightlyRunState.StuckRunning)
            {
                return 0;
            }

            if (row.IsLastResultRed)
            {
                return 1;
            }

            return row.State switch
            {
                NightlyRunState.Unreadable => 2,
                NightlyRunState.Stale => 3,
                NightlyRunState.OldTree => 4,
                NightlyRunState.Running => 5,
                NightlyRunState.Green => 6,
                NightlyRunState.NeverRan => 7,
                _ => 8,
            };
        }

        private static int CompareRows(NightlyProjectRow a, NightlyProjectRow b)
        {
            int rankDiff = GetStateSortRank(a).CompareTo(GetStateSortRank(b));
            if (rankDiff != 0)
            {
                return rankDiff;
            }

            int keyDiff = string.Compare(a.RepoKey, b.RepoKey, StringComparison.OrdinalIgnoreCase);
            return keyDiff != 0 ? keyDiff : string.Compare(a.RepoKey, b.RepoKey, StringComparison.Ordinal);
        }

        private static string BuildFallbackCopyText(NightlyProjectRow row)
        {
            var lines = new List<string>
            {
                string.Format(CultureInfo.InvariantCulture, "Project: {0}", row.RepoKey),
                string.Format(CultureInfo.InvariantCulture, "State: {0}", row.State),
            };
            if (row.Failures != null && row.Failures.Count > 0)
            {
                for (int i = 0; i < row.Failures.Count; i++)
                {
                    lines.Add(row.Failures[i]);
                }
            }
            else if (!string.IsNullOrWhiteSpace(row.Diagnostic))
            {
                lines.Add(row.Diagnostic);
            }

            return string.Join(Environment.NewLine, lines);
        }
    }

#if !PQSHELL_HEALTH_CORE_ONLY
    /// <summary>WPF + Sza.UiKit 0.19.1 Nightly Runs Matrix control with expandable failing test rows.</summary>
    public sealed class NightlyMatrixControl : DockPanel, IDisposable
    {
        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly NightlyMatrixController controller;
        private readonly KitCommandBar commandBar;
        private readonly KitEmptyState emptyState;
        private readonly NightlyMatrixCanvasElement canvas;
        private bool disposed;

        public NightlyMatrixControl(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            NightlyMatrixController controller)
        {
            this.host = host ?? throw new ArgumentNullException(nameof(host));
            this.resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            this.controller = controller ?? throw new ArgumentNullException(nameof(controller));

            LastChildFill = true;
            SnapsToDevicePixels = true;
            AutomationProperties.SetName(this, "Nightly runs matrix");
            AutomationProperties.SetAutomationId(this, "pq.health.nightly-matrix");

            var commands = new[]
            {
                new KitCommand("health.nightly.toggle-expand", "Expand / Collapse", ctx =>
                {
                    NightlyMatrixRowViewModel? sel = this.controller.SelectedRow;
                    if (sel != null && sel.CanExpand)
                    {
                        this.controller.ToggleExpand(sel.RepoKey);
                    }

                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.down",
                    Place = CommandPlace.Bar,
                    LiveCaption = () => this.controller.SelectedRow?.IsExpanded == true ? "Collapse" : "Expand",
                    CanRun = _ => this.controller.SelectedRow?.CanExpand == true,
                    Description = "Expand or collapse failing test details for the selected project.",
                },
                new KitCommand("health.nightly.copy", "Copy Failures", ctx =>
                {
                    _ = this.controller.CopyFailures();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.copy",
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.SelectedRow?.CanCopyFailures == true,
                    Description = "Copy exact failing test names for the selected project.",
                },
                new KitCommand("health.nightly.open-ticket", "Open Linked Ticket", ctx =>
                {
                    _ = this.controller.OpenLinkedTicket();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.open",
                    Place = CommandPlace.Bar,
                    Visible = () => this.controller.SelectedRow?.HasLinkedTicket == true,
                    CanRun = _ => this.controller.SelectedRow?.CanOpenLinkedTicket == true,
                    Description = "Open the linked bug ticket for the selected project.",
                },
                new KitCommand("health.nightly.draft-bug", "Draft Bug Ticket", ctx =>
                {
                    _ = this.controller.DraftBugTicket();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.add",
                    Place = CommandPlace.Bar,
                    Visible = () => this.controller.SelectedRow != null && !this.controller.SelectedRow.HasLinkedTicket,
                    CanRun = _ => this.controller.SelectedRow?.CanDraftBugTicket == true,
                    Description = "Open New Spec pre-filled with exact failing test names.",
                },
                new KitCommand("health.nightly.fix-session", "Start Fix Session", ctx =>
                {
                    _ = this.controller.StartFixSession();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "pq.terminal",
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.SelectedRow?.CanStartFixSession == true,
                    Description = "Launch an interactive AI fix session for the selected nightly failure.",
                },
                new KitCommand("health.nightly.trigger", "Trigger Nightly Check", ctx =>
                {
                    _ = this.controller.TriggerNightlyCheck();
                    return Task.CompletedTask;
                })
                {
                    Glyph = "action.play",
                    Place = CommandPlace.Bar,
                    CanRun = _ => this.controller.SelectedRow?.CanTriggerNightlyCheck == true,
                    Description = "Trigger a nightly check run for the selected project.",
                },
            };

            commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), null!))
            {
                Wraps = true,
            };
            AutomationProperties.SetName(commandBar, "Nightly runs actions");
            AutomationProperties.SetAutomationId(commandBar, "pq.health.nightly-matrix.commands");

            var barSurface = new KitBarSurface(hairlineAtTop: false) { Child = commandBar };
            DockPanel.SetDock(barSurface, Dock.Top);
            Children.Add(barSurface);

            emptyState = new KitEmptyState
            {
                State = new EmptyState("No nightly runs match the current filter."),
                Visibility = Visibility.Collapsed,
            };
            AutomationProperties.SetAutomationId(emptyState, "pq.health.nightly-matrix.empty");

            canvas = new NightlyMatrixCanvasElement(this.host, this.resolver, this.controller);
            var body = new Grid();
            body.Children.Add(canvas);
            body.Children.Add(emptyState);
            Children.Add(body);

            this.controller.StateChanged += OnControllerStateChanged;
            this.resolver.ThemeOrScaleChanged += OnThemeOrScaleChanged;
            SyncView();
        }

        public NightlyMatrixController Controller => controller;

        private void OnControllerStateChanged(object? sender, EventArgs e)
        {
            RunOnUi(SyncView);
        }

        private void OnThemeOrScaleChanged(object? sender, EventArgs e)
        {
            RunOnUi(() => canvas.InvalidateVisual());
        }

        private void SyncView()
        {
            bool hasRows = controller.Rows.Count > 0;
            emptyState.Visibility = hasRows ? Visibility.Collapsed : Visibility.Visible;
            canvas.Visibility = hasRows ? Visibility.Visible : Visibility.Collapsed;
            canvas.InvalidateMeasure();
            canvas.InvalidateVisual();
            commandBar.Refresh();
        }

        private void RunOnUi(Action action)
        {
            if (disposed)
            {
                return;
            }

            if (Dispatcher.CheckAccess())
            {
                action();
            }
            else
            {
                _ = Dispatcher.BeginInvoke(action);
            }
        }

        public void Dispose()
        {
            if (disposed)
            {
                return;
            }

            disposed = true;
            controller.StateChanged -= OnControllerStateChanged;
            resolver.ThemeOrScaleChanged -= OnThemeOrScaleChanged;
        }
    }

    internal sealed class NightlyMatrixCanvasElement : FrameworkElement
    {
        private sealed class HitRegion
        {
            public HitRegion(Rect bounds, string repoKey, string actionKind, bool enabled)
            {
                Bounds = bounds;
                RepoKey = repoKey;
                ActionKind = actionKind;
                Enabled = enabled;
            }

            public Rect Bounds { get; }
            public string RepoKey { get; }
            public string ActionKind { get; }
            public bool Enabled { get; }
        }

        private readonly PqKitHost host;
        private readonly RichSurfacePaletteResolver resolver;
        private readonly NightlyMatrixController controller;
        private readonly List<HitRegion> hitRegions = new List<HitRegion>();
        private double scrollOffset;
        private double totalContentHeight;

        public NightlyMatrixCanvasElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            NightlyMatrixController controller)
        {
            this.host = host;
            this.resolver = resolver;
            this.controller = controller;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Nightly runs project list");
            AutomationProperties.SetAutomationId(this, "pq.health.nightly-matrix.list");

            MouseLeftButtonDown += OnMouseLeftButtonDown;
            MouseWheel += OnMouseWheel;
            KeyDown += OnKeyDown;
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        private void OnMouseWheel(object sender, MouseWheelEventArgs e)
        {
            double maxScroll = Math.Max(0, totalContentHeight - ActualHeight);
            scrollOffset = Math.Clamp(scrollOffset + (e.Delta > 0 ? -42 : 42), 0, maxScroll);
            InvalidateVisual();
            e.Handled = true;
        }

        private void OnMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            Focus();
            Point pt = e.GetPosition(this);
            for (int i = hitRegions.Count - 1; i >= 0; i--)
            {
                HitRegion region = hitRegions[i];
                if (!region.Bounds.Contains(pt))
                {
                    continue;
                }

                controller.SelectRepo(region.RepoKey);
                if (!region.Enabled)
                {
                    e.Handled = true;
                    return;
                }

                switch (region.ActionKind)
                {
                    case "toggle":
                        controller.ToggleExpand(region.RepoKey);
                        break;
                    case "copy":
                        _ = controller.CopyFailures(region.RepoKey);
                        break;
                    case "open-ticket":
                        _ = controller.OpenLinkedTicket(region.RepoKey);
                        break;
                    case "draft-bug":
                        _ = controller.DraftBugTicket(region.RepoKey);
                        break;
                    case "fix-session":
                        _ = controller.StartFixSession(region.RepoKey);
                        break;
                    case "trigger":
                        _ = controller.TriggerNightlyCheck(region.RepoKey);
                        break;
                }

                e.Handled = true;
                return;
            }
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Down)
            {
                controller.MoveSelection(1);
                e.Handled = true;
            }
            else if (e.Key == Key.Up)
            {
                controller.MoveSelection(-1);
                e.Handled = true;
            }
            else if (e.Key == Key.Home && controller.Rows.Count > 0)
            {
                controller.SelectRowIndex(0);
                e.Handled = true;
            }
            else if (e.Key == Key.End && controller.Rows.Count > 0)
            {
                controller.SelectRowIndex(controller.Rows.Count - 1);
                e.Handled = true;
            }
            else if (e.Key == Key.Right && controller.SelectedRow?.CanExpand == true)
            {
                controller.SetExpanded(controller.SelectedRow.RepoKey, true);
                e.Handled = true;
            }
            else if (e.Key == Key.Left && controller.SelectedRow?.CanExpand == true)
            {
                controller.SetExpanded(controller.SelectedRow.RepoKey, false);
                e.Handled = true;
            }
            else if ((e.Key == Key.Enter || e.Key == Key.Space) && controller.SelectedRow?.CanExpand == true)
            {
                controller.ToggleExpand(controller.SelectedRow.RepoKey);
                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            hitRegions.Clear();
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 4 || height <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = resolver.BuildMetricsSnapshot();
            Brush? bg = resolver.ResolveBrush(this, "SurfaceWindow");
            Brush? band = resolver.ResolveBrush(this, "Band");
            Brush? raised = resolver.ResolveBrush(this, "SurfaceRaised");
            Brush? sunken = resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? selected = resolver.ResolveBrush(this, "SurfaceSelected");
            Brush? textPrimary = resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = resolver.ResolveBrush(this, "TextMuted");
            Pen? hairline = resolver.CreatePen(this, "Hairline", m.BorderThickness);
            Pen? borderPen = resolver.CreatePen(this, "Border", m.BorderThickness);
            Pen? focusPen = resolver.CreatePen(this, "AccentRing", 1.5);

            dc.DrawRectangle(bg, null, new Rect(0, 0, width, height));

            double ppd = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            Typeface body = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            Typeface bold = new Typeface(new FontFamily(host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            Typeface mono = new Typeface(new FontFamily("Cascadia Mono, Consolas, Courier New"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            double headerH = Math.Max(26.0, m.RowHeight);
            double rowH = Math.Max(28.0, m.RowHeight + m.Gap);
            double lineH = Math.Max(18.0, m.LineHeight);
            double chipH = Math.Max(22.0, m.SmallTextSize + m.Gap * 2.5);

            // Column anchors sized proportionally for 100%-175% scaling.
            double colStatusX = m.Gutter + 18.0;
            double colProjectX = colStatusX + Math.Min(128.0, width * 0.17);
            double colLastRunX = Math.Max(colProjectX + 120.0, width * 0.42);
            double colStreakX = Math.Max(colLastRunX + 120.0, width * 0.62);
            double colTicketX = Math.Max(colStreakX + 100.0, width * 0.80);

            // Sticky column header.
            dc.DrawRectangle(band, null, new Rect(0, 0, width, headerH));
            DrawLabel(dc, "STATUS", colStatusX, 0, headerH, bold, m.SmallTextSize, textMuted, ppd);
            DrawLabel(dc, "PROJECT", colProjectX, 0, headerH, bold, m.SmallTextSize, textMuted, ppd);
            if (colLastRunX < width - 80)
            {
                DrawLabel(dc, "LAST RUN", colLastRunX, 0, headerH, bold, m.SmallTextSize, textMuted, ppd);
            }

            if (colStreakX < width - 70)
            {
                DrawLabel(dc, "STREAK", colStreakX, 0, headerH, bold, m.SmallTextSize, textMuted, ppd);
            }

            if (colTicketX < width - 60)
            {
                DrawLabel(dc, "TICKET", colTicketX, 0, headerH, bold, m.SmallTextSize, textMuted, ppd);
            }

            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, headerH - 0.5), new Point(width, headerH - 0.5));
            }

            IReadOnlyList<NightlyMatrixRowViewModel> items = controller.Rows;
            double measuredHeight = headerH;
            for (int i = 0; i < items.Count; i++)
            {
                measuredHeight += rowH + (items[i].IsExpanded ? EstimateExpandedHeight(items[i], lineH, chipH, m.Gap) : 0);
            }

            totalContentHeight = measuredHeight;
            double maxScroll = Math.Max(0, totalContentHeight - height);
            scrollOffset = Math.Clamp(scrollOffset, 0, maxScroll);

            dc.PushClip(new RectangleGeometry(new Rect(0, headerH, width, Math.Max(0, height - headerH))));
            try
            {
                double y = headerH - scrollOffset;
                for (int i = 0; i < items.Count; i++)
                {
                    NightlyMatrixRowViewModel vm = items[i];
                    Rect rowRect = new Rect(0, y, width, rowH);
                    double expandedH = vm.IsExpanded ? EstimateExpandedHeight(vm, lineH, chipH, m.Gap) : 0;

                    if (y + rowH + expandedH >= headerH && y <= height)
                    {
                        dc.DrawRectangle(vm.IsSelected ? selected : raised, null, rowRect);

                        if (vm.CanExpand)
                        {
                            string chev = vm.IsExpanded ? "v" : ">";
                            DrawLabel(dc, chev, m.Gutter, y, rowH, mono, m.SmallTextSize, textMuted, ppd);
                            hitRegions.Add(new HitRegion(new Rect(0, y, m.Gutter + 18.0, rowH), vm.RepoKey, "toggle", true));
                        }

                        Brush? pillFill = resolver.ResolveBrush(this, vm.Tone.FillRole);
                        Brush? pillInk = resolver.ResolveBrush(this, vm.Tone.InkRole);
                        Pen? pillBorder = resolver.CreatePen(this, vm.Tone.BorderRole, m.BorderThickness);
                        DrawBadge(dc, vm.StatusBadge, colStatusX, y + (rowH - Math.Max(18.0, m.SmallTextSize + 6)) / 2.0,
                            Math.Max(18.0, m.SmallTextSize + 6), pillFill, pillInk, pillBorder, bold, m.SmallTextSize, m.Gap, m.CornerRadius, ppd);

                        DrawTrimmedLabel(dc, vm.RepoKey, colProjectX, y, rowH, Math.Max(40.0, colLastRunX - colProjectX - m.Gap),
                            bold, m.TextSize, textPrimary, ppd);

                        if (colLastRunX < width - 80)
                        {
                            DrawTrimmedLabel(dc, vm.LastRunText, colLastRunX, y, rowH, Math.Max(40.0, colStreakX - colLastRunX - m.Gap),
                                body, m.SmallTextSize, textMuted, ppd);
                        }

                        if (colStreakX < width - 70 && !string.IsNullOrEmpty(vm.RedStreakText))
                        {
                            DrawTrimmedLabel(dc, vm.RedStreakText, colStreakX, y, rowH, Math.Max(40.0, colTicketX - colStreakX - m.Gap),
                                bold, m.SmallTextSize, pillInk ?? textPrimary, ppd);
                        }

                        if (colTicketX < width - 60)
                        {
                            DrawTrimmedLabel(dc, vm.LinkedTicketText, colTicketX, y, rowH, Math.Max(40.0, width - colTicketX - m.Gutter),
                                body, m.SmallTextSize, vm.HasLinkedTicket ? textPrimary : textMuted, ppd);
                        }

                        hitRegions.Add(new HitRegion(new Rect(m.Gutter + 18.0, y, Math.Max(0, width - m.Gutter - 18.0), rowH), vm.RepoKey,
                            vm.CanExpand ? "toggle" : "select", true));

                        if (hairline != null)
                        {
                            dc.DrawLine(hairline, new Point(0, y + rowH - 0.5), new Point(width, y + rowH - 0.5));
                        }

                        if (vm.IsExpanded)
                        {
                            DrawExpandedPanel(dc, vm, y + rowH, width, expandedH, lineH, chipH, m, sunken, textPrimary, textMuted,
                                hairline, borderPen, body, bold, mono, ppd);
                        }
                    }

                    y += rowH + expandedH;
                }
            }
            finally
            {
                dc.Pop();
            }

            if (IsKeyboardFocused && focusPen != null)
            {
                dc.DrawRectangle(null, focusPen, new Rect(1, 1, width - 2, height - 2));
            }
        }

        private void DrawExpandedPanel(
            DrawingContext dc,
            NightlyMatrixRowViewModel vm,
            double top,
            double width,
            double panelHeight,
            double lineH,
            double chipH,
            RichSurfaceMetricsSnapshot m,
            Brush? sunken,
            Brush? textPrimary,
            Brush? textMuted,
            Pen? hairline,
            Pen? borderPen,
            Typeface body,
            Typeface bold,
            Typeface mono,
            double ppd)
        {
            dc.DrawRectangle(sunken, null, new Rect(0, top, width, panelHeight));
            double x = m.Gutter + 20.0;
            double maxW = Math.Max(60.0, width - x - m.Gutter);
            double cy = top + m.Gap;

            if (!string.IsNullOrWhiteSpace(vm.StatusSummary))
            {
                DrawTrimmedLabel(dc, vm.StatusSummary, x, cy, lineH, maxW, body, m.SmallTextSize, textPrimary, ppd);
                cy += lineH + m.Gap * 0.5;
            }

            if (!string.IsNullOrWhiteSpace(vm.Diagnostic))
            {
                DrawTrimmedLabel(dc, "Diagnostic: " + vm.Diagnostic, x, cy, lineH, maxW, body, m.SmallTextSize, textMuted, ppd);
                cy += lineH + m.Gap * 0.5;
            }

            if (vm.Failures.Count > 0)
            {
                DrawLabel(dc, string.Format(CultureInfo.InvariantCulture, "Failing tests ({0}):", vm.Failures.Count),
                    x, cy, lineH, bold, m.SmallTextSize, textPrimary, ppd);
                cy += lineH;

                for (int f = 0; f < vm.Failures.Count; f++)
                {
                    DrawTrimmedLabel(dc, "- " + vm.Failures[f], x + m.Gutter, cy, lineH, Math.Max(40.0, maxW - m.Gutter),
                        mono, m.SmallTextSize, textPrimary, ppd);
                    cy += lineH;
                }
            }
            else
            {
                DrawLabel(dc, "No exact failing test names reported.", x, cy, lineH, body, m.SmallTextSize, textMuted, ppd);
                cy += lineH;
            }

            cy += m.Gap;
            double ax = x;
            ax = DrawActionChip(dc, "Copy", vm.RepoKey, "copy", vm.CanCopyFailures, ax, cy, chipH, m, bold, borderPen, ppd);
            if (vm.HasLinkedTicket)
            {
                ax = DrawActionChip(dc, "Open Linked Ticket", vm.RepoKey, "open-ticket", vm.CanOpenLinkedTicket, ax, cy, chipH, m, bold, borderPen, ppd);
            }
            else
            {
                ax = DrawActionChip(dc, "Draft Bug Ticket", vm.RepoKey, "draft-bug", vm.CanDraftBugTicket, ax, cy, chipH, m, bold, borderPen, ppd);
            }

            ax = DrawActionChip(dc, "Start Fix Session", vm.RepoKey, "fix-session", vm.CanStartFixSession, ax, cy, chipH, m, bold, borderPen, ppd);
            _ = DrawActionChip(dc, "Trigger Nightly Check", vm.RepoKey, "trigger", vm.CanTriggerNightlyCheck, ax, cy, chipH, m, bold, borderPen, ppd);

            if (hairline != null)
            {
                dc.DrawLine(hairline, new Point(0, top + panelHeight - 0.5), new Point(width, top + panelHeight - 0.5));
            }
        }

        private double DrawActionChip(
            DrawingContext dc,
            string caption,
            string repoKey,
            string actionKind,
            bool enabled,
            double x,
            double y,
            double chipH,
            RichSurfaceMetricsSnapshot m,
            Typeface bold,
            Pen? borderPen,
            double ppd)
        {
            Brush? fill = resolver.ResolveBrush(this, enabled ? "Control" : "Band");
            Brush? ink = resolver.ResolveBrush(this, enabled ? "TextPrimary" : "TextMuted");
            var ft = new FormattedText(caption, host.UiCulture, FlowDirection.LeftToRight, bold, m.SmallTextSize, ink, ppd);
            double w = ft.Width + m.Gutter * 2;
            var rect = new Rect(x, y, w, chipH);
            dc.DrawRoundedRectangle(fill, borderPen, rect, m.CornerRadius, m.CornerRadius);
            dc.DrawText(ft, new Point(x + m.Gutter, y + (chipH - ft.Height) / 2.0));
            hitRegions.Add(new HitRegion(rect, repoKey, actionKind, enabled));
            return x + w + m.Gap;
        }

        private static double EstimateExpandedHeight(NightlyMatrixRowViewModel vm, double lineH, double chipH, double gap)
        {
            double h = gap * 2;
            if (!string.IsNullOrWhiteSpace(vm.StatusSummary))
            {
                h += lineH + gap * 0.5;
            }

            if (!string.IsNullOrWhiteSpace(vm.Diagnostic))
            {
                h += lineH + gap * 0.5;
            }

            if (vm.Failures.Count > 0)
            {
                h += lineH * (vm.Failures.Count + 1);
            }
            else
            {
                h += lineH;
            }

            h += gap + chipH + gap;
            return h;
        }

        private void DrawLabel(
            DrawingContext dc,
            string text,
            double x,
            double y,
            double rowH,
            Typeface typeface,
            double size,
            Brush? ink,
            double ppd)
        {
            var ft = new FormattedText(text, host.UiCulture, FlowDirection.LeftToRight, typeface, size, ink, ppd);
            dc.DrawText(ft, new Point(x, y + (rowH - ft.Height) / 2.0));
        }

        private void DrawTrimmedLabel(
            DrawingContext dc,
            string text,
            double x,
            double y,
            double rowH,
            double maxW,
            Typeface typeface,
            double size,
            Brush? ink,
            double ppd)
        {
            var ft = new FormattedText(text, host.UiCulture, FlowDirection.LeftToRight, typeface, size, ink, ppd)
            {
                MaxTextWidth = Math.Max(12.0, maxW),
                MaxLineCount = 1,
                Trimming = TextTrimming.CharacterEllipsis,
            };
            dc.DrawText(ft, new Point(x, y + (rowH - ft.Height) / 2.0));
        }

        private void DrawBadge(
            DrawingContext dc,
            string badge,
            double x,
            double y,
            double h,
            Brush? fill,
            Brush? ink,
            Pen? borderPen,
            Typeface typeface,
            double size,
            double gap,
            double radius,
            double ppd)
        {
            var ft = new FormattedText(badge, host.UiCulture, FlowDirection.LeftToRight, typeface, size, ink, ppd);
            double w = ft.Width + gap * 2;
            dc.DrawRoundedRectangle(fill, borderPen, new Rect(x, y, w, h), radius, radius);
            dc.DrawText(ft, new Point(x + gap, y + (h - ft.Height) / 2.0));
        }
    }
#endif
}
