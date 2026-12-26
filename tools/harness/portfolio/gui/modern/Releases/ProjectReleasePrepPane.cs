#nullable enable
// CANONR-1086 (child 4/5 of CANONR-0938): project release prep side panel. A pure-.NET controller
// turns one matrix row plus the latest probe, delivery and staging results into pane lines and
// actions; the interface half draws those lines and hosts the action bar.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
#if !PQSHELL_RELEASES_CORE_ONLY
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

namespace PQShell.Modern.Releases
{
    public sealed class ReleasePaneLine
    {
        public ReleasePaneLine(string text, ReleaseTone? tone = null, bool heading = false, string actionId = "")
        {
            Text = text;
            Tone = tone ?? ReleaseCenterThemeAdapter.Plain;
            IsHeading = heading;
            ActionId = actionId;
        }

        public string Text { get; }
        public ReleaseTone Tone { get; }
        public bool IsHeading { get; }
        public string ActionId { get; }
        public bool IsActionable => ActionId.Length > 0;
    }

    public sealed class ProjectReleasePrepController : IDisposable
    {
        public const string BlockerActionPrefix = "blocker:";
        public const string CopyPlayActionPrefix = "copy-play:";
        public const int RecentApprovalCount = 5;

        private readonly IReleaseCommandCenterFeed _feed;
        private readonly Func<ReleaseCenterNavigationHooks> _hooks;
        private readonly Func<string, int, IReadOnlyList<ReleaseGoApprovalRecord>> _approvals;
        private readonly Action<string> _copy;
        private readonly object _gate = new object();
        private readonly Dictionary<string, ReleaseProbeRunResult> _probes = new Dictionary<string, ReleaseProbeRunResult>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, ReleaseDeliveryResult> _deliveries = new Dictionary<string, ReleaseDeliveryResult>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, StoreStagingChecklistResult> _stagings = new Dictionary<string, StoreStagingChecklistResult>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _busy = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private int _disposed;

        public ProjectReleasePrepController(
            IReleaseCommandCenterFeed feed,
            Func<ReleaseCenterNavigationHooks>? hooks = null,
            Func<string, int, IReadOnlyList<ReleaseGoApprovalRecord>>? approvals = null,
            Action<string>? copyToClipboard = null)
        {
            _feed = feed ?? throw new ArgumentNullException(nameof(feed));
            _hooks = hooks ?? (() => ReleaseCenterNavigationHooks.Empty);
            _approvals = approvals ?? ((_, _) => Array.Empty<ReleaseGoApprovalRecord>());
            _copy = copyToClipboard ?? (_ => { });
            _feed.SnapshotUpdated += OnSnapshotUpdated;
            _feed.ProbeCompleted += OnProbeCompleted;
            _feed.DeliveryCompleted += OnDeliveryCompleted;
            _feed.StagingCompleted += OnStagingCompleted;
        }

        public event EventHandler? StateChanged;

        public string ProjectKey { get; private set; } = string.Empty;
        public string Feedback { get; private set; } = string.Empty;
        public ReleaseCenterNavigationHooks Hooks => _hooks();
        public IReleaseCommandCenterFeed Feed => _feed;

        public ReleaseProjectMatrixRow? Row => _feed.LatestSnapshot.Repos.FirstOrDefault(
            r => string.Equals(r.Key, ProjectKey, StringComparison.OrdinalIgnoreCase));

        public string StagedVersion => Find(_stagings, ProjectKey)?.Version ?? string.Empty;

        public bool IsBuilding => IsBusy("build");
        public bool IsProbing => IsBusy("probe");
        public bool IsStaging => IsBusy("stage");

        public void SetProject(string? projectKey)
        {
            ProjectKey = (projectKey ?? string.Empty).Trim();
            Feedback = string.Empty;
            Raise();
        }

        /// <summary>Records feedback from an action hosted outside the controller, such as the Go dialog.</summary>
        public void Report(string message)
        {
            Feedback = message ?? string.Empty;
            Raise();
        }

        public Task BuildAndDeliverAsync(CancellationToken ct = default) =>
            RunAsync("build", "Building and delivering..", async key =>
            {
                ReleaseDeliveryResult result = await _feed.BuildAndDeliverAsync(key, null, null, ct).ConfigureAwait(false);
                return result.Message;
            });

        public Task ProbeAsync(CancellationToken ct = default) =>
            RunAsync("probe", "Probing channels..", async key =>
            {
                ReleaseProbeRunResult result = await _feed.ProbeProjectAsync(key, false, ct).ConfigureAwait(false);
                return result.Summary.Length > 0 ? result.Summary : result.Message;
            });

        public Task StageStoreAsync(CancellationToken ct = default) =>
            RunAsync("stage", "Staging the store package (nothing is uploaded)..", async key =>
            {
                StoreStagingChecklistResult result = await _feed.StageStoreAsync(key, null, null, ct).ConfigureAwait(false);
                return result.Message;
            });

        public void Invoke(string actionId)
        {
            string id = actionId ?? string.Empty;
            if (id.StartsWith(BlockerActionPrefix, StringComparison.Ordinal))
            {
                string ticket = id.Substring(BlockerActionPrefix.Length);
                ReleaseHookResult result = _hooks().OpenTicketWorkbench(new ReleaseTicketTarget { RepoKey = ProjectKey, TicketId = ticket });
                Report(result.Handled ? string.Empty : result.Message);
                return;
            }

            if (id.StartsWith(CopyPlayActionPrefix, StringComparison.Ordinal))
            {
                string command = PlayCommand(id.Substring(CopyPlayActionPrefix.Length));
                if (command.Length == 0)
                {
                    return;
                }

                _copy(command);
                Report("Play confirm command copied. Run it only after checking the Play console.");
            }
        }

        public IReadOnlyList<ReleasePaneLine> Lines
        {
            get
            {
                var lines = new List<ReleasePaneLine>();
                ReleaseProjectMatrixRow? row = Row;
                if (row == null)
                {
                    lines.Add(new ReleasePaneLine("Select a project to see its release preparation.", heading: true));
                    return lines;
                }

                lines.Add(new ReleasePaneLine(row.Key, heading: true));
                if (Feedback.Length > 0)
                {
                    lines.Add(new ReleasePaneLine(Feedback));
                }

                lines.AddRange(row.Warnings.Select(w => new ReleasePaneLine(w, ReleaseCenterThemeAdapter.ForStepStatus(StoreStagingStepStatus.Manual))));
                AddPrep(lines, row);
                AddDelivery(lines, row);
                AddProbe(lines, row);
                AddStaging(lines);
                AddApprovals(lines);
                return lines;
            }
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
            {
                return;
            }

            _feed.SnapshotUpdated -= OnSnapshotUpdated;
            _feed.ProbeCompleted -= OnProbeCompleted;
            _feed.DeliveryCompleted -= OnDeliveryCompleted;
            _feed.StagingCompleted -= OnStagingCompleted;
        }

        private static void AddPrep(List<ReleasePaneLine> lines, ReleaseProjectMatrixRow row)
        {
            ReleasePrepChecklist prep = row.PrepChecklist;
            lines.Add(new ReleasePaneLine("Active release: " + (row.CurrentRelease.Length > 0 ? row.CurrentRelease : "not numbered")));
            lines.Add(new ReleasePaneLine(prep.Open ? "Prep phase: " + prep.Phase : "Release preparation is not open."));
            lines.Add(prep.FreezeActive
                ? new ReleasePaneLine("Window freeze is active.", ReleaseCenterThemeAdapter.ForFreeze())
                : new ReleasePaneLine("Window freeze: off"));
            if (prep.Warning.Length > 0)
            {
                lines.Add(new ReleasePaneLine(prep.Warning, ReleaseCenterThemeAdapter.ForStepStatus(StoreStagingStepStatus.Manual)));
            }

            lines.Add(new ReleasePaneLine(Count("Blockers before release", prep.OpenPreReleaseBlockers.Count), heading: true));
            foreach (ReleasePrepBlockerItem blocker in prep.OpenPreReleaseBlockers)
            {
                lines.Add(new ReleasePaneLine(
                    blocker.Id + " - " + blocker.Status + " - " + blocker.Title,
                    actionId: BlockerActionPrefix + blocker.Id));
            }

            lines.Add(new ReleasePaneLine(Count("Unpublished builds", row.UnpublishedBuilds.Count), heading: true));
            lines.AddRange(row.UnpublishedBuilds.Select(b => new ReleasePaneLine(b)));
            lines.Add(new ReleasePaneLine("Release-ready tickets: " + prep.ReleaseReadyTicketCount.ToString(CultureInfo.InvariantCulture)));
            lines.Add(new ReleasePaneLine(
                ReleaseMatrixController.BacklogColumnHeader + ": " + (row.ClosedWithoutBuildCount.HasValue
                    ? row.ClosedWithoutBuildCount.Value.ToString(CultureInfo.InvariantCulture)
                    : "unknown (" + row.ClosedWithoutBuildReason + ")"),
                ReleaseCenterThemeAdapter.ForBacklog(row.IsBacklogOverdue)));
        }

        private void AddDelivery(List<ReleasePaneLine> lines, ReleaseProjectMatrixRow row)
        {
            lines.Add(new ReleasePaneLine("Last phone delivery", heading: true));
            ReleaseDeliveryResult? run = Find(_deliveries, row.Key);
            if (run != null && !run.Ok)
            {
                lines.Add(new ReleasePaneLine(run.Message, ReleaseCenterThemeAdapter.ForStepStatus(StoreStagingStepStatus.Fail)));
            }

            bool fromRun = run != null && run.Ok;
            ReleaseDeliverySummary last = row.LastDelivery;
            if (!fromRun && !last.Available)
            {
                lines.Add(new ReleasePaneLine(last.ErrorText.Length > 0 ? last.ErrorText : "Nothing delivered yet."));
                return;
            }

            lines.Add(new ReleasePaneLine("Version: " + (fromRun ? run!.Version : last.Version)));
            DateTimeOffset? at = fromRun ? run!.DeliveredAtUtc : last.DeliveredAt;
            lines.Add(new ReleasePaneLine("Delivered: " + (at.HasValue ? ReleaseCenterThemeAdapter.FormatLocal(at.Value) : "time unknown")));
            IReadOnlyDictionary<string, string> hashes = fromRun ? run!.Sha256ByArtifact : last.Sha256ByArtifact;
            foreach (KeyValuePair<string, string> pair in hashes)
            {
                lines.Add(new ReleasePaneLine("SHA-256 " + pair.Key + ": " + pair.Value));
            }

            if (fromRun && hashes.Count == 0)
            {
                lines.AddRange(run!.Sha256Hashes.Select(h => new ReleasePaneLine("SHA-256: " + h)));
            }

            if (fromRun && run!.AndroidNotificationError.Length > 0)
            {
                lines.Add(new ReleasePaneLine("Phone was not notified: " + run.AndroidNotificationError,
                    ReleaseCenterThemeAdapter.ForStepStatus(StoreStagingStepStatus.Manual)));
            }
        }

        private void AddProbe(List<ReleasePaneLine> lines, ReleaseProjectMatrixRow row)
        {
            lines.Add(new ReleasePaneLine("Channel probe", heading: true));
            ReleaseProbeRunResult? probe = Find(_probes, row.Key);
            if (probe == null)
            {
                lines.Add(new ReleasePaneLine("Not probed in this session."));
            }
            else
            {
                List<ReleaseProbeChannelOutcome> mine = probe.Outcomes
                    .Where(o => o.RepoKey.Length == 0 || string.Equals(o.RepoKey, row.Key, StringComparison.OrdinalIgnoreCase))
                    .ToList();
                foreach (ReleaseProbeChannelOutcome outcome in mine.Where(o => o.Status != ReleaseProbeChannelStatus.Unchanged || o.IsStalledReview))
                {
                    string stalled = outcome.IsStalledReview ? " (review stalled)" : string.Empty;
                    ReleaseTone tone = outcome.IsNewlyPublished
                        ? ReleaseCenterThemeAdapter.ForChannelState(ReleaseChannelState.Live)
                        : ReleaseCenterThemeAdapter.ForProbeStatus(outcome.Status);
                    string what = outcome.IsNewlyPublished ? "newly published" : tone.Label;
                    lines.Add(new ReleasePaneLine(what + ": " + outcome.ChannelKey + " " + outcome.Detail + stalled, tone));
                }

                lines.Add(new ReleasePaneLine(probe.Summary.Length > 0 ? probe.Summary : probe.Message));
            }

            foreach (ReleaseChannelEntry entry in row.ChannelsByColumn.Values.SelectMany(v => v)
                .Where(e => e.State == ReleaseChannelState.Unverified))
            {
                lines.Add(new ReleasePaneLine(
                    "unverified: " + entry.Key + " - " + (entry.ProbeDetail.Length > 0
                        ? entry.ProbeDetail
                        : "no probe could confirm this channel"),
                    ReleaseCenterThemeAdapter.ForChannelState(ReleaseChannelState.Unverified)));
            }

            foreach (string channel in PlayCommands(row).Keys)
            {
                lines.Add(new ReleasePaneLine(
                    "Copy Play confirm command for " + channel,
                    ReleaseCenterThemeAdapter.ForStepStatus(StoreStagingStepStatus.Manual),
                    actionId: CopyPlayActionPrefix + channel));
            }
        }

        private void AddStaging(List<ReleasePaneLine> lines)
        {
            lines.Add(new ReleasePaneLine("Store staging", heading: true));
            StoreStagingChecklistResult? staging = Find(_stagings, ProjectKey);
            if (staging == null)
            {
                lines.Add(new ReleasePaneLine("Not staged in this session."));
                return;
            }

            foreach (StoreStagingStepItem step in staging.Steps)
            {
                lines.Add(new ReleasePaneLine(step.Step + " - " + step.Detail, ReleaseCenterThemeAdapter.ForStepStatus(step.Status)));
                if (step.NextAction.Length > 0)
                {
                    lines.Add(new ReleasePaneLine("Do: " + step.NextAction));
                }
            }

            if (staging.Steps.Count == 0)
            {
                lines.Add(new ReleasePaneLine(staging.Message));
            }

            if (staging.NextClickPath.Length > 0)
            {
                lines.Add(new ReleasePaneLine("Next: " + staging.NextClickPath));
            }

            lines.Add(new ReleasePaneLine("Nothing was uploaded."));
        }

        private void AddApprovals(List<ReleasePaneLine> lines)
        {
            lines.Add(new ReleasePaneLine("Recent Owner Go approvals", heading: true));
            IReadOnlyList<ReleaseGoApprovalRecord> records = _approvals(ProjectKey, RecentApprovalCount);
            if (records.Count == 0)
            {
                lines.Add(new ReleasePaneLine("None recorded."));
                return;
            }

            lines.AddRange(records.Select(r => new ReleasePaneLine(
                r.Version + " - " + r.Mode + " - " + ReleaseCenterThemeAdapter.FormatLocal(r.ApprovedAtUtc))));
        }

        /// <summary>Play confirm commands by channel: the ledger's, replaced by the latest probe's.</summary>
        private Dictionary<string, string> PlayCommands(ReleaseProjectMatrixRow row)
        {
            var commands = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (ReleaseChannelEntry entry in row.ChannelsByColumn.Values.SelectMany(v => v))
            {
                if (entry.RequiresOwnerConfirm && entry.PlayManualConfirmCommand.Length > 0)
                {
                    commands[entry.Key] = entry.PlayManualConfirmCommand;
                }
            }

            foreach (ReleaseProbeChannelOutcome outcome in Find(_probes, row.Key)?.Outcomes ?? Array.Empty<ReleaseProbeChannelOutcome>())
            {
                bool mine = outcome.RepoKey.Length == 0 || string.Equals(outcome.RepoKey, row.Key, StringComparison.OrdinalIgnoreCase);
                if (mine && outcome.PlayManualConfirmCommand.Length > 0)
                {
                    commands[outcome.ChannelKey] = outcome.PlayManualConfirmCommand;
                }
            }

            return commands;
        }

        private string PlayCommand(string channel)
        {
            ReleaseProjectMatrixRow? row = Row;
            return row != null && PlayCommands(row).TryGetValue(channel, out string? command) ? command : string.Empty;
        }

        private static string Count(string caption, int count) =>
            count == 0 ? caption + ": none" : caption + " (" + count.ToString(CultureInfo.InvariantCulture) + ")";

        private bool IsBusy(string operation)
        {
            lock (_gate)
            {
                return _busy.Contains(operation + ":" + ProjectKey);
            }
        }

        private T? Find<T>(Dictionary<string, T> map, string key) where T : class
        {
            lock (_gate)
            {
                return map.TryGetValue(key, out T? value) ? value : null;
            }
        }

        private async Task RunAsync(string operation, string running, Func<string, Task<string>> action)
        {
            string key = ProjectKey;
            if (key.Length == 0)
            {
                return;
            }

            lock (_gate)
            {
                if (!_busy.Add(operation + ":" + key))
                {
                    return;
                }
            }

            Report(running);
            string outcome = string.Empty;
            try
            {
                outcome = await action(key).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                outcome = "Cancelled.";
            }
            catch (ObjectDisposedException)
            {
                outcome = "The release center is closing.";
            }
            finally
            {
                lock (_gate)
                {
                    _busy.Remove(operation + ":" + key);
                }

                // A slow operation must not overwrite the feedback of a project selected meanwhile.
                if (string.Equals(key, ProjectKey, StringComparison.OrdinalIgnoreCase))
                {
                    Feedback = outcome;
                }

                Raise();
            }
        }

        private void OnSnapshotUpdated(object? sender, ReleaseSnapshotUpdatedEventArgs e) => Raise();

        private void OnProbeCompleted(object? sender, ReleaseProbeCompletedEventArgs e)
        {
            ReleaseProbeRunResult result = e.Result;
            if (result.AlreadyInFlight)
            {
                return;
            }

            lock (_gate)
            {
                if (result.ProjectKey.Length > 0)
                {
                    _probes[result.ProjectKey] = result;
                }
                else
                {
                    foreach (string repo in result.Outcomes.Select(o => o.RepoKey).Where(k => k.Length > 0).Distinct(StringComparer.OrdinalIgnoreCase))
                    {
                        _probes[repo] = result;
                    }
                }
            }

            Raise();
        }

        private void OnDeliveryCompleted(object? sender, ReleaseDeliveryCompletedEventArgs e)
        {
            Store(_deliveries, e.Result.ProjectKey, e.Result, e.Result.AlreadyInFlight);
        }

        private void OnStagingCompleted(object? sender, ReleaseStagingCompletedEventArgs e)
        {
            Store(_stagings, e.Result.ProjectKey, e.Result, e.Result.AlreadyInFlight);
        }

        private void Store<T>(Dictionary<string, T> map, string key, T value, bool skipped)
        {
            if (skipped || key.Length == 0)
            {
                return;
            }

            lock (_gate)
            {
                map[key] = value;
            }

            Raise();
        }

        private void Raise() => StateChanged?.Invoke(this, EventArgs.Empty);
    }

#if !PQSHELL_RELEASES_CORE_ONLY
    /// <summary>Action bar plus the drawn pane lines; actionable lines respond to mouse and keyboard.</summary>
    public sealed class ProjectReleasePrepPane : DockPanel, IDisposable
    {
        private readonly ProjectReleasePrepController _controller;
        private readonly KitCommandBar _commandBar;
        private readonly ReleasePaneLinesElement _lines;
        private readonly RichSurfacePaletteResolver _resolver;
        private bool _disposed;

        public ProjectReleasePrepPane(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ProjectReleasePrepController controller,
            IPageSession session,
            Func<string, Task> openGoDialog)
        {
            if (host == null) throw new ArgumentNullException(nameof(host));
            if (openGoDialog == null) throw new ArgumentNullException(nameof(openGoDialog));
            _resolver = resolver ?? throw new ArgumentNullException(nameof(resolver));
            _controller = controller ?? throw new ArgumentNullException(nameof(controller));

            LastChildFill = true;
            AutomationProperties.SetName(this, "Project release preparation");
            AutomationProperties.SetAutomationId(this, "pq.releases.prep");

            bool HasProject() => _controller.Row != null;
            KitCommand Command(string id, string caption, string glyph, string description, Func<bool> can, Func<Task> run) =>
                new KitCommand(id, caption, async _ => await run().ConfigureAwait(true))
                {
                    Glyph = glyph,
                    Place = CommandPlace.Bar,
                    CanRun = _ => HasProject() && can(),
                    Description = description
                };

            var commands = new[]
            {
                Command("releases.prep.build", "Build & Deliver to Phone", "action.deliver",
                    "Build the selected project and deliver it to the phone folder.",
                    () => !_controller.IsBuilding, () => _controller.BuildAndDeliverAsync()),
                Command("releases.prep.probe", "Probe Project", "action.release-probe",
                    "Read-only probe of this project's channels.",
                    () => !_controller.IsProbing, () => _controller.ProbeAsync()),
                Command("releases.prep.stage", "Stage Store Package", "action.stage-package",
                    "Prepare and check the store package without uploading it.",
                    () => !_controller.IsStaging, () => _controller.StageStoreAsync()),
                Command("releases.prep.go", "Record Owner Go..", "action.go-gate",
                    "Confirm the project and version and record the approval.",
                    () => true, () => openGoDialog(ReleaseGoGateService.ModeRecordGo)),
                Command("releases.prep.session", "Start Guided Release Session..", "action.play",
                    "Confirm the project and version and open an attended release session.",
                    () => _controller.Hooks.CanOpenGuidedReleaseSession, () => openGoDialog(ReleaseGoGateService.ModeGuidedSession))
            };

            _commandBar = new KitCommandBar(commands, () => new CommandContext(Array.Empty<string>(), Array.Empty<object>(), session)) { Wraps = true };
            AutomationProperties.SetName(_commandBar, "Release preparation actions");
            var barSurface = new KitBarSurface(hairlineAtTop: false) { Child = _commandBar };
            SetDock(barSurface, Dock.Top);
            Children.Add(barSurface);

            _lines = new ReleasePaneLinesElement(host, _resolver, _controller);
            Children.Add(_lines);

            _controller.StateChanged += OnStateChanged;
            _resolver.ThemeOrScaleChanged += OnStateChanged;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _controller.StateChanged -= OnStateChanged;
            _resolver.ThemeOrScaleChanged -= OnStateChanged;
        }

        private void OnStateChanged(object? sender, EventArgs e)
        {
            if (!Dispatcher.CheckAccess())
            {
                _ = Dispatcher.BeginInvoke(new Action(() => OnStateChanged(sender, e)));
                return;
            }

            if (!_disposed)
            {
                _commandBar.Refresh();
                _lines.Reload();
            }
        }
    }

    internal sealed class ReleasePaneLinesElement : FrameworkElement
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ProjectReleasePrepController _controller;
        private readonly List<(Rect Bounds, string ActionId)> _hits = new List<(Rect, string)>();
        private IReadOnlyList<ReleasePaneLine> _lines;
        private string _project = string.Empty;
        private string _focusedAction = string.Empty;
        private double _scroll;
        private double _contentHeight;

        public ReleasePaneLinesElement(PqKitHost host, RichSurfacePaletteResolver resolver, ProjectReleasePrepController controller)
        {
            _host = host;
            _resolver = resolver;
            _controller = controller;
            _lines = controller.Lines;
            Focusable = true;
            ClipToBounds = true;
            FocusVisualStyle = null;
            AutomationProperties.SetName(this, "Release preparation details");
            AutomationProperties.SetAutomationId(this, "pq.releases.prep.details");
            GotKeyboardFocus += (_, _) => InvalidateVisual();
            LostKeyboardFocus += (_, _) => InvalidateVisual();
        }

        public void Reload()
        {
            if (!string.Equals(_project, _controller.ProjectKey, StringComparison.Ordinal))
            {
                _project = _controller.ProjectKey;
                _scroll = 0;
                _focusedAction = string.Empty;
            }

            _lines = _controller.Lines;
            AutomationProperties.SetHelpText(this, string.Join(". ", _lines.Select(l => l.Tone.Compose(l.Text))));
            InvalidateVisual();
        }

        protected override void OnMouseWheel(MouseWheelEventArgs e)
        {
            ScrollBy(e.Delta > 0 ? -48 : 48);
            e.Handled = true;
        }

        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            Focus();
            Point at = e.GetPosition(this);
            string action = _hits.FirstOrDefault(h => h.Bounds.Contains(at)).ActionId;
            if (!string.IsNullOrEmpty(action))
            {
                _focusedAction = action;
                _controller.Invoke(action);
            }

            e.Handled = true;
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            List<string> actions = _lines.Where(l => l.IsActionable).Select(l => l.ActionId).ToList();
            int index = actions.IndexOf(_focusedAction);
            if (e.Key == Key.Down || e.Key == Key.Up)
            {
                // Arrows walk the actionable lines and, past the last one, scroll the text.
                int next = index + (e.Key == Key.Down ? 1 : -1);
                if (next >= 0 && next < actions.Count)
                {
                    _focusedAction = actions[next];
                    ShowFocused();
                }
                else
                {
                    ScrollBy(e.Key == Key.Down ? 48 : -48);
                }

                e.Handled = true;
            }
            else if ((e.Key == Key.Enter || e.Key == Key.Space) && index >= 0)
            {
                _controller.Invoke(_focusedAction);
                e.Handled = true;
            }
            else if (e.Key == Key.PageDown || e.Key == Key.PageUp)
            {
                ScrollBy(e.Key == Key.PageDown ? ActualHeight : -ActualHeight);
                e.Handled = true;
            }
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            _hits.Clear();
            if (width <= 24 || height <= 4)
            {
                return;
            }

            RichSurfaceMetricsSnapshot m = _resolver.BuildMetricsSnapshot();
            dc.DrawRectangle(_resolver.ResolveBrush(this, "SurfaceWindow"), null, new Rect(0, 0, width, height));
            double pixels = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var regular = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var bold = new Typeface(new FontFamily(_host.FontFamilyName), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            double y = m.Gap - _scroll;
            double textWidth = Math.Max(20.0, width - (m.Gutter * 2.0));

            foreach (ReleasePaneLine line in _lines)
            {
                bool toned = line.Tone.Badge.Length > 0;
                Brush? ink = _resolver.ResolveBrush(this, toned ? line.Tone.InkRole : (line.IsActionable ? "Accent" : "TextPrimary"));
                var text = new FormattedText(
                    line.Tone.Compose(line.Text), _host.UiCulture, FlowDirection.LeftToRight,
                    line.IsHeading ? bold : regular, line.IsHeading ? m.TextSize : m.SmallTextSize, ink, pixels)
                {
                    MaxTextWidth = textWidth
                };
                if (line.IsHeading)
                {
                    y += m.Gap;
                }

                var bounds = new Rect(m.Gutter / 2.0, y, width - m.Gutter, text.Height + 2.0);
                if (line.IsActionable)
                {
                    _hits.Add((bounds, line.ActionId));
                }

                if (y + bounds.Height > 0 && y < height)
                {
                    if (toned)
                    {
                        dc.DrawRectangle(_resolver.ResolveBrush(this, line.Tone.FillRole), null, bounds);
                    }

                    dc.DrawText(text, new Point(m.Gutter, y + 1.0));
                    if (line.IsActionable && IsKeyboardFocused && string.Equals(line.ActionId, _focusedAction, StringComparison.Ordinal))
                    {
                        dc.DrawRectangle(null, _resolver.CreatePen(this, "AccentRing", 1.5), bounds);
                    }
                }

                y += bounds.Height + 2.0;
            }

            _contentHeight = y + _scroll + m.Gap;
            if (_scroll > Math.Max(0, _contentHeight - height) + 0.5)
            {
                // The content shrank under the scroll position.
                _ = Dispatcher.BeginInvoke(new Action(() => ScrollBy(0)));
            }
        }

        private void ShowFocused()
        {
            Rect bounds = _hits.FirstOrDefault(h => string.Equals(h.ActionId, _focusedAction, StringComparison.Ordinal)).Bounds;
            double delta = bounds.Top < 0 ? bounds.Top : Math.Max(0, bounds.Bottom - ActualHeight);
            ScrollBy(delta);
        }

        private void ScrollBy(double delta)
        {
            _scroll = Math.Clamp(_scroll + delta, 0, Math.Max(0, _contentHeight - ActualHeight));
            InvalidateVisual();
        }
    }
#endif
}
