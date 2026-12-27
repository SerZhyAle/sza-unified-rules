using System.Globalization;
using Sza.UiKit.Host;

namespace PQShell.Modern.Host
{
    /// <summary>
    /// English chrome strings for <see cref="Sza.UiKit"/> inside PQShell.Modern.
    /// House text style uses two-dot ellipses (<c>..</c>) in UI prose.
    /// </summary>
    public sealed class PqKitStrings : IKitStrings, IKitRailStrings, IKitDetailsStrings
    {
        public string Search => "Search";
        public string Help => "Help";
        public string More => "More";
        public string Loading => "Loading..";
        public string Close => "Close";
        public string Cancel => "Cancel";
        public string Ok => "OK";
        public string Apply => "Apply";
        public string Retry => "Retry";
        public string Reset => "Reset";
        public string ExpandAll => "Expand all";
        public string CollapseAll => "Collapse all";
        public string Browse => "Browse..";
        public string Copy => "Copy";
        public string Columns => "Columns..";
        public string NothingFound => "Nothing found";
        public string OpensWindow => "Opens a window";
        public string Pending => "Not applied";
        public string CommandFailed => PqTraceLogListener.FormatCommandFailedMessage();
        public string PageHelpTip => "Page help (F1)";
        public string SearchPrompt => "Search (Ctrl+F)";
        public string ClearSearch => "Clear search";
        public string NavigationName => "Sections";
        public string OptionalStep => "optional";
        public string ChangeShortcut => "Change..";
        public string PressChord => "Press key combination..";
        public string SecretSet => "set";
        public string Clear => "Clear";
        public string OpenInExplorer => "Open folder";
        public string PathNotFound => "Path not found";
        public string ValueNotUnderstood => "Value not understood";
        public string RevertDraft => "Discard changes";
        public string StateOff => "Off";
        public string StateBroken => "Error";
        public string StateRestricted => "Restricted";
        public string Refresh => "Refresh";
        public string Filter => "Filter";
        public string NothingSelected => "Select an item to view its details.";
        public string LoadFailed => "Could not load the list.";
        public string DetailsPane => "Details";
        public string ViewDetails => "Table";
        public string ViewCompact => "List";
        public string ViewTiles => "Tiles";
        public string Save => "Save";
        public string Back => "Back";
        public string Next => "Next";
        public string Finish => "Finish";
        public string Skip => "Skip";
        public string SaveToFile => "Save to file..";
        public string Checking => "Checking..";
        public string SecretRepeat => "Repeat value";
        public string SecretMismatch => "Values do not match.";
        public string Copied => "Copied";

        public string RailResizeName => "Resize navigation rail";
        public string DetailsResizeName => "Resize details pane";

        public string OpensWindowTip(string windowTitle) =>
            string.Format(CultureInfo.InvariantCulture, "Opens window \"{0}\"", windowTitle);

        public string SelectedCount(int selected, int total) =>
            string.Format(CultureInfo.InvariantCulture, "Selected {0} of {1}", selected, total);

        public string SelectedItems(int count) =>
            string.Format(CultureInfo.InvariantCulture, "Selected items: {0}", count);

        public string StepOf(int index, int count) =>
            string.Format(CultureInfo.InvariantCulture, "Step {0} of {1}", index, count);

        public string SecretTooShort(int minLength) =>
            string.Format(CultureInfo.InvariantCulture, "Minimum length: {0}.", minLength);

        public string ExpiresIn(string remaining) =>
            string.Format(CultureInfo.InvariantCulture, "Valid for {0}", remaining);
    }
}
