using System;
using PQShell.Modern.Host;
using Sza.UiKit.Model;

namespace PQShell.Modern.Modules
{
    /// <summary>
    /// Contract for every modular PQShell surface hosted inside the shell navigation rail/tabs
    /// or torn off into its own independent modeless <c>KitWindow</c>.
    /// </summary>
    public interface IPqPanelModule
    {
        string Id { get; }
        string Title { get; }
        string IconId { get; }
        string HelpTopicKey { get; }
        string SectionId { get; }
        string SectionTitle { get; }
        string IdentityInk { get; }
        string Purpose { get; }
        int Order { get; }
        PqModuleHostMode SupportedHostModes { get; }
        bool SupportsTabHost { get; }
        bool SupportsTearOffWindow { get; }
        bool IsViewCreated { get; }

        PageContent GetOrCreateContent(PqModuleHostMode hostMode);
        WindowSpec CreateTearOffWindowSpec(PqKitHost host);
        void ResetView();
    }

    public sealed class DelegatePqPanelModule : IPqPanelModule
    {
        private readonly PqModuleDescriptor _descriptor;
        private readonly Func<PqModuleHostMode, PageContent> _contentFactory;
        private PageContent? _tabContent;
        private PageContent? _tearOffContent;

        public DelegatePqPanelModule(
            PqModuleDescriptor descriptor,
            Func<PqModuleHostMode, PageContent> contentFactory)
        {
            _descriptor = descriptor ?? throw new ArgumentNullException(nameof(descriptor));
            _contentFactory = contentFactory ?? throw new ArgumentNullException(nameof(contentFactory));
            if (string.IsNullOrWhiteSpace(_descriptor.Id))
            {
                throw new ArgumentException("Module descriptor Id is required.", nameof(descriptor));
            }
        }

        public PqModuleDescriptor Descriptor => _descriptor;
        public string Id => _descriptor.Id;
        public string Title => _descriptor.Title;
        public string IconId => _descriptor.IconId;
        public string HelpTopicKey => _descriptor.HelpTopicKey;
        public string SectionId => _descriptor.SectionId;
        public string SectionTitle => _descriptor.SectionTitle;
        public string IdentityInk => _descriptor.IdentityInk;
        public string Purpose => _descriptor.Purpose;
        public int Order => _descriptor.Order;
        public PqModuleHostMode SupportedHostModes => _descriptor.SupportedHostModes;
        public bool SupportsTabHost => _descriptor.SupportsTabHost;
        public bool SupportsTearOffWindow => _descriptor.SupportsTearOffWindow;
        public bool IsViewCreated => _tabContent != null || _tearOffContent != null;

        public PageContent GetOrCreateContent(PqModuleHostMode hostMode)
        {
            if (hostMode == PqModuleHostMode.TearOffWindow)
            {
                if (!SupportsTearOffWindow)
                {
                    throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
                }
                _tearOffContent ??= _contentFactory(PqModuleHostMode.TearOffWindow);
                return _tearOffContent;
            }

            if (!SupportsTabHost)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tab hosting.");
            }
            _tabContent ??= _contentFactory(PqModuleHostMode.Tab);
            return _tabContent;
        }

        public WindowSpec CreateTearOffWindowSpec(PqKitHost host)
        {
            if (host == null)
            {
                throw new ArgumentNullException(nameof(host));
            }
            if (!SupportsTearOffWindow)
            {
                throw new NotSupportedException($"Module '{Id}' does not support tear-off window hosting.");
            }

            string windowId = "pqshell-module-" + Id;
            return new WindowSpec(
                windowId,
                () => $"PQShell - {Title}",
                () => new NavTree
                {
                    Sections = new[]
                    {
                        new NavSection(SectionId, SectionTitle)
                        {
                            Collapsible = false,
                            InitiallyOpen = true,
                            Entries = new NavEntry[]
                            {
                                new PageNode(Id, Title, IconId)
                                {
                                    IdentityInk = IdentityInk,
                                    Purpose = Purpose,
                                    HelpId = HelpTopicKey,
                                    Content = () => GetOrCreateContent(PqModuleHostMode.TearOffWindow)
                                }
                            }
                        }
                    }
                })
            {
                Kind = WindowKind.SinglePage,
                Modal = false,
                DefaultWidth = _descriptor.DefaultTearOffWidth,
                DefaultHeight = _descriptor.DefaultTearOffHeight,
                MinWidth = _descriptor.MinTearOffWidth,
                MinHeight = _descriptor.MinTearOffHeight,
                PlacementKey = "module." + Id,
                ContextKey = "module." + Id,
                HelpSurface = HelpTopicKey,
                Searchable = true,
                FirstPage = Id,
                StatusLine = () => new StatusLine
                {
                    Tone = Tone.Neutral,
                    Text = $"{Title} | Theme: {(host.IsHighContrast ? "High Contrast" : host.ThemeMode)} | Density: {host.DensityMode}"
                }
            };
        }

        public void ResetView()
        {
            _tabContent = null;
            _tearOffContent = null;
        }
    }
}
