using System;
using System.Collections.Generic;
using Sza.UiKit.Host;

namespace PQShell.Modern.Host
{
    /// <summary>
    /// English chrome strings for <see cref="Sza.UiKit"/> inside PQShell.Modern, delegating
    /// matching strings to <see cref="KitDefaultStrings"/> while retaining PQShell product wording
    /// overrides and the dynamic dated log-path <see cref="CommandFailed"/> message.
    /// House text style uses two-dot ellipses (<c>..</c>) in UI prose.
    /// </summary>
    public sealed class PqKitStrings : IKitStrings, IKitRailStrings, IKitDetailsStrings
    {
        private static readonly IReadOnlyDictionary<string, string> ProductOverrides =
            new Dictionary<string, string>(StringComparer.Ordinal)
            {
                ["OpensWindow"] = "Opens a window",
                ["PageHelpTip"] = "Page help (F1)",
                ["ChangeShortcut"] = "Change..",
                ["PressChord"] = "Press key combination..",
                ["OpenInExplorer"] = "Open folder",
                ["ValueNotUnderstood"] = "Value not understood",
                ["NothingSelected"] = "Select an item to view its details.",
                ["LoadFailed"] = "Could not load the list.",
                ["SecretRepeat"] = "Repeat value",
                ["SecretMismatch"] = "Values do not match.",
                ["RailResizeName"] = "Resize navigation rail",
                ["DetailsResizeName"] = "Resize details pane",
                ["OpensWindowTip"] = "Opens window \"{0}\"",
                ["SelectedItems"] = "Selected items: {0}",
                ["ExpiresIn"] = "Valid for {0}"
            };

        private readonly KitDefaultStrings _defaults = new KitDefaultStrings("en", ProductOverrides);

        public string Search => _defaults.Search;
        public string Help => _defaults.Help;
        public string More => _defaults.More;
        public string Loading => _defaults.Loading;
        public string Close => _defaults.Close;
        public string Cancel => _defaults.Cancel;
        public string Ok => _defaults.Ok;
        public string Apply => _defaults.Apply;
        public string Retry => _defaults.Retry;
        public string Reset => _defaults.Reset;
        public string ExpandAll => _defaults.ExpandAll;
        public string CollapseAll => _defaults.CollapseAll;
        public string Browse => _defaults.Browse;
        public string Copy => _defaults.Copy;
        public string Columns => _defaults.Columns;
        public string NothingFound => _defaults.NothingFound;
        public string OpensWindow => _defaults.OpensWindow;
        public string Pending => _defaults.Pending;
        public string CommandFailed => PqTraceLogListener.FormatCommandFailedMessage();
        public string PageHelpTip => _defaults.PageHelpTip;
        public string SearchPrompt => _defaults.SearchPrompt;
        public string ClearSearch => _defaults.ClearSearch;
        public string NavigationName => _defaults.NavigationName;
        public string OptionalStep => _defaults.OptionalStep;
        public string ChangeShortcut => _defaults.ChangeShortcut;
        public string PressChord => _defaults.PressChord;
        public string SecretSet => _defaults.SecretSet;
        public string Clear => _defaults.Clear;
        public string OpenInExplorer => _defaults.OpenInExplorer;
        public string PathNotFound => _defaults.PathNotFound;
        public string ValueNotUnderstood => _defaults.ValueNotUnderstood;
        public string RevertDraft => _defaults.RevertDraft;
        public string StateOff => _defaults.StateOff;
        public string StateBroken => _defaults.StateBroken;
        public string StateRestricted => _defaults.StateRestricted;
        public string Refresh => _defaults.Refresh;
        public string Filter => _defaults.Filter;
        public string NothingSelected => _defaults.NothingSelected;
        public string LoadFailed => _defaults.LoadFailed;
        public string DetailsPane => _defaults.DetailsPane;
        public string ViewDetails => _defaults.ViewDetails;
        public string ViewCompact => _defaults.ViewCompact;
        public string ViewTiles => _defaults.ViewTiles;
        public string Save => _defaults.Save;
        public string Back => _defaults.Back;
        public string Next => _defaults.Next;
        public string Finish => _defaults.Finish;
        public string Skip => _defaults.Skip;
        public string SaveToFile => _defaults.SaveToFile;
        public string Checking => _defaults.Checking;
        public string SecretRepeat => _defaults.SecretRepeat;
        public string SecretMismatch => _defaults.SecretMismatch;
        public string Copied => _defaults.Copied;

        public string RailResizeName => _defaults.RailResizeName;
        public string DetailsResizeName => _defaults.DetailsResizeName;

        public string OpensWindowTip(string windowTitle) => _defaults.OpensWindowTip(windowTitle);
        public string SelectedCount(int selected, int total) => _defaults.SelectedCount(selected, total);
        public string SelectedItems(int count) => _defaults.SelectedItems(count);
        public string StepOf(int index, int count) => _defaults.StepOf(index, count);
        public string SecretTooShort(int minLength) => _defaults.SecretTooShort(minLength);
        public string ExpiresIn(string remaining) => _defaults.ExpiresIn(remaining);
    }
}
