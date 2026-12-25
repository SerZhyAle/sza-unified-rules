#nullable enable
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using PQShell.Modern.Workbench;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Ticket attachment gallery: a wrapping thumbnail strip with an inline image lightbox
    /// (<see cref="ImagePreviewHost"/>: Fit, 100%, zoom, pan, metadata), a compact audio bar, drag-and-drop and
    /// clipboard intake. Colors and sizes come only from <c>Sza.UiKit</c> palette roles and metrics; intake
    /// copies files byte for byte and refuses an archived ticket.
    /// </summary>
    public sealed class TicketAttachmentGalleryControl : IRichSurfaceHost, IDisposable
    {
        private const string SurfaceKey = "ticket-attachments";
        private static readonly TimeSpan SeekStep = TimeSpan.FromSeconds(5);

        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly TicketAttachmentIntakeService _intake;
        private readonly TicketAudioPlayerController _audio;
        private readonly DispatcherTimer _timer;
        private readonly Dictionary<string, BitmapSource?> _thumbnails = new Dictionary<string, BitmapSource?>(StringComparer.OrdinalIgnoreCase);
        private RichSurfaceThemeTokenMap _tokens;
        private RichSurfaceMetricsSnapshot _metrics;
        private TicketWorkbenchDocument? _document;
        private IReadOnlyList<TicketAttachmentItem> _items = Array.Empty<TicketAttachmentItem>();
        private int _selected = -1;
        private string _banner = string.Empty;
        private bool _bannerIsError;
        private GalleryElement? _element;
        private Grid? _root;
        private FrameworkElement? _galleryShell;
        private FrameworkElement? _lightboxShell;
        private ImagePreviewHost? _lightbox;
        private bool _disposed;

        public TicketAttachmentGalleryControl(
            PqKitHost host,
            IAudioPlaybackBackend? audioBackend = null,
            TicketAttachmentIntakeService? intake = null)
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = new RichSurfacePaletteResolver(_host);
            _tokens = _resolver.BuildTokenMap();
            _metrics = _resolver.BuildMetricsSnapshot();
            _intake = intake ?? new TicketAttachmentIntakeService();
            _audio = new TicketAudioPlayerController(audioBackend ?? new WpfMediaPlayerAudioBackend(), LaunchDefaultPlayer);
            _audio.StateChanged += OnAudioStateChanged;
            _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
            _timer.Tick += (_, _) => _audio.Tick();
        }

        /// <summary>Raised after a successful intake so the editor can offer <see cref="TicketAttachmentIntakeService.AppendAttachmentLinks"/>.</summary>
        public event EventHandler<TicketAttachmentIntakeResult>? AttachmentsImported;

        public string SurfaceId => SurfaceKey;
        public RichSurfaceKind Kind => RichSurfaceKind.ImagePreview;
        public RichSurfaceAccessibility Accessibility { get; } = new RichSurfaceAccessibility
        {
            AccessibleName = "Ticket attachments",
            AutomationId = "pq.workbench.attachments",
            HelpTopicKey = "workbench.attachments",
            KeyboardHint = "Arrow keys select, Enter opens, Control V pastes, Space plays or pauses audio."
        };
        public RichSurfaceThemeTokenMap ThemeTokens => _tokens;
        public RichSurfaceMetricsSnapshot Metrics => _metrics;
        public bool SupportsSearch => false;

        public TicketAudioPlayerController Audio => _audio;
        public IReadOnlyList<TicketAttachmentItem> Items => _items;
        public TicketAttachmentItem? SelectedItem => _selected >= 0 && _selected < _items.Count ? _items[_selected] : null;
        public string Banner => _banner;
        public bool IsLightboxOpen => _lightboxShell != null && _lightboxShell.Visibility == Visibility.Visible;

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _tokens = tokens ?? _tokens;
        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _metrics = metrics ?? _metrics;

        public string GetAccessibleSummary()
        {
            int missing = _items.Count(i => i.Kind == TicketAttachmentKind.Missing);
            string text = _items.Count + " attachment(s)";
            return missing > 0 ? text + ", " + missing + " missing" : text;
        }

        public void SetDocument(TicketWorkbenchDocument? document)
        {
            _document = document;
            _banner = string.Empty;
            _audio.Load(null);
            CloseLightbox();
            Refresh();
        }

        public void Refresh()
        {
            _items = _document == null ? Array.Empty<TicketAttachmentItem>() : TicketAttachmentService.Discover(_document);
            _thumbnails.Clear();
            if (_selected >= _items.Count) _selected = _items.Count - 1;
            _element?.InvalidateVisual();
        }

        public FrameworkElement CreateElement(IPageSession? session = null)
        {
            _ = session;
            _element = new GalleryElement(_host, _resolver, this);
            _galleryShell = RichSurfaceLayoutHelper.CreateSurfaceShell(
                _host, BuildCommands(), null, _element, Accessibility.AccessibleName, Accessibility.AutomationId);
            _root = new Grid();
            _root.Children.Add(_galleryShell);
            return _root;
        }

        public CustomPage BuildPage()
        {
            return new CustomPage { Create = session => CreateElement(session) };
        }

        /// <summary>Handles a file drop; returns null when no ticket is loaded.</summary>
        public TicketAttachmentIntakeResult? ImportDroppedFiles(IEnumerable<string> paths)
        {
            if (_document == null) return null;
            return ApplyIntake(_intake.ImportFiles(_document, paths));
        }

        /// <summary>Pastes a file-drop list (preferred) or a clipboard image saved as a timestamped PNG.</summary>
        public TicketAttachmentIntakeResult? PasteFromClipboard()
        {
            if (_document == null) return null;
            byte[]? png = null;
            string[]? files = null;
            try
            {
                if (Clipboard.ContainsFileDropList())
                {
                    files = Clipboard.GetFileDropList().Cast<string>().ToArray();
                }
                else if (Clipboard.ContainsImage())
                {
                    BitmapSource? image = Clipboard.GetImage();
                    if (image != null)
                    {
                        var encoder = new PngBitmapEncoder();
                        encoder.Frames.Add(BitmapFrame.Create(image));
                        using var stream = new MemoryStream();
                        encoder.Save(stream);
                        png = stream.ToArray();
                    }
                }
            }
            catch (ExternalException ex)
            {
                SetBanner("The clipboard is busy: " + ex.Message, true);
                return null;
            }
            return ApplyIntake(_intake.ImportClipboard(_document, png, files));
        }

        public void CopySelectedPath()
        {
            TicketAttachmentItem? item = SelectedItem;
            if (item == null) return;
            try
            {
                Clipboard.SetText(item.ResolvedPath);
                SetBanner("Path copied: " + item.ResolvedPath, false);
            }
            catch (ExternalException ex)
            {
                SetBanner("Could not copy the path: " + ex.Message, true);
            }
        }

        public void SelectIndex(int index)
        {
            if (_items.Count == 0)
            {
                _selected = -1;
                return;
            }
            _selected = Math.Max(0, Math.Min(_items.Count - 1, index));
            _element?.InvalidateVisual();
        }

        /// <summary>Opens the selected item: image -> lightbox, audio -> audio bar, missing -> honest banner.</summary>
        public void ActivateSelected()
        {
            TicketAttachmentItem? item = SelectedItem;
            if (item == null) return;
            switch (item.Kind)
            {
                case TicketAttachmentKind.Image:
                    OpenLightbox(item);
                    break;
                case TicketAttachmentKind.Audio:
                    _audio.Load(item.ResolvedPath);
                    SetBanner(string.Empty, false);
                    break;
                case TicketAttachmentKind.Missing:
                    SetBanner("Missing file: " + item.ResolvedPath + " (use Copy path).", true);
                    break;
                default:
                    SetBanner(item.DisplayName + " - " + item.SizeDisplay + " - " + item.ResolvedPath, false);
                    break;
            }
            _element?.InvalidateVisual();
        }

        public void OpenLightbox(TicketAttachmentItem item)
        {
            if (_root == null || _galleryShell == null) return;
            try
            {
                CloseLightbox();
                _lightbox = new ImagePreviewHost(_host, SurfaceKey + "-lightbox", item.DisplayName);
                _lightbox.LoadFile(item.ResolvedPath);
                var back = new KitCommand("att.lightbox-close", "Back to gallery", _ =>
                {
                    CloseLightbox();
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar };
                _lightboxShell = RichSurfaceLayoutHelper.CreateSurfaceShell(
                    _host, new[] { back }, null, _lightbox.CreateElement(), "Attachment preview", Accessibility.AutomationId + ".lightbox");
                _root.Children.Add(_lightboxShell);
                _galleryShell.Visibility = Visibility.Collapsed;
            }
            catch (Exception ex) when (ex is IOException || ex is NotSupportedException || ex is InvalidOperationException || ex is UnauthorizedAccessException || ex is FileFormatException)
            {
                CloseLightbox();
                SetBanner("Could not open the image: " + ex.Message, true);
            }
        }

        public void CloseLightbox()
        {
            if (_lightboxShell != null && _root != null) _root.Children.Remove(_lightboxShell);
            _lightboxShell = null;
            _lightbox?.Dispose();
            _lightbox = null;
            if (_galleryShell != null) _galleryShell.Visibility = Visibility.Visible;
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _timer.Stop();
            _audio.StateChanged -= OnAudioStateChanged;
            CloseLightbox();
            _audio.Dispose();
            _resolver.Dispose();
        }

        internal BitmapSource? GetThumbnail(TicketAttachmentItem item, int decodeWidth)
        {
            if (_thumbnails.TryGetValue(item.ResolvedPath, out BitmapSource? cached)) return cached;
            BitmapSource? loaded = null;
            try
            {
                using var fs = new FileStream(item.ResolvedPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.DecodePixelWidth = Math.Max(16, decodeWidth);
                bmp.StreamSource = fs;
                bmp.EndInit();
                bmp.Freeze();
                loaded = bmp;
            }
            catch (Exception ex) when (ex is IOException || ex is NotSupportedException || ex is InvalidOperationException || ex is UnauthorizedAccessException || ex is FileFormatException)
            {
                loaded = null;
            }
            _thumbnails[item.ResolvedPath] = loaded;
            return loaded;
        }

        internal int SelectedIndex => _selected;
        internal string AudioLine
        {
            get
            {
                if (_audio.CurrentPath.Length == 0) return string.Empty;
                string name = Path.GetFileName(_audio.CurrentPath);
                return name + "  " + _audio.State + "  " + _audio.ElapsedDisplay + " / " + _audio.TotalDisplay;
            }
        }
        internal string StatusLine
        {
            get
            {
                if (_banner.Length > 0) return _banner;
                return _audio.Notice;
            }
        }
        internal bool StatusIsError => _bannerIsError || _audio.State == TicketAudioPlaybackState.Fallback;
        internal bool IsReadOnly => _document != null && _document.Metadata.IsReadOnly;
        internal string ReadOnlyReason => _document?.Metadata.ReadOnlyReason ?? string.Empty;
        internal bool HasDocument => _document != null;

        private TicketAttachmentIntakeResult ApplyIntake(TicketAttachmentIntakeResult result)
        {
            string message = result.Message;
            TicketAttachmentIntakeItemResult? failure = result.Items.FirstOrDefault(i => !i.Success);
            if (failure != null) message += " " + failure.Message;
            SetBanner(message, !result.Success);
            if (result.Success)
            {
                Refresh();
                string? first = result.Items.FirstOrDefault(i => i.Success)?.DestinationPath;
                if (first != null)
                {
                    int index = _items.ToList().FindIndex(i => string.Equals(i.ResolvedPath, first, StringComparison.OrdinalIgnoreCase));
                    if (index >= 0) SelectIndex(index);
                }
                AttachmentsImported?.Invoke(this, result);
            }
            return result;
        }

        private void SetBanner(string text, bool isError)
        {
            _banner = text;
            _bannerIsError = isError;
            _element?.InvalidateVisual();
        }

        private void OnAudioStateChanged(object? sender, EventArgs e)
        {
            if (_audio.State == TicketAudioPlaybackState.Playing) _timer.Start(); else _timer.Stop();
            _element?.InvalidateVisual();
        }

        private static bool LaunchDefaultPlayer(string path)
        {
            using Process? process = Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
            return process != null || File.Exists(path);
        }

        private KitCommand[] BuildCommands()
        {
            return new[]
            {
                new KitCommand("att.paste", "Paste", _ =>
                {
                    PasteFromClipboard();
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("att.copy-path", "Copy path", _ =>
                {
                    CopySelectedPath();
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("att.audio-play", "Play / Pause", _ =>
                {
                    _audio.TogglePlayPause();
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("att.audio-stop", "Stop", _ =>
                {
                    _audio.Stop();
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("att.audio-back", "Back 5 s", _ =>
                {
                    _audio.SeekRelative(-SeekStep);
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("att.audio-forward", "Forward 5 s", _ =>
                {
                    _audio.SeekRelative(SeekStep);
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar },
                new KitCommand("att.audio-external", "Open in default player", _ =>
                {
                    if (!_audio.OpenInDefaultPlayer()) SetBanner("The default player could not be opened.", true);
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar }
            };
        }

        private sealed class GalleryElement : RichSurfaceElementBase
        {
            private readonly TicketAttachmentGalleryControl _owner;
            private double _scroll;

            public GalleryElement(PqKitHost host, RichSurfacePaletteResolver resolver, TicketAttachmentGalleryControl owner)
                : base(host, resolver, owner)
            {
                _owner = owner;
                AllowDrop = true;
                MouseLeftButtonDown += (_, e) =>
                {
                    Focus();
                    int index = HitTest(e.GetPosition(this));
                    if (index >= 0)
                    {
                        _owner.SelectIndex(index);
                        _owner.ActivateSelected();
                    }
                };
                MouseWheel += (_, e) =>
                {
                    _scroll = Math.Max(0, _scroll - Math.Sign(e.Delta) * CellHeight());
                    InvalidateVisual();
                    e.Handled = true;
                };
                KeyDown += OnElementKeyDown;
            }

            private RichSurfaceMetricsSnapshot M => _owner._metrics;

            private double CellWidth() => Math.Max(84, M.ControlHeight * 3.6);
            private double ThumbHeight() => CellWidth() * 0.7;
            private double CellHeight() => ThumbHeight() + M.LineHeight * 2 + M.Gap;
            private double BandHeight() => (M.LineHeight + 6) * 2;

            private int Columns() => Math.Max(1, (int)Math.Floor((ActualWidth - M.Gutter) / (CellWidth() + M.Gap)));

            private Rect CellRect(int index)
            {
                int cols = Columns();
                int row = index / cols;
                int col = index % cols;
                return new Rect(
                    M.Gutter + col * (CellWidth() + M.Gap),
                    M.Gutter + row * CellHeight() - _scroll,
                    CellWidth(),
                    CellHeight() - M.Gap);
            }

            private int HitTest(Point point)
            {
                for (int i = 0; i < _owner._items.Count; i++)
                {
                    if (CellRect(i).Contains(point)) return i;
                }
                return -1;
            }

            private void OnElementKeyDown(object sender, KeyEventArgs e)
            {
                bool ctrl = (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control;
                if (ctrl && e.Key == Key.V)
                {
                    _owner.PasteFromClipboard();
                    e.Handled = true;
                    return;
                }
                int cols = Columns();
                int current = Math.Max(0, _owner._selected);
                switch (e.Key)
                {
                    case Key.Left: _owner.SelectIndex(current - 1); break;
                    case Key.Right: _owner.SelectIndex(current + 1); break;
                    case Key.Up: _owner.SelectIndex(current - cols); break;
                    case Key.Down: _owner.SelectIndex(current + cols); break;
                    case Key.Enter: _owner.ActivateSelected(); break;
                    case Key.Space: _owner._audio.TogglePlayPause(); break;
                    default: return;
                }
                e.Handled = true;
                InvalidateVisual();
            }

            protected override void OnDragOver(DragEventArgs e)
            {
                e.Effects = _owner.HasDocument && !_owner.IsReadOnly && e.Data.GetDataPresent(DataFormats.FileDrop)
                    ? DragDropEffects.Copy
                    : DragDropEffects.None;
                e.Handled = true;
            }

            protected override void OnDrop(DragEventArgs e)
            {
                if (e.Data.GetData(DataFormats.FileDrop) is string[] files)
                {
                    _owner.ImportDroppedFiles(files);
                }
                e.Handled = true;
            }

            protected override void OnRender(DrawingContext dc)
            {
                double width = ActualWidth;
                double height = ActualHeight;
                if (width <= 2 || height <= 2) return;

                RichSurfaceMetricsSnapshot m = M;
                Brush? sunken = Resolver.ResolveBrush(this, "SurfaceSunken");
                Brush? raised = Resolver.ResolveBrush(this, "SurfaceRaised");
                Brush? selectedFill = Resolver.ResolveBrush(this, "SurfaceSelected");
                Brush? band = Resolver.ResolveBrush(this, "Band");
                Brush? textPrimary = Resolver.ResolveBrush(this, "TextPrimary");
                Brush? textMuted = Resolver.ResolveBrush(this, "TextMuted");
                Brush? dangerInk = Resolver.ResolveBrush(this, "DangerInk");
                Brush? warningInk = Resolver.ResolveBrush(this, "WarningInk");
                Pen? hairline = Resolver.CreatePen(this, "Hairline", m.BorderThickness);
                Pen? dangerFrame = Resolver.CreatePen(this, "DangerFrame", m.BorderThickness);
                Pen? accentRing = Resolver.CreatePen(this, "AccentRing", 1.5);

                dc.DrawRectangle(sunken, null, new Rect(0, 0, width, height));

                double bandH = BandHeight();
                double viewH = Math.Max(10, height - bandH);
                dc.PushClip(new RectangleGeometry(new Rect(0, 0, width, viewH)));

                if (_owner._items.Count == 0)
                {
                    string hint = !_owner.HasDocument
                        ? "No ticket loaded."
                        : _owner.IsReadOnly
                            ? "No attachments. This ticket is read-only: " + _owner.ReadOnlyReason
                            : "No attachments. Drop files here or press Ctrl+V to paste.";
                    dc.DrawText(CreateText(hint, m.TextSize, textMuted), new Point(m.Gutter, m.Gutter));
                }
                else
                {
                    double maxScroll = Math.Max(0, (Math.Ceiling(_owner._items.Count / (double)Columns()) * CellHeight()) + m.Gutter - viewH);
                    _scroll = Math.Min(_scroll, maxScroll);
                    for (int i = 0; i < _owner._items.Count; i++)
                    {
                        Rect cell = CellRect(i);
                        if (cell.Bottom < 0 || cell.Top > viewH) continue;
                        DrawCell(dc, _owner._items[i], cell, i == _owner._selected, raised, selectedFill, textPrimary, textMuted, dangerInk, hairline, dangerFrame, accentRing);
                    }
                }
                dc.Pop();

                dc.DrawRectangle(band, hairline, new Rect(0, viewH, width, bandH));
                double lineH = m.LineHeight + 6;
                string audioLine = _owner.AudioLine;
                if (audioLine.Length > 0)
                {
                    dc.DrawText(Fit(audioLine, m.SmallTextSize, textPrimary, width - 2 * m.Gutter), new Point(m.Gutter, viewH + 3));
                }
                else if (_owner.SelectedItem is TicketAttachmentItem sel)
                {
                    string detail = sel.DisplayName + " - " + sel.Kind + (sel.Exists ? " - " + sel.SizeDisplay : string.Empty);
                    dc.DrawText(Fit(detail, m.SmallTextSize, textPrimary, width - 2 * m.Gutter), new Point(m.Gutter, viewH + 3));
                }
                string status = _owner.StatusLine;
                if (status.Length > 0)
                {
                    Brush? statusBrush = _owner.StatusIsError ? (_owner._audio.State == TicketAudioPlaybackState.Fallback && !_owner._bannerIsError ? warningInk : dangerInk) : textMuted;
                    dc.DrawText(Fit(status, m.SmallTextSize, statusBrush, width - 2 * m.Gutter), new Point(m.Gutter, viewH + 3 + lineH));
                }
                DrawFocusRing(dc, new Rect(0, 0, width, height));
            }

            private void DrawCell(
                DrawingContext dc, TicketAttachmentItem item, Rect cell, bool selected,
                Brush? raised, Brush? selectedFill, Brush? textPrimary, Brush? textMuted, Brush? dangerInk,
                Pen? hairline, Pen? dangerFrame, Pen? accentRing)
            {
                RichSurfaceMetricsSnapshot m = M;
                dc.DrawRectangle(selected ? selectedFill : raised, item.Kind == TicketAttachmentKind.Missing ? dangerFrame : hairline, cell);
                var thumbRect = new Rect(cell.X + 2, cell.Y + 2, cell.Width - 4, ThumbHeight() - 2);
                BitmapSource? thumb = item.Kind == TicketAttachmentKind.Image
                    ? _owner.GetThumbnail(item, (int)(CellWidth() * 2))
                    : null;
                if (thumb != null)
                {
                    double scale = Math.Min(thumbRect.Width / thumb.PixelWidth, thumbRect.Height / thumb.PixelHeight);
                    double w = thumb.PixelWidth * scale;
                    double h = thumb.PixelHeight * scale;
                    dc.DrawImage(thumb, new Rect(thumbRect.X + (thumbRect.Width - w) / 2, thumbRect.Y + (thumbRect.Height - h) / 2, w, h));
                }
                else
                {
                    string label = item.Kind == TicketAttachmentKind.Missing ? "MISSING" : item.Kind.ToString().ToUpperInvariant();
                    FormattedText ft = CreateText(label, m.SmallTextSize, item.Kind == TicketAttachmentKind.Missing ? dangerInk : textMuted);
                    dc.DrawText(ft, new Point(thumbRect.X + Math.Max(0, (thumbRect.Width - ft.Width) / 2), thumbRect.Y + Math.Max(0, (thumbRect.Height - ft.Height) / 2)));
                }
                dc.DrawText(Fit(item.DisplayName, m.SmallTextSize, textPrimary, cell.Width - 6), new Point(cell.X + 3, cell.Y + ThumbHeight() + 1));
                string sub = item.Exists ? item.SizeDisplay : "missing";
                dc.DrawText(Fit(sub, m.SmallTextSize, item.Exists ? textMuted : dangerInk, cell.Width - 6), new Point(cell.X + 3, cell.Y + ThumbHeight() + 1 + m.LineHeight));
                if (selected && accentRing != null) dc.DrawRectangle(null, accentRing, cell);
            }

            private FormattedText Fit(string text, double size, Brush? brush, double maxWidth)
            {
                FormattedText ft = CreateText(text, size, brush);
                ft.MaxTextWidth = Math.Max(8, maxWidth);
                ft.MaxLineCount = 1;
                ft.Trimming = TextTrimming.CharacterEllipsis;
                return ft;
            }
        }
    }
}
