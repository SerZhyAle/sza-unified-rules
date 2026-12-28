#nullable enable
// CANONR-1014 (child 4/5 of CANONR-0936): decoupled jump-action contract with safe fallbacks so
// the observatory ships without hard dependencies on unfinished sibling tickets (CANONR-0933,
// CANONR-0941) and hides unwired controls with zero dead buttons. Pure .NET.
using System;

namespace PQShell.Modern.Observatory
{
    public enum ObservatoryJumpActionKind
    {
        OpenTicketWorkbench,
        OpenCodeChangesDiff,
        OpenProjectWorkspace,
        StartWorker,
        StartSinglePass,
        StartDrain,
    }

    public sealed class ObservatoryJumpTarget
    {
        public string Repo { get; init; } = "";
        public string TicketId { get; init; } = "";
        public int Slot { get; init; }
        public string SpecPath { get; init; } = "";

        public string TargetKey
        {
            get
            {
                string repo = (Repo ?? "").Trim();
                string ticket = (TicketId ?? "").Trim();
                if (repo.Length > 0 && ticket.Length > 0) return repo + ":" + ticket;
                if (ticket.Length > 0) return ticket;
                return repo;
            }
        }
    }

    public sealed class ObservatoryJumpResult
    {
        public bool Handled { get; init; }
        public bool UsedFallback { get; init; }
        public string Message { get; init; } = "";

        public static ObservatoryJumpResult Success(string message = "") => new ObservatoryJumpResult
        {
            Handled = true,
            UsedFallback = false,
            Message = message,
        };

        public static ObservatoryJumpResult Fallback(string message) => new ObservatoryJumpResult
        {
            Handled = true,
            UsedFallback = true,
            Message = message,
        };

        public static ObservatoryJumpResult Unavailable(string message) => new ObservatoryJumpResult
        {
            Handled = false,
            UsedFallback = false,
            Message = message,
        };
    }

    public sealed class ObservatoryNavigationHooks
    {
        public static ObservatoryNavigationHooks Empty { get; } = new ObservatoryNavigationHooks();

        public Func<ObservatoryJumpTarget, ObservatoryJumpResult>? OpenTicketWorkbenchHandler { get; init; }
        public Func<ObservatoryJumpTarget, ObservatoryJumpResult>? OpenCodeChangesDiffHandler { get; init; }
        public Func<ObservatoryJumpTarget, ObservatoryJumpResult>? OpenProjectWorkspaceHandler { get; init; }
        public Func<ObservatoryJumpTarget?, ObservatoryJumpResult>? StartWorkerHandler { get; init; }
        public Func<ObservatoryJumpTarget?, ObservatoryJumpResult>? StartSinglePassHandler { get; init; }
        public Func<ObservatoryJumpTarget?, ObservatoryJumpResult>? StartDrainHandler { get; init; }

        public Func<ObservatoryJumpTarget, ObservatoryJumpResult>? FallbackOpenSpecHandler { get; init; }
        public Func<ObservatoryJumpTarget, ObservatoryJumpResult>? FallbackOpenCodeChangesHandler { get; init; }
        public Func<ObservatoryJumpTarget, ObservatoryJumpResult>? FallbackOpenProjectWorkspaceHandler { get; init; }
        public Func<ObservatoryJumpTarget?, ObservatoryJumpResult>? FallbackStartWorkerHandler { get; init; }

        public bool CanOpenTicketWorkbench => OpenTicketWorkbenchHandler != null || FallbackOpenSpecHandler != null;
        public bool CanOpenCodeChangesDiff => OpenCodeChangesDiffHandler != null || FallbackOpenCodeChangesHandler != null;
        public bool CanOpenProjectWorkspace => OpenProjectWorkspaceHandler != null || FallbackOpenProjectWorkspaceHandler != null;
        public bool CanStartWorker => StartWorkerHandler != null || FallbackStartWorkerHandler != null;
        public bool CanStartSinglePass => StartSinglePassHandler != null || FallbackStartWorkerHandler != null;
        public bool CanStartDrain => StartDrainHandler != null || FallbackStartWorkerHandler != null;

        public bool CanInvoke(ObservatoryJumpActionKind kind)
        {
            return kind switch
            {
                ObservatoryJumpActionKind.OpenTicketWorkbench => CanOpenTicketWorkbench,
                ObservatoryJumpActionKind.OpenCodeChangesDiff => CanOpenCodeChangesDiff,
                ObservatoryJumpActionKind.OpenProjectWorkspace => CanOpenProjectWorkspace,
                ObservatoryJumpActionKind.StartWorker => CanStartWorker,
                ObservatoryJumpActionKind.StartSinglePass => CanStartSinglePass,
                ObservatoryJumpActionKind.StartDrain => CanStartDrain,
                _ => false,
            };
        }

        public ObservatoryJumpResult OpenTicketWorkbench(ObservatoryJumpTarget target)
        {
            if (target == null || (string.IsNullOrWhiteSpace(target.TicketId) && string.IsNullOrWhiteSpace(target.Repo)))
            {
                return ObservatoryJumpResult.Unavailable("Ticket target is empty.");
            }
            return InvokeWithFallback(
                target,
                OpenTicketWorkbenchHandler,
                FallbackOpenSpecHandler,
                "Ticket Workbench is not available yet.");
        }

        public ObservatoryJumpResult OpenCodeChangesDiff(ObservatoryJumpTarget target)
        {
            if (target == null || (string.IsNullOrWhiteSpace(target.TicketId) && string.IsNullOrWhiteSpace(target.Repo)))
            {
                return ObservatoryJumpResult.Unavailable("Code diff target is empty.");
            }
            return InvokeWithFallback(
                target,
                OpenCodeChangesDiffHandler,
                FallbackOpenCodeChangesHandler,
                "Code Changes Diff is not available yet.");
        }

        public ObservatoryJumpResult OpenProjectWorkspace(ObservatoryJumpTarget target)
        {
            if (target == null || string.IsNullOrWhiteSpace(target.Repo))
            {
                return ObservatoryJumpResult.Unavailable("Project repository target is empty.");
            }
            return InvokeWithFallback(
                target,
                OpenProjectWorkspaceHandler,
                FallbackOpenProjectWorkspaceHandler,
                "Project Workspace is not available yet.");
        }

        public ObservatoryJumpResult StartWorker(ObservatoryJumpTarget? target = null)
        {
            return StartWithMode(target, StartWorkerHandler, "Start Worker");
        }

        public ObservatoryJumpResult StartSinglePass(ObservatoryJumpTarget? target = null)
        {
            return StartWithMode(target, StartSinglePassHandler, "Start 1 Pass");
        }

        public ObservatoryJumpResult StartDrain(ObservatoryJumpTarget? target = null)
        {
            return StartWithMode(target, StartDrainHandler, "Start Drain");
        }

        private ObservatoryJumpResult StartWithMode(
            ObservatoryJumpTarget? target,
            Func<ObservatoryJumpTarget?, ObservatoryJumpResult>? primary,
            string actionName)
        {
            if (primary != null)
            {
                var result = primary(target);
                if (result != null && result.Handled) return result;
            }
            if (FallbackStartWorkerHandler != null)
            {
                var fallback = FallbackStartWorkerHandler(target);
                if (fallback != null && fallback.Handled)
                {
                    return ObservatoryJumpResult.Fallback(fallback.Message);
                }
                return fallback ?? ObservatoryJumpResult.Unavailable(actionName + " fallback did not handle the request.");
            }
            return ObservatoryJumpResult.Unavailable(actionName + " action is not available yet.");
        }

        private static ObservatoryJumpResult InvokeWithFallback(
            ObservatoryJumpTarget target,
            Func<ObservatoryJumpTarget, ObservatoryJumpResult>? primary,
            Func<ObservatoryJumpTarget, ObservatoryJumpResult>? fallback,
            string unavailableMessage)
        {
            if (primary != null)
            {
                var result = primary(target);
                if (result != null && result.Handled) return result;
            }
            if (fallback != null)
            {
                var fbResult = fallback(target);
                if (fbResult != null && fbResult.Handled)
                {
                    return ObservatoryJumpResult.Fallback(fbResult.Message);
                }
                return fbResult ?? ObservatoryJumpResult.Unavailable(unavailableMessage);
            }
            return ObservatoryJumpResult.Unavailable(unavailableMessage);
        }
    }
}
