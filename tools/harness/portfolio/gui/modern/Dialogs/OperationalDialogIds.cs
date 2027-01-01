#nullable enable
using System;
using System.Collections.Generic;

namespace PQShell.Modern.Dialogs
{
    /// <summary>
    /// Canonical identifiers, placement keys, and help topic keys for all secondary operational
    /// PQShell windows and dialogs.
    /// </summary>
    public static class OperationalDialogIds
    {
        public const string ProviderLimits = "pqshell-dialog-limits";
        public const string Providers = "pqshell-dialog-providers";
        public const string ProviderRoutes = "pqshell-dialog-routes";
        public const string NewSpec = "pqshell-dialog-new-spec";
        public const string RegisterProject = "pqshell-dialog-register";
        public const string Doctor = "pqshell-dialog-doctor";
        public const string DailyReport = "pqshell-dialog-report-daily";
        public const string OpenProblems = "pqshell-dialog-report-problems";
        public const string DryRunPreview = "pqshell-dialog-report-dryrun";
        public const string About = "pqshell-dialog-about";
        public const string SessionLaunch = "pqshell-dialog-session-launch";

        public const string HelpLimits = "dialog.provider-limits";
        public const string HelpProviders = "dialog.providers";
        public const string HelpRoutes = "dialog.provider-routes";
        public const string HelpNewSpec = "dialog.new-spec";
        public const string HelpRegister = "dialog.register";
        public const string HelpDoctor = "dialog.doctor";
        public const string HelpDailyReport = "dialog.report-daily";
        public const string HelpOpenProblems = "dialog.report-problems";
        public const string HelpDryRunPreview = "dialog.report-dryrun";
        public const string HelpAbout = "dialog.about";
        public const string HelpSessionLaunch = "dialog.session-launch";

        /// <summary>Windows that open on their own. The session launch window always belongs to a ticket or a project and is not listed.</summary>
        public static IReadOnlyList<OperationalDialogDescriptor> CreateAllDescriptors()
        {
            return new[]
            {
                new OperationalDialogDescriptor
                {
                    WindowId = ProviderLimits,
                    Title = "Subscriptions & Limits",
                    PlacementKey = ProviderLimits,
                    HelpTopicKey = HelpLimits,
                    DefaultWidth = 980,
                    DefaultHeight = 620,
                    MinWidth = 720,
                    MinHeight = 440,
                    IsModeless = true,
                    UsesKitDialogs = false
                },
                new OperationalDialogDescriptor
                {
                    WindowId = Providers,
                    Title = "Model Providers",
                    PlacementKey = Providers,
                    HelpTopicKey = HelpProviders,
                    DefaultWidth = 720,
                    DefaultHeight = 520,
                    MinWidth = 560,
                    MinHeight = 440,
                    IsModeless = true,
                    UsesKitDialogs = false
                },
                new OperationalDialogDescriptor
                {
                    WindowId = ProviderRoutes,
                    Title = "Grade Routes",
                    PlacementKey = ProviderRoutes,
                    HelpTopicKey = HelpRoutes,
                    DefaultWidth = 820,
                    DefaultHeight = 700,
                    MinWidth = 640,
                    MinHeight = 540,
                    IsModeless = true,
                    UsesKitDialogs = true
                },
                new OperationalDialogDescriptor
                {
                    WindowId = NewSpec,
                    Title = "New Specification",
                    PlacementKey = NewSpec,
                    HelpTopicKey = HelpNewSpec,
                    DefaultWidth = 800,
                    DefaultHeight = 720,
                    MinWidth = 620,
                    MinHeight = 560,
                    IsModeless = true,
                    UsesKitDialogs = true
                },
                new OperationalDialogDescriptor
                {
                    WindowId = RegisterProject,
                    Title = "Register Project",
                    PlacementKey = RegisterProject,
                    HelpTopicKey = HelpRegister,
                    DefaultWidth = 640,
                    DefaultHeight = 490,
                    MinWidth = 500,
                    MinHeight = 430,
                    IsModeless = true,
                    UsesKitDialogs = true
                },
                new OperationalDialogDescriptor
                {
                    WindowId = Doctor,
                    Title = "PQ Doctor - Health Check",
                    PlacementKey = Doctor,
                    HelpTopicKey = HelpDoctor,
                    DefaultWidth = 780,
                    DefaultHeight = 560,
                    MinWidth = 650,
                    MinHeight = 450,
                    IsModeless = true,
                    UsesKitDialogs = true
                },
                new OperationalDialogDescriptor
                {
                    WindowId = DailyReport,
                    Title = "Daily Activity Report (Last 24 Hours)",
                    PlacementKey = DailyReport,
                    HelpTopicKey = HelpDailyReport,
                    DefaultWidth = 860,
                    DefaultHeight = 620,
                    MinWidth = 680,
                    MinHeight = 460,
                    IsModeless = true,
                    UsesKitDialogs = true
                },
                new OperationalDialogDescriptor
                {
                    WindowId = OpenProblems,
                    Title = "Open Problems (Last 7 Days)",
                    PlacementKey = OpenProblems,
                    HelpTopicKey = HelpOpenProblems,
                    DefaultWidth = 860,
                    DefaultHeight = 620,
                    MinWidth = 680,
                    MinHeight = 460,
                    IsModeless = true,
                    UsesKitDialogs = true
                },
                new OperationalDialogDescriptor
                {
                    WindowId = DryRunPreview,
                    Title = "Execution Plan Preview",
                    PlacementKey = DryRunPreview,
                    HelpTopicKey = HelpDryRunPreview,
                    DefaultWidth = 860,
                    DefaultHeight = 620,
                    MinWidth = 680,
                    MinHeight = 460,
                    IsModeless = true,
                    UsesKitDialogs = true
                },
                new OperationalDialogDescriptor
                {
                    WindowId = About,
                    Title = "About PQ Control Panel",
                    PlacementKey = About,
                    HelpTopicKey = HelpAbout,
                    DefaultWidth = 480,
                    DefaultHeight = 320,
                    MinWidth = 380,
                    MinHeight = 260,
                    IsModeless = false,
                    UsesKitDialogs = true
                }
            };
        }

        /// <summary>
        /// Clamps a window rectangle to stay resizable and completely visible inside the given
        /// monitor working area across DPI scales and monitor layouts.
        /// </summary>
        public static WindowBoundsRect ClampWindowBounds(
            int left,
            int top,
            int width,
            int height,
            int minWidth,
            int minHeight,
            int workLeft,
            int workTop,
            int workWidth,
            int workHeight)
        {
            int safeWorkW = Math.Max(1, workWidth);
            int safeWorkH = Math.Max(1, workHeight);
            int effectiveMinW = Math.Min(Math.Max(1, minWidth), safeWorkW);
            int effectiveMinH = Math.Min(Math.Max(1, minHeight), safeWorkH);

            int clampedW = Math.Clamp(width, effectiveMinW, safeWorkW);
            int clampedH = Math.Clamp(height, effectiveMinH, safeWorkH);

            int maxLeft = workLeft + safeWorkW - clampedW;
            int maxTop = workTop + safeWorkH - clampedH;

            int clampedLeft = Math.Clamp(left, workLeft, Math.Max(workLeft, maxLeft));
            int clampedTop = Math.Clamp(top, workTop, Math.Max(workTop, maxTop));

            return new WindowBoundsRect(clampedLeft, clampedTop, clampedW, clampedH);
        }
    }

    public sealed class OperationalDialogDescriptor
    {
        public string WindowId { get; set; } = string.Empty;
        public string Title { get; set; } = string.Empty;
        public string PlacementKey { get; set; } = string.Empty;
        public string HelpTopicKey { get; set; } = string.Empty;
        public int DefaultWidth { get; set; }
        public int DefaultHeight { get; set; }
        public int MinWidth { get; set; }
        public int MinHeight { get; set; }
        public bool IsModeless { get; set; }
        public bool UsesKitDialogs { get; set; }
    }

    public readonly struct WindowBoundsRect
    {
        public int Left { get; }
        public int Top { get; }
        public int Width { get; }
        public int Height { get; }

        public WindowBoundsRect(int left, int top, int width, int height)
        {
            Left = left;
            Top = top;
            Width = width;
            Height = height;
        }
    }
}
