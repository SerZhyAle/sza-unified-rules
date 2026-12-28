using System;
using System.Threading.Tasks;
using PQShell.Modern.Dashboard;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui.Panels
{
    /// <summary>
    /// Shared <see cref="Sza.UiKit.Model"/> helpers for modern PQShell dashboard panels.
    /// </summary>
    internal static class DashboardUiHelpers
    {
        public static Tone ToUiTone(DashboardVisualTone tone)
        {
            return tone switch
            {
                DashboardVisualTone.Ok => Tone.Ok,
                DashboardVisualTone.Info => Tone.Info,
                DashboardVisualTone.Warning => Tone.Warning,
                DashboardVisualTone.Danger => Tone.Danger,
                _ => Tone.Neutral
            };
        }

        public static QuestionDialog BuildStopConfirmDialog(string id, string title, string message, string level, bool destructive, string? confirmCaption = null)
        {
            return new QuestionDialog(id, title, message)
            {
                Severity = destructive ? Tone.Danger : Tone.Warning,
                Width = DialogWidth.Medium,
                Answers = new[]
                {
                    new DialogAnswer("confirm", confirmCaption ?? (destructive ? $"Force {level}" : $"Stop ({level})"), destructive ? AnswerRole.Destructive : AnswerRole.Affirmative)
                    {
                        IsDefault = !destructive
                    },
                    new DialogAnswer("cancel", "Cancel", AnswerRole.Cancel)
                    {
                        IsDefault = destructive
                    }
                }
            };
        }

        public static KitCommand[] BuildStopSubmenuCommands(
            string idPrefix,
            DashboardActionCoordinator coordinator,
            string? targetKind,
            Func<CommandContext, string?> targetResolver)
        {
            string[] levels = { "pass", "drain", "halt", "kill" };
            var items = new KitCommand[levels.Length];
            for (int i = 0; i < levels.Length; i++)
            {
                string level = levels[i];
                bool destructive = level == "kill";
                string caption = level switch
                {
                    "pass" => "Stop after pass (pass)",
                    "drain" => "Drain current ticket (drain)",
                    "halt" => "Halt pass now (halt)",
                    _ => "Force kill process tree (kill)"
                };

                items[i] = new KitCommand($"{idPrefix}.{level}", caption, async ctx =>
                {
                    string? target = targetResolver(ctx);
                    if (string.IsNullOrEmpty(targetKind))
                    {
                        await coordinator.StopPortfolioAsync(level).ConfigureAwait(true);
                    }
                    else if (!string.IsNullOrWhiteSpace(target))
                    {
                        await coordinator.StopTargetAsync(level, targetKind, target).ConfigureAwait(true);
                    }
                    await ctx.Session.RefreshAsync().ConfigureAwait(true);
                })
                {
                    Glyph = "action.stop",
                    Rank = destructive ? CommandRank.Destructive : CommandRank.Normal,
                    Confirm = destructive || level == "halt"
                        ? ctx =>
                        {
                            string? target = targetResolver(ctx);
                            string scope = string.IsNullOrEmpty(targetKind) ? "all workers" : $"{targetKind} {target}";
                            string msg = destructive
                                ? $"Forcibly terminate {scope}? Any ticket in flight is abandoned mid-pass."
                                : $"Halt {scope} immediately before the current pass completes?";
                            return BuildStopConfirmDialog($"{idPrefix}.{level}.confirm", $"Confirm stop ({level})", msg, level, destructive);
                        }
                        : null,
                    Description = $"Write {Data.PqStopGrammar.FormatStopFileName(targetKind, "target")} with level '{level}'."
                };
            }
            return items;
        }

        public static KitCommand CreateOpenSpecCommand<TRow>(
            string id,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleController console,
            Func<TRow, (string Repo, string Ticket)> selector,
            ITicketWorkbenchOpener? workbenchOpener = null)
        {
            return new KitCommand(id, "Open ticket", ctx =>
            {
                if (ctx.SelectedRows.Count == 0 || ctx.SelectedRows[0] is not TRow row)
                {
                    return Task.CompletedTask;
                }
                (string repo, string ticket) = selector(row);
                if (string.IsNullOrWhiteSpace(repo) || string.IsNullOrWhiteSpace(ticket))
                {
                    console.Append("This row names no ticket - nothing to open.", CommandLogTone.Info);
                    return Task.CompletedTask;
                }
                string? path = coordinator.DataService.FindTicketSpecPath(repo, ticket);
                if (workbenchOpener != null)
                {
                    if (!workbenchOpener.OpenTicket(repo, ticket, path))
                    {
                        console.Append($"Could not open {repo}:{ticket} in Ticket Workbench.", CommandLogTone.Warning);
                    }
                    return Task.CompletedTask;
                }
                if (string.IsNullOrEmpty(path))
                {
                    console.Append($"No spec file found for {repo}:{ticket}.", CommandLogTone.Warning);
                    return Task.CompletedTask;
                }
                PqShellLauncher.OpenFile(path, console);
                return Task.CompletedTask;
            })
            {
                Glyph = "action.open",
                Place = CommandPlace.RowMenu,
                NeedsSelection = true,
                SingleSelection = true,
                Description = "Open the ticket inside the Ticket Workbench."
            };
        }

        public static KitCommand CreateOpenExternalEditorCommand<TRow>(
            string id,
            DashboardActionCoordinator coordinator,
            CommandLogConsoleController console,
            Func<TRow, (string Repo, string Ticket)> selector)
        {
            return new KitCommand(id, "Open in external editor", ctx =>
            {
                if (ctx.SelectedRows.Count == 0 || ctx.SelectedRows[0] is not TRow row)
                {
                    return Task.CompletedTask;
                }
                (string repo, string ticket) = selector(row);
                if (string.IsNullOrWhiteSpace(repo) || string.IsNullOrWhiteSpace(ticket))
                {
                    console.Append("This row names no ticket - nothing to open.", CommandLogTone.Info);
                    return Task.CompletedTask;
                }
                string? path = coordinator.DataService.FindTicketSpecPath(repo, ticket);
                if (string.IsNullOrEmpty(path))
                {
                    console.Append($"No spec file found for {repo}:{ticket}.", CommandLogTone.Warning);
                    return Task.CompletedTask;
                }
                PqShellLauncher.OpenFile(path, console);
                return Task.CompletedTask;
            })
            {
                Glyph = "nav.open-external",
                Place = CommandPlace.RowMenu,
                NeedsSelection = true,
                SingleSelection = true,
                Description = "Open the raw specification file in the default external editor."
            };
        }
    }
}
