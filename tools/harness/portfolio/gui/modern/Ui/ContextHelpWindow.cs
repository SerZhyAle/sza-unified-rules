#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Threading.Tasks;
using PQShell.Modern.Help;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using Sza.UiKit.Model;
using Sza.UiKit.Shell;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Singleton modeless context help window hosting <see cref="MarkdownViewerHost"/> with
    /// in-place <c>help:</c> cross-link navigation, anchor scrolling, Back/All topics commands,
    /// and automatic offline HTML browser fallback.
    /// </summary>
    public sealed class ContextHelpWindow : IDisposable
    {
        public const string HelpWindowId = "pqshell-help";
        private const string HelpLinkPrefix = "help:";

        private readonly PqKitHost _host;
        private readonly PqContextHelpCatalog _catalog;
        private readonly MarkdownViewerHost _viewer;
        private readonly string _fallbackDirectory;
        private readonly Stack<(string TopicId, string Anchor)> _history =
            new Stack<(string TopicId, string Anchor)>();

        private KitWindow? _window;
        private string _currentTopicId = PqContextHelpCatalog.IndexTopicId;
        private string _currentAnchor = string.Empty;
        private bool _disposed;

        public ContextHelpWindow(
            PqKitHost host,
            PqContextHelpCatalog? catalog = null,
            string? fallbackDirectory = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _catalog = catalog ?? PqContextHelpCatalog.Default;
            _fallbackDirectory = string.IsNullOrWhiteSpace(fallbackDirectory)
                ? GetDefaultOfflineHelpDirectory()
                : fallbackDirectory;

            _viewer = new MarkdownViewerHost(_host, HelpWindowId, "PQShell Help");
            _viewer.LinkActivated += OnViewerLinkActivated;
            LoadCurrentTopicIntoViewer(pushHistory: false);
        }

        public string CurrentTopicId => _currentTopicId;
        public string CurrentAnchor => _currentAnchor;
        public string? LastOpenError { get; private set; }
        public MarkdownViewerHost Viewer => _viewer;
        public KitWindow? Window => _window;

        public static string GetDefaultOfflineHelpDirectory()
        {
            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (string.IsNullOrWhiteSpace(localAppData))
            {
                localAppData = Path.GetTempPath();
            }
            return Path.Combine(localAppData, "PQShell", "help");
        }

        public static string ResolveProductVersion()
        {
            Assembly asm = typeof(ContextHelpWindow).Assembly;
            AssemblyInformationalVersionAttribute? info = asm.GetCustomAttribute<AssemblyInformationalVersionAttribute>();
            if (!string.IsNullOrWhiteSpace(info?.InformationalVersion))
            {
                return info.InformationalVersion;
            }
            return asm.GetName().Version?.ToString() ?? string.Empty;
        }

        public WindowSpec CreateWindowSpec()
        {
            return new WindowSpec(
                HelpWindowId,
                BuildWindowTitle,
                () => NavTree.Single(new PageNode(
                    HelpWindowId,
                    "Help",
                    "app.help")
                {
                    IdentityInk = "pq.shell",
                    Purpose = "Plain-language operator guidance for every PQShell module and window.",
                    HelpId = HelpWindowId,
                    Content = BuildHelpPage
                }))
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                CloseOnEscape = true,
                DefaultWidth = 860,
                DefaultHeight = 640,
                MinWidth = 560,
                MinHeight = 400,
                PlacementKey = HelpWindowId,
                ContextKey = HelpWindowId,
                HelpSurface = HelpWindowId,
                Searchable = false,
                FirstPage = HelpWindowId,
                StatusLine = () => new StatusLine
                {
                    Tone = Tone.Neutral,
                    Text = BuildStatusText()
                }
            };
        }

        public bool TryShowTopic(string surfaceId, string? anchor = null, IntPtr ownerHandle = default)
        {
            PqHelpResolution resolution = _catalog.Resolve(surfaceId, anchor);
            if (!resolution.Found)
            {
                resolution = _catalog.Resolve(PqContextHelpCatalog.IndexTopicId, string.Empty);
            }

            LastOpenError = null;
            try
            {
                NavigateTo(resolution, pushHistory: true);

                if (_window != null)
                {
                    _window.RefreshStatus();
                    _window.Activate();
                    return true;
                }

                if (KitApp.Host == null)
                {
                    var catalog = new KitCatalog("pqshell-help-viewer", new[] { CreateWindowSpec() }, Array.Empty<DialogScene>());
                    KitApp.Ensure(_host, catalog);
                }
                WindowSpec spec = KitApp.Catalog?.Find(HelpWindowId) ?? CreateWindowSpec();
                _window = KitApp.OpenWindow(spec, ownerHandle);
                _window.Closed += (_, _) => _window = null;
                return true;
            }
            catch (Exception ex)
            {
                LastOpenError = $"{ex.GetType().Name}: {ex.Message}";
                return OpenOfflineHtmlFallback(resolution);
            }
        }

        public bool OpenOfflineHtmlFallback(PqHelpResolution resolution)
        {
            try
            {
                PqContextHelpHtmlRenderer.OpenOfflineFallback(
                    resolution,
                    _catalog,
                    _fallbackDirectory,
                    _host.ThemeMode,
                    ResolveProductVersion());
                return true;
            }
            catch
            {
                return false;
            }
        }

        public void CloseWindow()
        {
            if (_window == null)
            {
                return;
            }
            try
            {
                _window.Close();
            }
            catch
            {
                // Ignore already-closing window during shutdown.
            }
            _window = null;
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            _viewer.LinkActivated -= OnViewerLinkActivated;
            CloseWindow();
            _viewer.Dispose();
        }

        private CustomPage BuildHelpPage()
        {
            CustomPage page = _viewer.BuildPage();
            var commands = new List<KitCommand>();
            if (page.Commands != null)
            {
                commands.AddRange(page.Commands);
            }

            commands.Add(new KitCommand("help.back", "Back", _ =>
            {
                NavigateBack();
                return Task.CompletedTask;
            })
            {
                Glyph = "nav.back",
                Place = CommandPlace.Bar,
                DisabledReason = _ => _history.Count == 0 ? "No previous help topic." : string.Empty,
                Description = "Return to the previous help topic."
            });

            commands.Add(new KitCommand("help.index", "All topics", _ =>
            {
                PqHelpResolution index = _catalog.Resolve(PqContextHelpCatalog.IndexTopicId, string.Empty);
                NavigateTo(index, pushHistory: true);
                return Task.CompletedTask;
            })
            {
                Glyph = "app.help",
                Place = CommandPlace.Bar,
                Description = "Open the PQShell Overview & Help Index."
            });

            commands.Add(new KitCommand("help.open-html", "Open offline HTML", ctx =>
            {
                PqHelpResolution res = _catalog.Resolve(_currentTopicId, _currentAnchor);
                if (!OpenOfflineHtmlFallback(res))
                {
                    ctx.Session.Notify("Could not open the offline HTML help page.", Tone.Warning);
                }
                else
                {
                    ctx.Session.Notify("Opened offline HTML help page in your default browser.", Tone.Info);
                }
                return Task.CompletedTask;
            })
            {
                Glyph = "nav.open-external",
                Place = CommandPlace.More,
                Description = "Opens the offline HTML help page in your default browser."
            });

            page.Commands = commands.ToArray();
            return page;
        }

        private void NavigateTo(PqHelpResolution resolution, bool pushHistory)
        {
            if (!resolution.Found)
            {
                return;
            }
            if (pushHistory
                && !string.IsNullOrEmpty(_currentTopicId)
                && (!string.Equals(_currentTopicId, resolution.TopicId, StringComparison.OrdinalIgnoreCase)
                    || !string.Equals(_currentAnchor, resolution.Anchor, StringComparison.OrdinalIgnoreCase)))
            {
                _history.Push((_currentTopicId, _currentAnchor));
            }
            _currentTopicId = resolution.TopicId;
            _currentAnchor = resolution.Anchor;
            LoadCurrentTopicIntoViewer(pushHistory: false);
            _window?.RefreshStatus();
        }

        private void NavigateBack()
        {
            if (_history.Count == 0)
            {
                return;
            }
            (string prevTopic, string prevAnchor) = _history.Pop();
            _currentTopicId = prevTopic;
            _currentAnchor = prevAnchor;
            LoadCurrentTopicIntoViewer(pushHistory: false);
            _window?.RefreshStatus();
        }

        private void LoadCurrentTopicIntoViewer(bool pushHistory)
        {
            _ = pushHistory;
            PqHelpTopic? topic = _catalog.GetTopic(_currentTopicId) ?? _catalog.GetTopic(PqContextHelpCatalog.IndexTopicId);
            if (topic == null)
            {
                return;
            }
            _viewer.LoadMarkdown(topic.RenderMarkdown(_catalog));
            if (!string.IsNullOrWhiteSpace(_currentAnchor))
            {
                _viewer.Controller.ScrollToText(_currentAnchor);
            }
        }

        private void OnViewerLinkActivated(object? sender, MarkdownLinkActivatedEventArgs e)
        {
            string target = e.Link.Target?.Trim() ?? string.Empty;
            if (!target.StartsWith(HelpLinkPrefix, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            string rest = target.Substring(HelpLinkPrefix.Length);
            string topicPart = rest;
            string anchorPart = string.Empty;
            int hashIdx = rest.IndexOf('#');
            if (hashIdx >= 0)
            {
                topicPart = rest.Substring(0, hashIdx);
                anchorPart = rest.Substring(hashIdx + 1);
            }

            PqHelpResolution res = _catalog.Resolve(topicPart, anchorPart);
            if (res.Found)
            {
                NavigateTo(res, pushHistory: true);
            }
        }

        private string BuildWindowTitle()
        {
            PqHelpTopic? topic = _catalog.GetTopic(_currentTopicId);
            return topic == null ? "PQShell Help" : $"PQShell Help - {topic.Title}";
        }

        private string BuildStatusText()
        {
            return $"Topic: {_currentTopicId} | Offline Markdown viewer (Esc closes, F1 returns to index)";
        }
    }
}
