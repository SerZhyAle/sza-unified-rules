#nullable enable
using System.Collections.Generic;

namespace PQShell.Modern.Help
{
    /// <summary>
    /// Plain-language operator guidance topics for every main module and secondary window
    /// in modern PQShell. Follows house text style (two-dot ellipses and plain hyphen).
    /// </summary>
    internal static class PqContextHelpTopics
    {
        public static IReadOnlyList<PqHelpTopic> CreateAllTopics()
        {
            return new[]
            {
                BuildOverview(),
                BuildDashboard(),
                BuildProjects(),
                BuildTicketFlowBoard(),
                BuildTicketWorkbench(),
                BuildInboxQuiz(),
                BuildDependencyGraph(),
                BuildReleases(),
                BuildActiveWorkers(),
                BuildTelemetry(),
                BuildTerminalDeck(),
                BuildHealthHub(),
                BuildLabManager(),
                BuildCodeChanges(),
                BuildAppearance(),
                BuildCommandLog(),
                BuildProviderLimits(),
                BuildProviders(),
                BuildProviderRoutes(),
                BuildNewSpec(),
                BuildSessionLaunch(),
                BuildRegister(),
                BuildDoctor(),
                BuildDailyReport(),
                BuildOpenProblems(),
                BuildDryRunPreview(),
                BuildAbout(),
                BuildExternalControl()
            };
        }

        private static PqHelpTopic BuildOverview()
        {
            return new PqHelpTopic(
                PqContextHelpCatalog.IndexTopicId,
                "PQShell Overview & Help Index",
                "PQShell is your desktop control panel for monitoring portfolio repositories, steering ticket queues, watching worker passes, checking provider limits, and running diagnostics. Every main module and secondary window supports F1 and the header ? help button.",
                new[]
                {
                    "Pick a section in the left rail (Workspace, Operations, Diagnostics, or Shell) to switch views.",
                    "Check the bottom status strip for active worker counts, stop states, repository count, theme, and density.",
                    "Use Pause, Resume, or Stop in the command bar when you need to slow or halt worker launches.",
                    "Use Columns.. on any table to show, hide, resize, reorder, or reset columns; changes persist across restarts.",
                    "Use Open window to detach any module into its own independent window alongside the main shell.",
                    "Press F1 or click ? in the top-right corner of any window or dialog for plain-language guidance."
                },
                new[]
                {
                    new PqHelpElementEntry("sections", "Navigation sections", "Groups modules into Workspace, Operations, Diagnostics, and Shell.", "Workspace holds Dashboard, Projects, Ticket Flow, Ticket Workbench, Worker Observatory, and Terminal Deck. Operations holds Inbox & Quiz (with Portfolio Queue), Dependency Graph, Releases, and Health Hub. Diagnostics holds Lab Manager, Code Changes, and Telemetry. Shell holds Appearance."),
                    new PqHelpElementEntry("status-strip", "Bottom status strip", "Summarizes worker banner state, repository count, theme, and density.", "Non-color words show active, paused, or stopped states so status stays readable under every theme including High Contrast."),
                    new PqHelpElementEntry("pause-stop", "Pause, Resume, and Stop levels", "Controls launching new worker passes and stopping running work.", "Pause stops new launches cleanly. Stop offers four levels matching lib/stop.ps1: pass (finish current pass), drain (stop starting new passes and let active finish), halt (stop gracefully), and kill (terminate immediately after confirmation)."),
                    new PqHelpElementEntry("table-columns", "Table column toggles", "Customize which columns appear and how wide they are.", "Click Columns.. to toggle visibility, drag column borders to resize, drag headers to reorder, click headers to sort, and choose Reset to restore defaults. Settings save in modern-ui-state.json."),
                    new PqHelpElementEntry("theme-density", "Theme and density switches", "Cycle System/Light/Dark themes and Compact/Comfortable density.", "Compact is the operator default so more rows fit on screen. Comfortable adds breathing room. Windows High Contrast overrides palette colors automatically for readability."),
                    new PqHelpElementEntry("tear-off", "Open window (tear-off)", "Opens the current module in its own modeless window.", "Useful when keeping Active Workers, Queue, or Terminal Deck visible side by side across monitors.")
                },
                new[]
                {
                    "module.dashboard",
                    "module.project-workspace",
                    "module.ticket-flow-board",
                    "module.ticket-workbench",
                    "module.inbox-quiz",
                    "module.dependency-graph",
                    "module.releases",
                    "module.worker-observatory",
                    "module.health-hub",
                    "module.lab-manager",
                    "module.code-changes",
                    "module.telemetry",
                    "module.appearance",
                    "module.command-log",
                    "dialog.provider-limits",
                    "dialog.providers",
                    "dialog.provider-routes",
                    "dialog.new-spec",
                    "dialog.session-launch",
                    "dialog.register",
                    "dialog.doctor",
                    "dialog.report-daily",
                    "dialog.report-problems",
                    "dialog.report-dryrun",
                    "dialog.about",
                    "dialog.external-control"
                });
        }

        private static PqHelpTopic BuildDashboard()
        {
            return new PqHelpTopic(
                "module.dashboard",
                "Dashboard",
                "Shows the whole portfolio on one screen: worker buttons on top, projects, queue and releases on the left, running workers and finished passes on the right, and the command log at the bottom.",
                new[]
                {
                    "Press Start worker to start one more worker; Start.. offers one pass, the whole queue, or one project.",
                    "Select a row in Projects or Queue: its name appears in the target field above the tables.",
                    "Use Pin Top, Run now, Hold, Release, Up, or Down on that target.",
                    "Right-click a row for everything else you can do with it; double-click opens it.",
                    "Read what each button did in the command log at the bottom.",
                    "Drag the lines between the parts to resize them; the sizes are kept."
                },
                new[]
                {
                    new PqHelpElementEntry("workers", "Start, Stop, Force kill, Pause", "Controls all workers at once.", "Stop workers lets each one finish its ticket. Force kill ends them at once after a question, and the tickets they were working on stay unfinished. Pause only stops new passes."),
                    new PqHelpElementEntry("questions", "Answer questions", "Opens the tickets that wait for your answer.", "The number counts these tickets in all projects."),
                    new PqHelpElementEntry("next-up", "Next up", "Names the tickets the workers take next.", "Click it to work the plan out again; Queue - Preview plan does the same."),
                    new PqHelpElementEntry("target", "Target field", "The project or ticket the buttons beside it act on.", "Select a row or type 'repo' or 'repo:ticket'. Up and Down move a ticket one row, or a project one rank."),
                    new PqHelpElementEntry("counts", "Project counts", "Questions, Manual test, External, Blocked, and To verify count the tickets in that state.", "A dash means the project keeps no ticket ledger. Last build and GitHub are read once when the page opens; the Releases tab with Refresh reads them again."),
                    new PqHelpElementEntry("live-updates", "Live updates and Refresh", "Live updates reads the tables again every 8 seconds, and not while the panel is minimized or in the tray.", "Turn it off to keep the tables still, and press Refresh when you want new values."),
                    new PqHelpElementEntry("open-window", "Open window", "Opens that table or the log in its own window.", "The Dashboard itself opens in a window with Shell - Open window.")
                },
                new[] { "module.project-workspace", "module.worker-observatory", "module.inbox-quiz", "module.releases", "module.command-log" });
        }

        private static PqHelpTopic BuildProjects()
        {
            return new PqHelpTopic(
                "module.project-workspace",
                "Projects",
                "Shows every registered portfolio repository, its ranking order, queue depth, runnable ticket count, role, and disk path. Use it to hold or release projects, open project folders, or stop work for a single repository.",
                new[]
                {
                    "Scan the State column for active, held, or disabled repositories.",
                    "Check Queued and Runnable counts to see where waiting tickets sit.",
                    "Select a repository to Hold, Release, or Open folder.",
                    "Use Stop on a repository to write STOP-repo__<key> without affecting other projects."
                },
                new[]
                {
                    new PqHelpElementEntry("columns", "Repository columns", "Key, Order, State, Queued, Runnable, Role, and Path.", "Toggle optional columns with Columns.., drag borders to resize, and click headers to sort. Saved per context in modern-ui-state.json."),
                    new PqHelpElementEntry("status-cues", "Status indicators", "Non-color badges mark held and disabled projects.", "[HELD] marks a project paused by a hold marker; disabled projects stay visible for inspection without receiving new passes."),
                    new PqHelpElementEntry("hold-release", "Hold project / Release project", "Temporarily skips or re-enables dispatch for the selected repository.", "Releasing a project automatically refreshes queue holds and logs the action in the Command Log console."),
                    new PqHelpElementEntry("open-folder", "Open folder", "Opens the repository folder in Windows Explorer.", "Safe read-only action that lets you inspect files directly."),
                    new PqHelpElementEntry("project-session", "New project session / Open Claude terminal here", "Starts an agent in the folder of the project, without a ticket.", "New project session asks which agent and what for. Open Claude terminal here starts Claude at once and names other work of the project in the Command Log. Robots take no new ticket there until the agent ends."),
                    new PqHelpElementEntry("stop-repo", "Stop repository", "Writes STOP-repo__<key> for one project only.", "Choose pass, drain, halt, or kill; higher-impact levels prompt for confirmation before acting.")
                },
                new[] { "module.inbox-quiz", "module.releases", "dialog.register", "dialog.new-spec", "dialog.session-launch" });
        }

        private static PqHelpTopic BuildTicketFlowBoard()
        {
            return new PqHelpTopic(
                "module.ticket-flow-board",
                "Ticket Flow",
                "Shows every queued, held, active-robot, and optional recent 24-hour ready ticket across all registered projects on one scrollable canvas. Each card pairs a 6-stage lifecycle stepper with its stage-entry timestamp, live robot status, and inline steering controls.",
                new[]
                {
                    "Switch between Flow Canvas (queue-ordered rows) and Stage Columns (cross-project 6-column board) from the top bar.",
                    "Read the summary counters and order cue (order=rank or order=list) to see queued, active-robot, ready, and blocked counts.",
                    "Use Project, Robots active only, Show Ready (24h), stage filter chips, or search (Ctrl+F) to narrow the board; press Esc to clear filters.",
                    "Read each card's horizontal 6-stage stepper and hover its stage-entry timestamp for the exact source (ledger-watch, events, runs, catalog-updated, or catalog-created).",
                    "Use inline buttons or the selected-ticket action bar to move, pin/unpin, hold/release, start, stop (pass, drain, halt, or kill), or cancel with a required archive reason; More adds Move to Top/Bottom/Before/After and Open Session.",
                    "Double-click any card (or press Enter) to open it in Ticket Workbench, jump to live robots in Worker Observatory, or detach the board via Open window."
                },
                new[]
                {
                    new PqHelpElementEntry("view-modes", "Flow Canvas and Stage Columns", "Switches between queue-ordered horizontal rows and a cross-project 6-column lifecycle board.", "Flow Canvas highlights execution order; Stage Columns groups cards into Draft, Approved, Tactical, In Progress, Implemented, and Verified. Your selected view mode persists in modern-ui-state.json."),
                    new PqHelpElementEntry("stage-stepper", "Six-stage stepper and timestamps", "Displays Draft -> Approved -> Tactical -> In Progress -> Implemented -> Verified with non-color overlay badges.", "Completed steps show [v], the active stage shows [*], and off-track states show [PARTIAL], [BROKEN], [BLOCKED], [TEST], [HELD], [STALLED], or [QUAR]. Hover the yyyy-MM-dd HH:mm timestamp to inspect age and source."),
                    new PqHelpElementEntry("active-robots", "Active robot status and Observatory jump", "Marks tickets with a live worker slot, agent/model, elapsed time, and heartbeat age.", "Stopping workers show [STOPPING] with their pending stop level. Click Open Observatory (or the robot badge) to inspect the live stream in Worker Observatory."),
                    new PqHelpElementEntry("filters-search", "Filters, stage chips, and search", "Narrows the canvas by project, active robots, recent 24h ready tickets, stage chips, or text query.", "Top summary counters always reflect the full portfolio so active work stays visible. Project, Robots active only, and Show Ready (24h) preferences persist in modern-ui-state.json. Press Ctrl+F to focus search and Esc to dismiss notices or clear filters.", "Ctrl+F"),
                    new PqHelpElementEntry("reorder-pin", "Reorder and Pin / Unpin", "Moves tickets up, down, to the top or bottom, or before or after another ticket via mutex-locked 'pq move', and pins or unpins via 'pq pin' / 'pq unpin'.", "When queueOrder=rank is active, cross-project moves show a non-blocking dismissible notice explaining that ranking still governs cross-project order."),
                    new PqHelpElementEntry("steering-cancel", "Start, Stop, Hold, and Cancel..", "Steers ticket execution without leaving the canvas.", "Stop offers pass, drain, halt, and kill with confirmation for halt and kill. Hold/Release toggles queue holds reversibly. Cancel.. routes through update.ps1 -Status Archived with a required single-line reason ('not needed: <reason>' or 'duplicate of <id>') and active-robot confirmation."),
                    new PqHelpElementEntry("tear-off-refresh", "Tear-off window and live refresh", "Hosts the board in a wide independent window (1280x760 default) with 4-second auto-refresh.", "Auto-refresh follows the shell Auto refresh setting while the board is loaded, preserves scroll offsets and selection across updates, and pauses cleanly when unloaded. Press F5 to refresh immediately.", "F5")
                },
                new[] { "module.project-workspace", "module.ticket-workbench", "module.worker-observatory", "module.inbox-quiz", "module.dependency-graph" });
        }

        private static PqHelpTopic BuildInboxQuiz()
        {
            return new PqHelpTopic(
                "module.inbox-quiz",
                "Inbox & Quiz",
                "Brings every waiting owner decision into one 5-tab workbench: Spec Approvals, Questions, Owner Actions, Manual Tests, and External & Stalled, plus a switchable Portfolio Queue view for pinning, holding, and dry-run planning.",
                new[]
                {
                    "Watch the live count badges on all 5 tabs (Ctrl+1 through Ctrl+5) and filter by Project, Age, Priority, or search (Ctrl+F); press Esc to clear filters or dismiss a confirmation toast, and F5 to refresh.",
                    "Use the Impact (default), Oldest, or Project sort chips to put the highest-unblock items or oldest waits first.",
                    "Review Spec Approvals one by one with Approve, Request Changes, or Reject; every decision writes immediately with a confirmation toast and never merges separate approvals.",
                    "Answer Questions once per grouped shared question card to update every affected waiting ticket cleanly, checking (Recommended) labels without auto-answering.",
                    "Work through Owner Actions grouped into 9 fixed sittings with Done (observed result) or Defer, and sign off Manual Tests with Launch Build / Open Folder, screenshots, and Pass or Fail with notes.",
                    "Click Re-check explicitly on External Waits, use Resume / Open Workbench / Launch Selective Session on Stalled tickets, click Discuss in AI Quiz session for deeper tickets, or switch to Portfolio Queue anytime."
                },
                new[]
                {
                    new PqHelpElementEntry("tabs-filters", "Five badged tabs, filters, sort chips, and toast banner", "Coordinates Spec Approvals, Questions, Owner Actions, Manual Tests, and External & Stalled under shared filters and immediate feedback.", "Switch tabs with Ctrl+1..5, jump to search with Ctrl+F, clear active filters or dismiss the toast with Esc, and reload with F5. Sort defaults to Impact (most blocked tickets freed first), with quick chips for Oldest and Project. Every immediate write-back shows a non-color [OK], [INFO], [WARN], or [ERR] toast banner.", "Ctrl+1..5"),
                    new PqHelpElementEntry("spec-approvals", "Individual Spec Approval cards", "Shows a 6-line summary, open choices, and the full readable specification beside each pending APPROVE: ticket.", "Approve records your words and moves the ticket to Approved. Request Changes saves typed or voice-dictated feedback and keeps the ticket in BlockQuestions. Reject requires a reason and archives it. Strategic approvals are strictly individual with no batch Approve All shortcut."),
                    new PqHelpElementEntry("shared-questions", "Grouped shared Questions", "Groups identical non-approval Q: questions across repositories while displaying every affected ticket chip.", "Each option shows its plain consequence and highlights (Recommended) guidance without ever auto-answering. Submitting writes your answer to every affected ticket and reports any partial failure honestly."),
                    new PqHelpElementEntry("owner-actions", "Owner Actions by sitting", "Groups owner-only DO: tasks into 9 fixed sittings with total downstream unblock counts.", "Enter the short observed result to enable Done (with optional voice dictation when available), or click Defer / Defer sitting to route through owner-acts.ps1 -Defer."),
                    new PqHelpElementEntry("manual-tests", "Manual Device Tests checklist", "Searchable table of BlockNeedUserTest tickets with platform filter chips (All, Android, Windows, Web, Other).", "Launch Build / Open Folder opens the latest build or project folder read-only without running a publish. Attach or paste screenshots to copy non-overwriting files into attachments/, then click Pass or Fail with notes."),
                    new PqHelpElementEntry("external-stalled", "External Waits and Stalled recovery", "Lists BlockExternal store/PR waits alongside idle-held, quarantined, dropped, and queue-held tickets.", "External re-checks run only when you click Re-check or Re-check all visible (zero background polling). Stalled tickets offer one-click Resume, Open Workbench, Launch Selective Session, and Discuss in AI Quiz session."),
                    new PqHelpElementEntry("ai-quiz-escalation", "Discuss in AI Quiz session", "Opens a focused interactive quiz session (/sq <repo>:<id>) for the selected ticket.", "Starts directly inside the embedded Session Deck with ticket context environment variables, and falls back automatically to an external terminal when the deck is unavailable."),
                    new PqHelpElementEntry("portfolio-queue", "Switchable Portfolio Queue view", "Preserves the full Portfolio Queue table and single-click steering bar inside the same module and tear-off window.", "Switch between Inbox & Quiz Workbench and Portfolio Queue from the header bar to use Pin Top, Hold / Release, Preview Plan, persistent Columns.., and [PIN] / [HELD] non-color indicators.")
                },
                new[] { "module.ticket-workbench", "module.terminal-deck", "module.project-workspace", "dialog.report-dryrun", "module.worker-observatory", "dialog.new-spec" });
        }

        private static PqHelpTopic BuildReleases()
        {
            return new PqHelpTopic(
                "module.releases",
                "Releases",
                "Unifies release monitoring, release preparation, private phone build delivery, read-only channel probes, safe store staging, and audited Owner Go confirmations in one command center, with a switchable Classic Table view.",
                new[]
                {
                    "Scan the Multi-channel Release Matrix to compare GitHub, winget, MS Store, Play, Chrome, Edge, VS Code, and Other states alongside the Closed without build backlog.",
                    "Adjust the overdue backlog threshold (default 10+ tickets) or use filter chips (All, Overdue, In Flight, Blocked/Error, In Prep) to focus on urgent projects.",
                    "Select any project to open the Project Release Prep side panel with active release number, prep phase, window-freeze state, clickable blockers, unpublished builds, and release-ready ticket counts.",
                    "Click Build & Deliver to Phone for a private build with SHA-256 verification, delivery folder update, and instant notification when your Android companion is connected.",
                    "Run Probe Project or Probe All Channels on demand for read-only store checks without automatic hourly polling, and use Stage Store Package to inspect PASS/FAIL/MANUAL staging steps without uploading.",
                    "Use Record Owner Go.. or Start Guided Release Session.. only when preflight is PASS for that exact product and version; every public tag, upload, and publish stays inside a confirmed attended session."
                },
                new[]
                {
                    new PqHelpElementEntry("release-matrix", "Multi-channel Release Matrix", "Project-by-channel overview across GitHub, winget, MS Store, Play, Chrome, Edge, VS Code, and Other.", "Non-color badges ([LIVE], [WAIT], [SUP], [OFF], [ERR], [NONE]) mark every channel state clearly across Light, Dark, and High Contrast themes. Missing ledgers and unreadable records display honest muted explanations instead of zeros."),
                    new PqHelpElementEntry("overdue-backlog", "Closed without build overdue threshold", "Sortable backlog column highlighting projects with unbuilt tickets.", "Defaults to amber [OVERDUE] at 10+ tickets closed since the last build (clamped 1..500) and saves in modern-ui-state.json."),
                    new PqHelpElementEntry("prep-pane", "Project Release Prep side panel", "Collapsible right-hand checklist for the selected project.", "Shows active release number, prep phase, [FREEZE] window-freeze state, remaining pre-release blockers (click to jump straight to Ticket Workbench), unpublished builds, release-ready count, and recent audited Go records."),
                    new PqHelpElementEntry("build-deliver", "Build & Deliver to Phone", "One-click private build delivery under the shared build token.", "Builds the selected project, writes integrity SHA-256 sidecars and the LATEST marker, updates the readout immediately, and publishes an in-process delivery notification to a connected Android companion through External control without opening any new network port."),
                    new PqHelpElementEntry("live-probe", "Live Channel Probe", "On-demand read-only checks via Probe Project or Probe All Channels.", "Highlights newly published versions, stalled reviews, and unverified channels with a copyable Google Play manual confirm command. Probes run on demand and from the daily scheduled watch, never on an automatic hourly timer."),
                    new PqHelpElementEntry("safe-staging", "Safe Store Staging", "Runs preflight, package verification, and listing checks without uploading.", "Presents a PASS, FAIL, and MANUAL checklist with next click paths so public stores are never touched by a staging click."),
                    new PqHelpElementEntry("owner-go-gate", "Audited Owner Go Gate", "Explicit modal confirmation bound to an exact project, version, and PASS preflight verdict.", "Records append-only approvals locally and opens guided attended release sessions inside Session Deck (or an external terminal fallback). Silent tags, uploads, and publishes never happen from this panel."),
                    new PqHelpElementEntry("classic-table", "Switchable Classic Table view", "Preserves the original read-only release ledger table inside the same module and tear-off window.", "Switch between Release Command Center and Classic Table from the header bar anytime to inspect cached columns, resize widths, or open RELEASES.md.")
                },
                new[] { "module.project-workspace", "module.ticket-workbench", "module.terminal-deck", "dialog.external-control", "dialog.report-daily", "dialog.report-problems" });
        }

        private static PqHelpTopic BuildActiveWorkers()
        {
            return new PqHelpTopic(
                "module.worker-observatory",
                "Worker Observatory",
                "Watches every active autonomous robot pass side by side in a live responsive tile wall, with structured activity feeds, advisory amber/red stall warnings, a 10-minute Recently Finished strip, and switchable Active Workers and Recent Passes table views.",
                new[]
                {
                    "Monitor active worker cards in the Live Observatory tile wall, or open the module in an independent secondary-monitor window via Open window.",
                    "Double-click any card (or press Inspect) to expand it full-screen with search, category filters, raw-detail toggle, and quick jump buttons.",
                    "Use Stop after pass or Abort directly on amber [QUIET] or red [THRASH] cards; warnings are strictly advisory and never auto-stop a worker.",
                    "Stop all lets every worker finish its current ticket and take no new one; Abort all cuts every running pass off now. Right-click a card or a table row for Stop or Abort of that worker only.",
                    "Check the collapsible Recently Finished strip at the bottom for outcomes, status moves, durations, and costs from the last 10 minutes.",
                    "Switch to the Active Workers or Recent Passes bar tabs anytime to use classic sortable table workflows and the Command Log console."
                },
                new[]
                {
                    new PqHelpElementEntry("tile-wall", "Live tile wall and secondary monitor", "Automatically sizes the responsive grid for 1, 2, 4, 6, 8, or more active workers across main and tear-off windows.", "Each card shows slot, project, ticket ID/title, provider/model, phase pill, elapsed time, last activity age, estimated cost, and a [LIVE] or [HEARTBEAT] stream badge."),
                    new PqHelpElementEntry("expand-filters", "Double-click expand, search, and filters", "Double-click any worker card to expand it full-screen with live case-insensitive search and filter toggle pills (All, Notes only, Tools, Errors only).", "Toggle Concise versus Raw details, scroll freely without losing your spot (use Jump to latest to resume following), jump to Ticket Workbench, Code Changes Diff, or Project Workspace, and press Esc or Back to Grid to return.", "Esc"),
                    new PqHelpElementEntry("stall-warnings", "Amber/red stall warnings and stop controls", "Silent cards turn amber [QUIET] after the configurable threshold (default 180 seconds) and red [THRASH] on error bursts or repeated failing loops.", "Warnings are advisory only and never stop workers automatically. Explicit Stop after pass writes STOP-worker__<slot> level pass; Abort asks for confirmation first."),
                    new PqHelpElementEntry("recently-finished", "10-minute Recently Finished strip", "Collapsible bottom strip retaining passes that exited within the last 10 minutes.", "Shows verdict badge, repo:ticket, StatusBefore -> StatusAfter transition, duration, and cost. Click a row to open the ticket; your collapsed/expanded preference saves in modern-ui-state.json."),
                    new PqHelpElementEntry("empty-state", "Calm empty state", "When zero workers are running, explains why without error noise.", "Reports Idle, Paused, Stopped, or Provider Limit alongside upcoming runnable queued tickets and a one-click Start Worker button."),
                    new PqHelpElementEntry("table-views", "Switchable table views", "Bar commands switch between Live Observatory (tiles), Active Workers, and Recent Passes.", "Preserves column resize, reorder, visibility, sorting, STOP/PAUSE steering, and F1 help in the same tab or tear-off window.")
                },
                new[] { "module.telemetry", "module.command-log", "module.code-changes", "module.project-workspace", "dialog.provider-limits", "dialog.report-problems" });
        }

        private static PqHelpTopic BuildTelemetry()
        {
            return new PqHelpTopic(
                "module.telemetry",
                "Telemetry & Agent-Chat Monitor",
                "Gives live, local insight into portfolio pass throughput, outcomes, durations, estimated costs, version and model comparisons, route circuit breakers, cross-model audit queues, own-program adoption, inter-agent chat streams, and completed Recent Passes history.",
                new[]
                {
                    "Open Trends (Ctrl+1) to check daily passes, outcomes, duration, and estimated cost across 24h, 7d (default), 30d, or All time with instant project and provider filters.",
                    "Open Compare (Ctrl+2) to compare Canon version, Plugin version, Provider, Model, Complexity band, or Project while checking sample sizes and no evidence badges.",
                    "Open Circuit Breakers (Ctrl+3) to inspect Open, Tripped, and Probing routes and scrub the read-only replay slider to see why a route tripped.",
                    "Open Cross-Audit & Adoption (Ctrl+4) to toggle independent cross-model audit, filter Pending, Skipped, or Capped tickets, re-queue an eligible ticket, and view own-program adoption.",
                    "Open Agent Chat (Ctrl+5) to watch live progress notes and active shared findings with remaining validity timers for any registered project.",
                    "Open Recent Passes (Ctrl+6) anytime for the classic sortable pass history table, or click Export Web Report.. to generate and open the offline HTML dashboard via pq charts."
                },
                new[]
                {
                    new PqHelpElementEntry("trends-cost", "Trends & Cost", "Native interactive charts for daily passes, outcome breakdown, duration, and estimated cost across 24h, 7d, 30d, or All.", "Opens on Last 7 Days by default so trends stay meaningful. Dollar totals are always labeled List-price estimate beside an explicit Unknown count whenever usage or pricing data is missing, rather than silently treating missing passes as zero."),
                    new PqHelpElementEntry("compare", "Version & Model Comparison", "Interactive comparison across Canon version, Plugin version, Provider, Model, Complexity band, and Project.", "Mirrors the portfolio comparison report honestly: any group with fewer than 5 judged passes (n < 5) or a shift within +/-15 percentage points reports no evidence instead of claiming an improvement or regression."),
                    new PqHelpElementEntry("breakers", "Route Circuit Breakers & Replay", "Shows every active provider/model route state (Open, Tripped, or Probing), trip reason, hold expiration, and held passes/minutes.", "Scrub the read-only replay slider to step through historical decisions and inspect rolling shares at each pass. Safety breakers cannot be auto-disabled from this view."),
                    new PqHelpElementEntry("cross-audit", "Cross-Model Audit & Adoption", "Provides the explicit ON/OFF cross-model audit toggle, minGrade and maxBounces configuration readout, and own-program adoption snapshot.", "Filter Pending, Skipped, Capped, or All review rows and click Re-queue Audit on any eligible ticket. Adoption figures show date, period, share percent, missing-reason count, and per-project rows."),
                    new PqHelpElementEntry("agent-chat", "Live Agent-Chat Monitor", "Displays real-time progress notes and active shared findings for the selected repository with ticket, agent, and message-kind filters.", "Shows live remaining validity countdown timers and scope freshness badges. Trust rule: agent chat is strictly descriptive and read-only; it never grants locks, leases, or permissions."),
                    new PqHelpElementEntry("web-export", "Export Web Report..", "Exports and opens the existing offline HTML telemetry dashboard via pq charts.", "Uses the active time window and stays strictly local with zero cloud uploads or listening network ports."),
                    new PqHelpElementEntry("recent-passes", "Recent Passes table", "Preserves the classic sortable worker pass history inside the switchable Telemetry surface.", "Shows Ticket, Outcome, Move, Agent, Seconds, Cost, Exit Code, and Finished with Open Spec, Open in external editor, and Select for steering actions.")
                },
                new[] { "module.worker-observatory", "module.inbox-quiz", "dialog.provider-limits", "dialog.report-daily" });
        }

        private static PqHelpTopic BuildTerminalDeck()
        {
            return new PqHelpTopic(
                "module.terminal-deck",
                "Terminal Deck",
                "Hosts interactive terminal panes for running portfolio commands and watching agent streams directly inside PQShell, with split layouts, floating tear-off tabs, search, and scrollback.",
                new[]
                {
                    "Open or focus a terminal pane to run commands or watch live output.",
                    "Use split panes or tear-off windows when comparing multiple sessions side by side.",
                    "Press Ctrl+F to search scrollback output without leaving the pane.",
                    "Close panes carefully; active sessions show a safe-close confirmation before terminating."
                },
                new[]
                {
                    new PqHelpElementEntry("panes", "Split panes and tear-off tabs", "Arrange multiple terminal panes in 1, 2, or 4 pane layouts.", "Detaching a tab keeps the live session running continuously inside a floating window."),
                    new PqHelpElementEntry("search", "Scrollback search", "Searches visible output and retained scrollback history.", "Press Ctrl+F to open, F3 / Shift+F3 to jump between hits, and Esc to close.", "Ctrl+F"),
                    new PqHelpElementEntry("links", "Link and file routing", "Detects ticket ids, paths, and URLs in terminal output.", "Click links only when you choose to open them; nothing prefetches automatically."),
                    new PqHelpElementEntry("themes", "Theme and scaling", "Matches Light, Dark, and High Contrast tokens automatically.", "Text sizes follow Compact or Comfortable density and system DPI scaling.")
                },
                new[] { "module.command-log", "module.worker-observatory", "module.appearance" });
        }

        private static PqHelpTopic BuildHealthHub()
        {
            return new PqHelpTopic(
                "module.health-hub",
                "Health Hub",
                "Unifies automated portfolio health monitoring in one screen: nightly test runs across watched projects, Daily Watch store and forum alerts, amber unreadable-source warnings, snooze filters, safe one-click Action Bridge buttons, and a switchable Providers & Limits table view.",
                new[]
                {
                    "Check the top Nightly Runs Matrix for green, red, stale, running, old-tree, never-ran, or unreadable projects, and expand any red project to see exact failing test names.",
                    "Read the amber Unreadable Source & Overdue Watch banner whenever a console, watcher, or daily routine gap appears so zero alerts is never confused with not checked.",
                    "Filter the Daily Watch Alert Feed with All, Critical only, New today, a single project selector, or the badged Snoozed (N) chip, and use Snooze until tomorrow to hide acknowledged items until next local midnight.",
                    "Use Action Bridge buttons to Draft Bug Ticket, Draft Reply in AI Session (draft-only without auto-posting), Open Source Page, or click Run Daily Watch Now for a read-only refresh.",
                    "Click the Health Trend Badge in the main status line, navigation rail, or system tray menu anytime to jump straight back to Health Hub.",
                    "Switch to Providers & Limits in the header bar whenever you want the classic sortable provider table with persistent columns, or open it in an independent window via Open window."
                },
                new[]
                {
                    new PqHelpElementEntry("nightly-matrix", "Nightly Runs Matrix", "Shows every watched project ordered actionable-first with status badge, last run time, red streak, and linked bug ticket.", "Expanding a red row reveals every exact failing test name with one-click Copy, Open Linked Ticket (when linked), Draft Bug Ticket (when unlinked), Start Fix Session, and Trigger Nightly Check."),
                    new PqHelpElementEntry("daily-watch-feed", "Daily Watch Alert Feed", "Groups findings into six sections: Ready to Publish, Stuck Reviews, Store Crashes & ANRs, Unreplied User Reviews, Forums Due for Update, and Community Mentions.", "Each card shows first-seen age, affected product or channel, non-color severity badge, optional [NEW] tag, and a separate Stuck External Waits summary strip below the feed."),
                    new PqHelpElementEntry("unreadable-banner", "Unreadable Source & Overdue Watch banner", "Amber disclosure naming every unreadable console, watcher, or outreach gap plus Daily Watch runs overdue by more than 26 hours.", "Guarantees that zero alerts is never mistaken for a clean check when a source could not be read."),
                    new PqHelpElementEntry("filter-snooze", "Filter chips & Snooze until tomorrow", "Narrows the hub to All, Critical only, New today, one project, or Snoozed (N).", "Snooze stores a lightweight view-only entry in health-hub-snooze.json expiring at next local midnight, hides snoozed cards behind Snoozed (N) with one-click Unsnooze, and never permanently silences real crashes."),
                    new PqHelpElementEntry("action-bridge", "Action Bridge & read-only refresh", "Safe one-click workflows connecting alerts to tickets, AI drafts, web links, and refresh.", "Draft Bug Ticket pre-fills New Specification with failure or crash details. Draft Reply in AI Session stays strictly draft-only without auto-posting. Open Source Page permits only web HTTP/HTTPS links. Run Daily Watch Now runs a single-flight read-only refresh and reloads the hub live."),
                    new PqHelpElementEntry("health-badge", "Actionable Health Trend Badge & tray parity", "Clickable live badge in the main status line, navigation rail, and system tray tooltip/menu.", "Primary actionable count sums red nightlies, active store crashes, unreplied user reviews, and overdue Daily Watch while excluding stuck external waits. Clicking opens Health Hub directly."),
                    new PqHelpElementEntry("providers-table", "Switchable Providers & Limits table view", "Classic sortable table preserving Agent, Provider, State, Live, and Ceiling columns.", "Show or hide columns with Columns.. and resize headers freely; settings persist in modern-ui-state.json alongside links to Subscriptions & Limits and PQ Doctor.")
                },
                new[] { "module.ticket-workbench", "module.terminal-deck", "dialog.new-spec", "dialog.provider-limits", "dialog.providers", "dialog.provider-routes", "dialog.doctor" });
        }

        private static PqHelpTopic BuildLabManager()
        {
            return new PqHelpTopic(
                "module.lab-manager",
                "Lab Manager",
                "Unifies Android phones and watches, emulators, Windows test stages, browser profiles, device leases, and shared build/emulator resource tokens in one screen with safe lifecycle controls, Owner Hold protection, live screenshot previews, and one-tap APK install.",
                new[]
                {
                    "Open Lab Manager to inspect the Unified Lab Inventory across Android Phones & Watches, Emulators, Windows Stages, Browser Profiles, and Shared Resource Tokens without waking sleeping machines.",
                    "Check lease ownership lines to see which session, ticket, and reason hold each target, and click Sweep Stale whenever stale leases appear.",
                    "Toggle Owner Hold with an optional note (such as Testing manually) to block automated checks and robot runs from touching a target while you use it.",
                    "Use Wake / Start, Save / Sleep, or Rest All Idle Targets to reclaim host memory from unleased virtual stages while skipping leased targets.",
                    "Select a running stage or online Android device and click Capture Screenshot to inspect the live screen; enable Auto-preview (5 s) only while actively watching a run (always starts OFF).",
                    "On Android phones or emulators, open Install & Launch to deploy and launch the latest delivered build for any Android project in one click."
                },
                new[]
                {
                    new PqHelpElementEntry("inventory", "Unified Lab Inventory", "Displays grouped cards for Android Phones & Watches, Emulators, Windows Stages, Browser Profiles, and Shared Resource Tokens.", "Filter chips narrow the card list to All, Android Phones & Watches, Emulators, Windows Stages, or Browser Profiles. Offline cables, missing adb, or unreachable hosts show plain-language warnings with retry instead of blocking the window."),
                    new PqHelpElementEntry("leases-sweep", "Lease Ownership & Sweep Stale", "Shows the holder session, project, ticket reason, held duration, and stale badge for every busy target.", "Stale leases are never purged silently on refresh. Click Sweep Stale with its visible count to run device-lease.ps1 -Verb Sweep -Json cleanly."),
                    new PqHelpElementEntry("owner-hold", "Owner Hold protection", "Places a target under Owner Hold with an optional inline note so no robot or automated check touches it.", "Check Health stays disabled and refused while Owner Hold is active. Overriding a live foreign session always requires explicit confirmation."),
                    new PqHelpElementEntry("lifecycle-rest", "Wake, Sleep, and Rest All Idle Targets", "Controls virtual stage power and reclaims host PC memory safely.", "Passive refresh never wakes sleeping stages automatically. Rest All Idle Targets saves unleased virtual stages while leaving every leased or viewer-attached target alone."),
                    new PqHelpElementEntry("screenshot-preview", "Zoomable Screenshot Preview (opt-in 5 s)", "Collapsible side pane hosting fit, 100%, zoom, and pan controls with Copy Image and Save Image..", "On-demand capture keeps idle usage near zero. The opt-in Auto-preview (5 s) toggle always starts OFF on launch and pauses automatically when hidden, deactivated, switched, sleeping, or failing."),
                    new PqHelpElementEntry("apk-install", "One-Tap Android APK Install & Launch", "Quick dropdown on Android devices and emulators listing latest delivered builds per Android project.", "Installs and launches the selected build through android-device.ps1 without wiping, resetting, or uninstalling personal data.")
                },
                new[] { "module.worker-observatory", "module.health-hub", "dialog.doctor" });
        }

        private static PqHelpTopic BuildCodeChanges()
        {
            return new PqHelpTopic(
                "module.code-changes",
                "Code Changes & Safety-Net Inspector",
                "Shows live per-project working-tree changes, pass-scoped diffs, Safety-Net backup freshness across all repositories, non-destructive snapshot copy recovery, and an opt-in guarded local commit helper.",
                new[]
                {
                    "Pick a repository in Live Changes (or jump straight from Project Workspace, Worker Observatory, or Recent Passes) to inspect modified, added, deleted, renamed, and untracked files.",
                    "Click a finished pass to bind its ticket and timestamp pill while reviewing the repository's current diff.",
                    "Read the diff in Auto mode (side-by-side on wide panes, unified on narrow panes) with whitespace toggle, word wrap, and jump shortcuts.",
                    "Switch to Safety-Net to check exact tree-snapshot and whole-backup ages across every repository plus extraRepos, and click Take Snapshot Now whenever a backup is overdue.",
                    "Select any snapshot, run Compare with Current first, and use Restore Copy.. to save a safe copy without overwriting unrelated work.",
                    "Use Commit.. only for explicit local release moments on the checked-out branch; nothing ever auto-commits or pushes."
                },
                new[]
                {
                    new PqHelpElementEntry("live-changes", "Live Changes", "Per-project file list grouped by repository with instant count badges.", "Shows modified, added, deleted, renamed, and untracked files with non-color badges, calm Clean states, and isolated unreadable-folder errors. Active and selected projects refresh live; click Scan all for an on-demand sweep across every repository."),
                    new PqHelpElementEntry("pass-filtering", "Pass-Scoped Filtering", "Pairs a repository's current changes with a finished pass's ticket and timestamp.", "Jump here via Worker Observatory, Project Workspace, or Inspect Code Changes in Recent Passes to display the active pass pill and clear it in one click when done."),
                    new PqHelpElementEntry("diff-viewer", "Auto Side-by-Side / Unified Diff", "Responsive diff viewer with non-color +, -, and @ markers.", "Uses side-by-side layout on wide panes and collapses to unified on narrow panes (press M to cycle). Includes Ignore whitespace (Alt+W), Word wrap (Alt+Z), Next/Prev change (F8/Shift+F8), Next/Prev hunk (F7/Shift+F7), Find (Ctrl+F), and binary/size-cap guard banners.", "M"),
                    new PqHelpElementEntry("safety-net-board", "Safety-Net Health Board", "Tracks automatic snapshot and whole-backup freshness for every repository plus extraRepos.", "Displays exact ages of refs/backup/autosnap snapshots and whole-backup archives with non-color Fresh, Amber, Overdue, and Unreadable badges, unfinished-backup warnings, and one-click Take Snapshot Now."),
                    new PqHelpElementEntry("snapshot-restore", "Snapshot Compare & Copy Restore", "Non-destructive snapshot timeline, file browser, compare, and copy recovery.", "Select a snapshot and run Compare with Current inside the diff viewer, then use Restore Copy.. to save a copy to a chosen path without silent overwrites or destructive git resets."),
                    new PqHelpElementEntry("guarded-commit", "Opt-In Guarded Commit", "Manual local-only commit helper for explicit release moments.", "Opens via Commit.. with an inspectable file checklist and message validation. Commits only checked files on the checked-out branch, never pushes, never bypasses git hooks (--no-verify), and never runs automatically.")
                },
                new[] { "module.project-workspace", "module.worker-observatory", "module.telemetry" });
        }

        private static PqHelpTopic BuildAppearance()
        {
            return new PqHelpTopic(
                "module.appearance",
                "Appearance",
                "Configures PQShell's theme, layout density, and automatic refresh behavior, and displays active host details such as the UI kit version, DPI awareness, High Contrast status, and settings file path.",
                new[]
                {
                    "Pick Follow Windows, Light, or Dark under Theme to update every open window immediately.",
                    "Switch Layout density between Compact (operator default) and Comfortable spacing.",
                    "Toggle Auto refresh if you prefer manual F5 refreshes on very large portfolios.",
                    "Check Host status to verify Sza.UiKit version, PerMonitorV2 DPI mode, and modern-ui-state.json location."
                },
                new[]
                {
                    new PqHelpElementEntry("theme-mode", "Theme", "Follow Windows, Light, or Dark palette.", "Changes apply immediately across the shell, panels, dialogs, and title bars. Saved in modern-ui-state.json."),
                    new PqHelpElementEntry("density-mode", "Layout density", "Compact (operator default) or Comfortable spacing.", "Compact fits maximum rows per screen; Comfortable increases padding and hit targets."),
                    new PqHelpElementEntry("auto-refresh", "Auto refresh", "Enables automatic refresh when portfolio files change.", "Turn off if you want updates only when pressing F5 or Refresh."),
                    new PqHelpElementEntry("notifications", "Desktop notifications", "Windows notifications about a stalled worker, a provider limit, a red night run, a delivered build and a waiting session.", "Each event is reported once until it is over, also while the window is hidden in the tray. A click opens the matching page. Critical only keeps stalled workers and red night runs; quiet hours hold back everything. The command log names each notification and the switch that held it back."),
                    new PqHelpElementEntry("external-control", "External control", "Turn remote listening on or off and open the External control window.", "Ships strictly off by default. Turning the switch on opens External control at device pairing and permissions; turning it off stops the listener immediately and opens nothing."),
                    new PqHelpElementEntry("antivirus", "Windows antivirus", "Add PQShell's own program files to the Microsoft Defender exclusions, or remove them.", "Shows the exact files first, then Windows asks for administrator permission. Nothing is excluded until you ask. The same actions run from an administrator command line: antivirus status, antivirus add --yes, antivirus remove."),
                    new PqHelpElementEntry("host-status", "Host status", "Shows Sza.UiKit version, PerMonitorV2 DPI awareness, High Contrast state, and settings path.", "Read-only diagnostics; High Contrast follows Windows Accessibility automatically.")
                },
                new[] { "pqshell-main", "dialog.about", "dialog.external-control" });
        }

        private static PqHelpTopic BuildCommandLog()
        {
            return new PqHelpTopic(
                "module.command-log",
                "Command Log Console",
                "Shows ANSI-stripped output from PQShell steering commands, hold/release calls, and queue actions inside a collapsible drawer or its own pop-out window.",
                new[]
                {
                    "Expand or collapse the drawer with Toggle; collapsed state and height persist.",
                    "Press Ctrl+F to filter output lines by keyword.",
                    "Click Copy to place clean, ANSI-free text on the clipboard for tickets or notes.",
                    "Click Clear to discard old lines from the current view without touching any log files on disk."
                },
                new[]
                {
                    new PqHelpElementEntry("toggle", "Toggle / Expand / Collapse", "Shows or hides the command log area.", "Your preference saves inside modern-ui-state.json."),
                    new PqHelpElementEntry("badges", "Tone badges", "Plain words tag command, success, warning, and error lines.", "Colors reinforce the badge text without replacing it."),
                    new PqHelpElementEntry("filter", "Filter (Ctrl+F)", "Filters visible lines case-insensitively.", "Press Esc to close the filter box and return focus to the log.", "Ctrl+F"),
                    new PqHelpElementEntry("copy-clear", "Copy and Clear", "Copies ANSI-clean text or clears the in-memory view.", "Never deletes runs.jsonl or worker logs on disk.")
                },
                new[] { "module.worker-observatory", "module.terminal-deck" });
        }

        private static PqHelpTopic BuildProviderLimits()
        {
            return new PqHelpTopic(
                "dialog.provider-limits",
                "Subscriptions & Limits",
                "Modeless dashboard combining local portfolio state with 'pq agents -Json' to show every AI provider's plan, quota pool state, limit hold countdown, 24-hour hits and cost, and live worker count.",
                new[]
                {
                    "Scan the state badges ([OK], [LIMIT], [RESERVE], [STOP], [MISSING]) to see which pools can accept work.",
                    "Select a row to inspect reset countdowns, evidence notes, and pool details in the bottom pane.",
                    "Drag the splitter or toggle columns with Columns..; both persist across restarts.",
                    "Toggle Auto-refresh off if you want to hold a snapshot still while reading."
                },
                new[]
                {
                    new PqHelpElementEntry("columns", "Pool columns (9 total)", "Shows order, provider, agent, plan, state, reset countdown, live workers, and 24h activity.", "Customize width, order, and visibility using Columns..; stored in modern-ui-state.json."),
                    new PqHelpElementEntry("cues", "Non-color state cues", "Word tags mark every pool condition.", "[LIMIT] means a temporary quota hold, [RESERVE] means Claude weekly reserve protection is active, [STOP] means a STOP marker exists, and [MISSING] means the CLI is not installed."),
                    new PqHelpElementEntry("splitter", "Details splitter", "Resizes the table and details pane split.", "Drag once and PQShell remembers DetailsHeightUnits inside modern-ui-state.json."),
                    new PqHelpElementEntry("auto-refresh", "Auto-refresh toggle", "Refreshes pool states every 8 seconds when enabled, while the panel is on screen.", "Turn off to pause updates without closing the window.")
                },
                new[] { "dialog.providers", "dialog.provider-routes", "module.health-hub" });
        }

        private static PqHelpTopic BuildProviders()
        {
            return new PqHelpTopic(
                "dialog.providers",
                "Model Providers",
                "Orders enabled AI model providers, shows which CLIs are installed, provides install hints for missing tools, and lets you release active limit holds or jump to Grade Routes.",
                new[]
                {
                    "Check each provider's installed status and read any missing-CLI install hint.",
                    "Turn a provider on or off with Enable / Disable; set the priority with Move to top, Move up and Move down.",
                    "Every change is saved at once; a running worker uses it from its next ticket.",
                    "Use Clear limit if you already confirmed a quota reset early."
                },
                new[]
                {
                    new PqHelpElementEntry("order", "Up / Down ordering", "Sets the fallback order used when picking an agent.", "Enabled providers sit at the top in exact priority order."),
                    new PqHelpElementEntry("enable", "Enable / Disable", "Controls whether PQShell may route work to a provider.", "Missing CLIs cannot be enabled until installed; the dialog shows the exact install hint."),
                    new PqHelpElementEntry("release-hold", "Release Hold", "Runs 'pq agents -Release <id>' to lift a limit hold.", "Use only after confirming quota is available again, or the next pass will hit the limit right away."),
                    new PqHelpElementEntry("routes", "Grade Routes..", "Opens the 0-100 complexity route editor.", "Adjust which models handle low, medium, and high complexity tickets.")
                },
                new[] { "dialog.provider-limits", "dialog.provider-routes", "module.health-hub" });
        }

        private static PqHelpTopic BuildProviderRoutes()
        {
            return new PqHelpTopic(
                "dialog.provider-routes",
                "Grade Routes",
                "Edits 0-100 complexity routing rules (gradeScale: 100), escalation step, optional raters, Claude-only parallel mode ('On'/'ultracode'), weekly reserve threshold, and noOpus flag.",
                new[]
                {
                    "Review route rows for each agent and check their max complexity grade (0 to 100).",
                    "Use Add or Edit on a route or rater row; validation checks bounds and naming rules before saving.",
                    "Adjust Claude weekly reserve percent or noOpus only when protecting subscription quota.",
                    "Save applies the validated JSON with gradeScale: 100."
                },
                new[]
                {
                    new PqHelpElementEntry("grade-scale", "0-100 grade scale", "Routes map ticket complexity grades (0 to 100) to models.", "Always saved with gradeScale: 100 so older and newer tools agree on the scale."),
                    new PqHelpElementEntry("parallel", "Parallel mode (Claude only)", "Maps On to 'ultracode' for Claude routes.", "Validation refuses enabling parallel on non-Claude agents."),
                    new PqHelpElementEntry("raters", "Raters", "Configures complexity rater commands, models, and timeouts.", "Timeout must stay between 10 and 600 seconds; names follow harness validation rules."),
                    new PqHelpElementEntry("claude-reserve", "Claude weekly reserve / noOpus", "Optional quota protection for Claude subscriptions.", "Unchanged reserve values and unset escalation steps remain omitted on save.")
                },
                new[] { "dialog.providers", "dialog.provider-limits" });
        }

        private static PqHelpTopic BuildNewSpec()
        {
            return new PqHelpTopic(
                "dialog.new-spec",
                "New Specification",
                "Captures a new Draft ticket inside any registered repository, with optional ticket type prefixes, 0-100 or Auto complexity, file attachments, pasted clipboard screenshots, and closed-duplicate override.",
                new[]
                {
                    "Choose Target project and optional Ticket type (Feature, Bugfix, or Hotfix).",
                    "Enter a clear description; leave Slug blank to let spec-draft name it automatically.",
                    "Pick Auto, Light, Medium, Hard, or an exact pinned 0-100 grade under Complexity.",
                    "Attach files or paste screenshots from the clipboard if needed.",
                    "Click Create specification at the bottom of the form (or press Ctrl+Enter); if exit code 3 reports a closed duplicate, confirm Allow closed duplicate to retry."
                },
                new[]
                {
                    new PqHelpElementEntry("confirm-submit", "Create specification (Ctrl+Enter)", "Submits the form from the highlighted primary button at the bottom of the window or via Ctrl+Enter from any field.", "Flushes any in-progress text edit before creating the Draft ticket. Press Esc or click Cancel to close without saving.", shortcut: "Ctrl+Enter"),
                    new PqHelpElementEntry("type-pin", "Ticket type and auto-pin", "Hotfix adds the hotfix- prefix and pins the ticket automatically.", "Leaving Hotfix reverts a pin added automatically by the type selector."),
                    new PqHelpElementEntry("complexity", "Complexity (0-100 / Auto)", "Auto lets the rater choose; exact grades save as '<nn> pinned'.", "Single-digit grades pad with a leading zero (for example '05 pinned')."),
                    new PqHelpElementEntry("attachments", "Attachments and clipboard paste", "Attach files or paste PNG screenshots straight from clipboard.", "Rejects filenames containing ';' and ignores duplicate paths. Temporary pasted PNGs clean up automatically on close."),
                    new PqHelpElementEntry("duplicate", "Allow closed duplicate", "Retries capture with -AllowClosedDuplicate after exit code 3.", "Use only when intentionally filing a fresh ticket similar to an already closed one."),
                    new PqHelpElementEntry("error-details", "Error Details", "Opens the full copyable capture error report when a command fails.", "Helpful when diagnosing long validation messages.")
                },
                new[] { "module.inbox-quiz", "module.project-workspace", "dialog.register" });
        }

        private static PqHelpTopic BuildSessionLaunch()
        {
            return new PqHelpTopic(
                "dialog.session-launch",
                "Start Session",
                "Starts an agent of your choice on one ticket, or on a whole project when opened from a project row. The window shows the prompt the agent will get and checks for limits, leases and other work first; nothing starts before you press Start session.",
                new[]
                {
                    "Choose the agent and a preset. Full ticket lifecycle fits most tickets.",
                    "Add your own instructions if the preset does not say enough, and read the finished prompt below.",
                    "Leave the robot hold on when the agent will change files in the project.",
                    "Read the check. Red stops the start, yellow is a warning you can accept.",
                    "Click Start session (or press Ctrl+Enter). The agent opens in a Session Deck tab."
                },
                new[]
                {
                    new PqHelpElementEntry("launch.preset", "Preset", "Decides what the agent is asked to do with the ticket.", "Custom presets saved by the classic panel appear in the same list. Save as preset keeps the agent, the text and your instructions for the next time."),
                    new PqHelpElementEntry("launch.hold", "Hold robots on this project", "Robots finish the ticket they have and take no new one here until the session ends.", "The hold belongs to the agent's process. When the agent ends or crashes, the robots go on by themselves. The first state of the switch follows yieldToOwner in repos.json."),
                    new PqHelpElementEntry("launch.instructions", "Your instructions", "Text added to the prompt of the preset.", "Password, token and API key options are refused, because other programs can read a command line. Long texts belong into the ticket."),
                    new PqHelpElementEntry("launch.check", "Check before the start", "Looks at the agent program, provider limits, ticket leases, robots, open sessions and repository locks.", "A missing program or another session on the same ticket stops the start. Work on other tickets of the project only asks for Proceed in parallel. Switch moves to an agent that is free now."),
                    new PqHelpElementEntry("launch.start", "Start session (Ctrl+Enter)", "Runs the check once more and starts the agent in the project folder.", "When the Session Deck cannot take the session, the same command opens in a terminal window.", shortcut: "Ctrl+Enter")
                },
                new[] { "module.terminal-deck", "module.ticket-workbench", "dialog.provider-limits" });
        }

        private static PqHelpTopic BuildRegister()
        {
            return new PqHelpTopic(
                "dialog.register",
                "Register Project",
                "Adds an initialized repository folder to the portfolio registry so PQShell can monitor its ledger, show its queue, and launch passes when enabled.",
                new[]
                {
                    "Click Browse.. to choose the absolute path of the repository folder.",
                    "Confirm or customize the short project key.",
                    "Choose one of the 6 plain-language permission modes matching how autonomous agents may act.",
                    "Leave auto-enable off unless you want workers to start picking tickets immediately after registration.",
                    "Click Register; if a stamp or path error appears, follow the plain-language remediation hint."
                },
                new[]
                {
                    new PqHelpElementEntry("path", "Folder path (Browse..)", "Selects an existing local repository root.", "Absolute paths are required; relative paths trigger a plain-language reminder."),
                    new PqHelpElementEntry("permission-modes", "Permission modes (6 options)", "Explains each agent permission mode in plain words.", "The most permissive mode is labeled clearly so you choose intentionally."),
                    new PqHelpElementEntry("auto-enable", "Enable immediately", "Defaults to off for safety.", "Registering without enabling lets you inspect queue and Doctor results before any worker starts."),
                    new PqHelpElementEntry("errors", "Registration errors", "Translates harness codes into human next steps.", "For example, StampMissing explains how to adopt the canon with /adopt-canon before retrying.")
                },
                new[] { "module.project-workspace", "dialog.doctor", "dialog.new-spec" });
        }

        private static PqHelpTopic BuildDoctor()
        {
            return new PqHelpTopic(
                "dialog.doctor",
                "PQ Doctor - Health Check",
                "Runs 'pq doctor -All' across registered repositories to detect missing files, outdated rule stamps, trust issues, and catalog problems. Displays ANSI-clean output, a verdict badge, next steps, and a copyable summary.",
                new[]
                {
                    "Review the Verdict badge ([OK], [WARN], or [FAIL]) in the header or status line.",
                    "Read the Next step hint for the fastest fix (such as approving a trust dialog).",
                    "Inspect the full ANSI-clean output below for per-repository findings.",
                    "Click Re-run Doctor after fixing issues, or Copy to paste the summary into a ticket."
                },
                new[]
                {
                    new PqHelpElementEntry("verdict", "Verdict badge", "Shows PASS, WARN, or FAIL counts without relying on color.", "[FAIL] highlights problems that block dispatching or require attention."),
                    new PqHelpElementEntry("next-step", "Next step remediation", "Suggests concrete actions for common findings.", "Turns raw diagnostic codes into clear operator instructions."),
                    new PqHelpElementEntry("output", "ANSI-clean report output", "Displays full command output with escape codes stripped.", "Hosted inside the built-in terminal surface for smooth scrolling and search."),
                    new PqHelpElementEntry("rerun-copy", "Re-run Doctor and Copy", "Re-executes checks or copies a clean summary.", "Read-only diagnostics; modifies no repository files.")
                },
                new[] { "dialog.report-problems", "dialog.report-daily", "module.health-hub" });
        }

        private static PqHelpTopic BuildDailyReport()
        {
            return new PqHelpTopic(
                "dialog.report-daily",
                "Daily Activity Report (Last 24 Hours)",
                "Summarizes portfolio activity over the last 24 hours, including passes completed, tickets moved, and any findings reported.",
                new[]
                {
                    "Read the Verdict badge to see whether the last 24 hours were clean or carry findings.",
                    "Review pass and movement totals across repositories.",
                    "Click Copy to share or archive the plain-text summary."
                },
                new[]
                {
                    new PqHelpElementEntry("verdict", "Summary verdict", "Shows [OK] Clean or warning/error counts.", "Uses non-color labels matching every other report window."),
                    new PqHelpElementEntry("details", "24-hour output lines", "Lists completed passes, moved tickets, and findings.", "Severity-styled using Sza.UiKit palette roles."),
                    new PqHelpElementEntry("copy-refresh", "Refresh and Copy", "Reloads live figures or copies clean report text.", "Read-only report; never modifies ledgers or queues.")
                },
                new[] { "dialog.report-problems", "dialog.report-dryrun", "module.telemetry" });
        }

        private static PqHelpTopic BuildOpenProblems()
        {
            return new PqHelpTopic(
                "dialog.report-problems",
                "Open Problems (Last 7 Days)",
                "Lists open portfolio findings from the last 7 days with severity cues ([HIGH], [WARN]), rule identifiers such as PQ-LIMIT01, measured values, and evidence file paths.",
                new[]
                {
                    "Start at [HIGH] items first; they signal holds, exceeded thresholds, or stopped agents.",
                    "Read the evidence path beside each rule id to inspect the source file.",
                    "Use Doctor or Subscriptions & Limits to resolve underlying issues, then refresh."
                },
                new[]
                {
                    new PqHelpElementEntry("severity", "Severity cues ([HIGH] / [WARN])", "Pairs clear word tags with Sza.UiKit semantic roles.", "Zero raw hex colors; adapts automatically to Light, Dark, and High Contrast."),
                    new PqHelpElementEntry("evidence", "Rule id and evidence path", "Names the exact rule and file behind each finding.", "Helps trace alerts quickly without guessing."),
                    new PqHelpElementEntry("copy-refresh", "Refresh and Copy", "Re-runs the problems check or copies plain text.", "Safe read-only diagnostic view.")
                },
                new[] { "dialog.report-daily", "dialog.doctor", "dialog.provider-limits" });
        }

        private static PqHelpTopic BuildDryRunPreview()
        {
            return new PqHelpTopic(
                "dialog.report-dryrun",
                "Execution Plan Preview",
                "Simulates what the portfolio dispatcher would launch next without changing any queue files, taking leases, or starting workers.",
                new[]
                {
                    "Check how many slots are ready to launch in the verdict badge.",
                    "Inspect planned 'repo:ticket' slots and any skipped or held reasons.",
                    "Adjust pins or holds in Queue or Projects, then refresh the preview."
                },
                new[]
                {
                    new PqHelpElementEntry("slots", "Planned dispatch slots", "Shows the exact tickets selected for upcoming worker slots.", "Read-only simulation; launches zero processes."),
                    new PqHelpElementEntry("skips", "Skipped and held reasons", "Explains why waiting tickets or projects were passed over.", "Helps catch forgotten holds, limit windows, or blocked chains."),
                    new PqHelpElementEntry("copy-refresh", "Refresh and Copy", "Re-runs dry-run simulation or copies the plan.", "Safe to run at any time while workers are running.")
                },
                new[] { "module.inbox-quiz", "module.project-workspace", "dialog.report-daily" });
        }

        private static PqHelpTopic BuildAbout()
        {
            return new PqHelpTopic(
                "dialog.about",
                "About PQ Control Panel",
                "Shows the product description, build version read directly from CANON_VERSION, author name, offline-safe local operator guide link, website link, and a Copy button for version details.",
                new[]
                {
                    "Check the Version line when reporting issues or comparing builds.",
                    "Click the local operator guide link when present to read offline documentation.",
                    "Click Copy to place the title, version, author, and website on the clipboard."
                },
                new[]
                {
                    new PqHelpElementEntry("version", "Version", "Matches the repository root CANON_VERSION file.", "No source revision suffix is appended; read directly from build metadata."),
                    new PqHelpElementEntry("offline", "Offline guarantee", "Opening About never contacts the network.", "External website links open only when you click them."),
                    new PqHelpElementEntry("links", "Guide and website links", "Opens the local operator guide (if present) or author site.", "Missing local guide files are omitted cleanly instead of failing."),
                    new PqHelpElementEntry("copy", "Copy version details", "Copies title, version, author, and URL.", "Quick paste into tickets or notes.")
                },
                new[] { "pqshell-main", "module.appearance" });
        }

        private static PqHelpTopic BuildExternalControl()
        {
            return new PqHelpTopic(
                "dialog.external-control",
                "External control",
                "Sets up optional direct TLS remote control so your linked phone can watch portfolio state, stream worker and terminal updates, and run commands. Remote listening ships strictly off until you turn it on or press Add device at this PC.",
                new[]
                {
                    "In Personal mode (default), open My devices and press Add device to show the pairing QR code immediately. Port 47831, all interfaces (0.0.0.0), and your PC LAN address are filled in automatically and listening opens with a disclosure on the same screen.",
                    "Windows may show its own firewall dialog on the first link; PQShell adds no firewall rule and asks for no administrator rights. Pressing Cancel before a phone links returns listening to what it was.",
                    "Scan the QR code with your companion app. Linked phones appear under My devices with Remove, and older unmarked phones show 'Link again to use it without questions' while keeping their table rows.",
                    "Use Remove at any time to disconnect a lost or old device immediately and drop its live stream.",
                    "Open Advanced and switch Access mode between Personal and Strict when you want per-command grants, presets, and Ask on PC prompts (T1-T5).",
                    "Review and filter Recent requests to inspect device names, actions, outcomes, and failed checks in the local audit log."
                },
                new[]
                {
                    new PqHelpElementEntry("my-devices", "My devices and Add device (Personal mode)", "Lists your linked phones with Remove and provides one-act Add device pairing.", "Add device shows the QR code at once, fills port 47831, bind 0.0.0.0, and your LAN address when empty, turns listening on, and notes that linked devices can open files and control this computer. Unmarked phones keep their command table rows and show 'Link again to use it without questions'."),
                    new PqHelpElementEntry("t1", "This device and listening switch", "Controls the opt-in TLS 1.2/1.3 listener, port, network addresses, certificate fingerprint, and offline Drive status.", "Stays synchronized with the External control switch on Appearance. Turning it off stops listening immediately and drops active streams."),
                    new PqHelpElementEntry("t2", "Waiting for your answer (Ask on PC)", "Lists live confirmation prompts with a countdown plus Allow and Decline buttons.", "Appears only while a command from Strict mode or an unmarked phone awaits your decision. Revoking the device or switching listening off aborts pending prompts immediately."),
                    new PqHelpElementEntry("t3", "Who can control this device (Strict mode)", "Pairs devices by short-lived QR code or token, manages risk-tier presets and per-verb grants, and offers one-click Revoke.", "Shown in Strict mode. Raising non-read-only commands to Always asks once with Cancel focused. Commands that require device confirmation stay capped at Ask."),
                    new PqHelpElementEntry("t4", "Commands this program accepts", "Read-only summary of remote commands grouped by risk class.", "Starts collapsed so everyday controls stay easy to reach; commands that always ask locally are clearly marked."),
                    new PqHelpElementEntry("t5", "Recent requests and local audit log", "Shows the newest remote and local setup requests with text and outcome filters in both Personal and Strict modes.", "Secrets, tokens, and spoken text are redacted automatically. Click Open the full log to inspect or copy more entries."),
                    new PqHelpElementEntry("advanced", "Advanced (Access mode: Personal / Strict)", "Switches this PC locally between Personal and Strict mode with one sentence explaining the difference.", "Personal mode lets your linked devices open files and run commands without questions. Strict mode asks and checks each permission using the stored grant table.")
                },
                new[] { "module.appearance", "module.worker-observatory", "module.terminal-deck" });
        }

        private static PqHelpTopic BuildTicketWorkbench()
        {
            return new PqHelpTopic(
                "module.ticket-workbench",
                "Ticket Workbench",
                "Opens ticket specifications inside PQShell in deduplicated tabs or floating windows, with formatted preview, safe plain-text editing, attachments, audio playback, lifecycle timeline, and catalog-routed status changes.",
                new[]
                {
                    "Double-click a ticket row in Projects, Queue, Active Workers, Recent Passes, or Dependency Graph, or click a ticket ID in Terminal Deck.",
                    "Switch between Preview, Split, and Edit modes depending on whether you are reviewing or editing the specification.",
                    "Use Ctrl+S to save safely; conflicts with background worker updates stop silently overwriting disk files.",
                    "Expand the Attachment Gallery for screenshots, logs, drag-drop intake, Ctrl+V paste, and voice notes.",
                    "Open the Timeline pane to review prior passes, models, durations, outcomes, and status moves.",
                    "Use Tear Off to float any open ticket tab into its own window, and Re-dock to return it without losing edits."
                },
                new[]
                {
                    new PqHelpElementEntry("tabs", "Deduplicated tabs", "Tracks open tickets by repo:id so opening the same ticket focuses its existing tab.", "Badges such as [MODIFIED], [CONFLICT], [STATUS LOCK], and [ARCHIVED] remain readable without relying on color alone."),
                    new PqHelpElementEntry("view-modes", "Preview, Split, and Edit modes", "Toggle formatted preview beside or in place of the plain-text editor.", "Undo/Redo (Ctrl+Z/Ctrl+Y), Find (Ctrl+F), and Save (Ctrl+S) preserve original UTF-8 BOM and line endings.", "Ctrl+F"),
                    new PqHelpElementEntry("status-action", "Catalog Status.. action", "Routes status transitions safely through update.ps1 instead of raw text edits.", "Editing the header **Status:** line directly is blocked until reverted or changed through Status.."),
                    new PqHelpElementEntry("attachments", "Attachments and audio gallery", "Displays screenshots with lightbox zoom, logs, and audio recordings beside the spec.", "Drag files in or press Ctrl+V to paste a screenshot or file without overwriting existing attachments.", "Ctrl+V"),
                    new PqHelpElementEntry("timeline", "Lifecycle timeline pane", "Lists chronological worker passes from runs.jsonl including model, duration, cost, and outcome.", "Highlights repeated failures or thrashing across passes."),
                    new PqHelpElementEntry("conflict-guard", "Conflict warning banner", "Prevents overwriting changes made on disk by a background robot after load.", "Offers Inspect Diff, Save Backup Copy, Reload From Disk, and Overwrite Deliberately."),
                    new PqHelpElementEntry("tear-off", "Tear Off and Re-dock", "Moves a tab into an independent floating window and back without losing undo, find, or dirty state.", "Window bounds and layout preferences persist in modern-ui-state.json.")
                },
                new[] { "module.project-workspace", "module.inbox-quiz", "module.dependency-graph", "module.terminal-deck" });
        }

        private static PqHelpTopic BuildDependencyGraph()
        {
            return new PqHelpTopic(
                "module.dependency-graph",
                "Dependency Graph",
                "Draws active cross-project blocker chains as a zoomable map so you can spot top chain roots, held blockers stalling other projects, and dependency cycles without reading flat text lists.",
                new[]
                {
                    "Open Dependency Graph to load active open blocker chains (archived and completed tickets stay excluded by default).",
                    "Use the project filter, search box, or cross-project/held toggles to focus on one area.",
                    "Inspect the top-roots summary strip to see which blocker unblocks the largest downstream chain.",
                    "Click any node to view details and run Pin, Hold/Release, or Run Now; double-click to open it in Ticket Workbench."
                },
                new[]
                {
                    new PqHelpElementEntry("roots", "Top chain roots", "Highlights root blockers sorted by transitive downstream unblock count.", "Cross-project counts show how many tickets in other repositories wait on each root."),
                    new PqHelpElementEntry("held-blockers", "Held cross-project blockers", "Flags held blockers holding back downstream tickets with [HELD BLOCKING N].", "Uses Warning or Danger semantic tones so stalled cross-project chains stand out clearly."),
                    new PqHelpElementEntry("cycles", "Cycle detection ([CYCLE])", "Marks every node and edge in a dependency cycle unmistakably.", "Cycles break safely during layout so rendering never stalls or loops infinitely."),
                    new PqHelpElementEntry("filters", "Project filter and search", "Narrows the canvas to matching projects, tickets, or held chains.", "Completed and archived tickets remain excluded by default for instant readability."),
                    new PqHelpElementEntry("navigation", "Zoom, pan, and Fit controls", "Scroll to zoom, drag to pan, press F to fit, or press 1 to reset to 100%.", "Tab cycles through nodes and Enter opens the selected ticket.", "F"),
                    new PqHelpElementEntry("quick-actions", "Open and steering actions", "Provides Open in Workbench, Pin, Hold/Release, Run Now, and optional Launch.", "Double-clicking any node opens or focuses its tab inside Ticket Workbench.")
                },
                new[] { "module.ticket-workbench", "module.inbox-quiz", "module.project-workspace" });
        }
    }
}
