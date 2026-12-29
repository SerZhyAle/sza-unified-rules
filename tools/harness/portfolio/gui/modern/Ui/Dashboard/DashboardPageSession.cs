#nullable enable
using System;
using System.Threading;
using System.Threading.Tasks;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui.Dashboard
{
    /// <summary>
    /// The page's own session, except that a table command asking for a refresh refreshes the whole
    /// Dashboard: a hold set in one table shows at once in the others.
    /// </summary>
    internal sealed class DashboardPageSession : IPageSession
    {
        private readonly IPageSession _inner;
        private readonly Func<Task> _refresh;

        public DashboardPageSession(IPageSession inner, Func<Task> refresh)
        {
            _inner = inner ?? throw new ArgumentNullException(nameof(inner));
            _refresh = refresh ?? throw new ArgumentNullException(nameof(refresh));
        }

        public IntPtr OwnerHandle => _inner.OwnerHandle;
        public CancellationToken Cancel => _inner.Cancel;

        public Task RefreshAsync() => _refresh();
        public void Notify(string text, Tone tone) => _inner.Notify(text, tone);
        public void Navigate(string pageId, string? anchor) => _inner.Navigate(pageId, anchor);
        public void OpenWindow(string windowId, string? pageId) => _inner.OpenWindow(windowId, pageId);
        public Task<DialogOutcome> ShowAsync(DialogSpec dialog) => _inner.ShowAsync(dialog);
        public Task<DialogOutcome> RunAsync(ProgressDialog dialog) => _inner.RunAsync(dialog);
        public void CloseWindow(object? result) => _inner.CloseWindow(result);
        public Task RunInStatusAsync(string text, Func<IProgressSink, CancellationToken, Task> work) => _inner.RunInStatusAsync(text, work);
        public void SetTitleDetail(string? detail) => _inner.SetTitleDetail(detail);
        public void SetStatus(string? text, Tone tone) => _inner.SetStatus(text, tone);
    }
}
