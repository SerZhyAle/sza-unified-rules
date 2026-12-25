#nullable enable
using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using PQShell.Modern.Host;
using PQShell.Modern.Surfaces;
using ImageMetadata = PQShell.Modern.Surfaces.ImageMetadata;
using Sza.UiKit.Model;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// Live screenshot and image preview surface host supporting fit, 100%, zoom, pan, and
    /// metadata strip honoring <c>Sza.UiKit</c> <c>KitPalette</c> and <c>KitMetrics</c>.
    /// </summary>
    public sealed class ImagePreviewHost : IRichSurfaceHost, IDisposable
    {
        private readonly PqKitHost _host;
        private readonly RichSurfacePaletteResolver _resolver;
        private readonly ImagePreviewSurfaceController _controller;
        private BitmapSource? _bitmap;
        private ImagePreviewElement? _canvas;
        private bool _disposed;

        public ImagePreviewHost(PqKitHost host, string surfaceId = "image-preview", string title = "Image preview")
        {
            _host = host ?? throw new ArgumentNullException(nameof(host));
            _resolver = new RichSurfacePaletteResolver(_host);
            _controller = new ImagePreviewSurfaceController(surfaceId, title);
            _controller.ApplyTheme(_resolver.BuildTokenMap());
            _controller.ApplyMetrics(_resolver.BuildMetricsSnapshot());
        }

        public string SurfaceId => _controller.SurfaceId;
        public RichSurfaceKind Kind => _controller.Kind;
        public RichSurfaceAccessibility Accessibility => _controller.Accessibility;
        public RichSurfaceThemeTokenMap ThemeTokens => _controller.ThemeTokens;
        public RichSurfaceMetricsSnapshot Metrics => _controller.Metrics;
        public bool SupportsSearch => _controller.SupportsSearch;
        public ImagePreviewSurfaceController Controller => _controller;

        public void LoadFile(string path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                throw new ArgumentException("Image path is required.", nameof(path));
            }
            ImageMetadata meta = ImageMetadataReader.ReadFromFile(path);
            var bmp = new BitmapImage();
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.StreamSource = fs;
                bmp.EndInit();
                bmp.Freeze();
            }
            if (meta.PixelWidth <= 0) meta.PixelWidth = bmp.PixelWidth;
            if (meta.PixelHeight <= 0) meta.PixelHeight = bmp.PixelHeight;
            SetImage(bmp, meta);
        }

        public void SetImage(BitmapSource? bitmap, ImageMetadata metadata)
        {
            _bitmap = bitmap;
            _controller.SetMetadata(metadata);
            _canvas?.SetBitmap(bitmap);
        }

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens) => _controller.ApplyTheme(tokens);
        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics) => _controller.ApplyMetrics(metrics);
        public string GetAccessibleSummary() => _controller.GetAccessibleSummary();

        public FrameworkElement CreateElement(IPageSession? session = null)
        {
            _ = session;
            _canvas = new ImagePreviewElement(_host, _resolver, _controller, _bitmap);

            var commands = new[]
            {
                new KitCommand("img.fit", "Fit", _ =>
                {
                    _controller.FitToWindow();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.fit", Place = CommandPlace.Bar, Shortcut = "F" },
                new KitCommand("img.actual", "100%", _ =>
                {
                    _controller.SetActualSize();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Place = CommandPlace.Bar, Shortcut = "1" },
                new KitCommand("img.zoom-in", "Zoom in", _ =>
                {
                    _controller.ZoomIn();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.zoom-in", Place = CommandPlace.Bar, Shortcut = "+" },
                new KitCommand("img.zoom-out", "Zoom out", _ =>
                {
                    _controller.ZoomOut();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.zoom-out", Place = CommandPlace.Bar, Shortcut = "-" },
                new KitCommand("img.reset", "Reset", _ =>
                {
                    _controller.ResetView();
                    _canvas.InvalidateVisual();
                    return Task.CompletedTask;
                }) { Glyph = "action.refresh", Place = CommandPlace.Bar, Shortcut = "R" }
            };

            return RichSurfaceLayoutHelper.CreateSurfaceShell(
                _host,
                commands,
                null,
                _canvas,
                Accessibility.AccessibleName,
                Accessibility.AutomationId);
        }

        public CustomPage BuildPage()
        {
            return new CustomPage
            {
                Create = session => CreateElement(session)
            };
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _resolver.Dispose();
        }
    }

    internal sealed class ImagePreviewElement : RichSurfaceElementBase
    {
        private readonly ImagePreviewSurfaceController _controller;
        private BitmapSource? _bitmap;
        private Point? _lastDragPoint;

        public ImagePreviewElement(
            PqKitHost host,
            RichSurfacePaletteResolver resolver,
            ImagePreviewSurfaceController controller,
            BitmapSource? bitmap)
            : base(host, resolver, controller)
        {
            _controller = controller;
            _bitmap = bitmap;

            MouseWheel += (_, e) =>
            {
                if (e.Delta > 0) _controller.ZoomIn(1.15); else _controller.ZoomOut(1.15);
                InvalidateVisual();
                e.Handled = true;
            };
            MouseLeftButtonDown += (_, e) =>
            {
                Focus();
                _lastDragPoint = e.GetPosition(this);
                CaptureMouse();
            };
            MouseMove += (_, e) =>
            {
                if (_lastDragPoint.HasValue && e.LeftButton == MouseButtonState.Pressed)
                {
                    Point now = e.GetPosition(this);
                    _controller.PanBy(now.X - _lastDragPoint.Value.X, now.Y - _lastDragPoint.Value.Y);
                    _lastDragPoint = now;
                    InvalidateVisual();
                }
            };
            MouseLeftButtonUp += (_, _) =>
            {
                _lastDragPoint = null;
                ReleaseMouseCapture();
            };
            KeyDown += (_, e) =>
            {
                string? cmd = e.Key switch
                {
                    Key.F => "fit",
                    Key.R => "reset",
                    Key.D1 or Key.NumPad1 => "actual",
                    Key.OemPlus or Key.Add => "zoomin",
                    Key.OemMinus or Key.Subtract => "zoomout",
                    Key.Left => "left",
                    Key.Right => "right",
                    Key.Up => "up",
                    Key.Down => "down",
                    _ => null
                };
                if (cmd != null && _controller.HandleKeyCommand(cmd))
                {
                    InvalidateVisual();
                    e.Handled = true;
                }
            };
        }

        public void SetBitmap(BitmapSource? bitmap)
        {
            _bitmap = bitmap;
            InvalidateVisual();
        }

        protected override void OnRender(DrawingContext dc)
        {
            double width = ActualWidth;
            double height = ActualHeight;
            if (width <= 2 || height <= 2) return;

            RichSurfaceMetricsSnapshot m = _controller.Metrics;
            Brush? sunken = Resolver.ResolveBrush(this, "SurfaceSunken");
            Brush? band = Resolver.ResolveBrush(this, "Band");
            Brush? textPrimary = Resolver.ResolveBrush(this, "TextPrimary");
            Brush? textMuted = Resolver.ResolveBrush(this, "TextMuted");
            Pen? borderPen = Resolver.CreatePen(this, "Hairline", m.BorderThickness);

            dc.DrawRectangle(sunken, null, new Rect(0, 0, width, height));

            double stripH = Math.Max(22, m.LineHeight + 6);
            double viewH = Math.Max(10, height - stripH);

            if (_bitmap == null)
            {
                FormattedText emptyFt = CreateText("No image loaded.", m.TextSize, textMuted);
                dc.DrawText(emptyFt, new Point(m.Gutter, m.Gutter));
            }
            else
            {
                ImageViewportRect rect = _controller.ComputeViewport(width, viewH);
                dc.PushClip(new RectangleGeometry(new Rect(0, 0, width, viewH)));
                dc.DrawImage(_bitmap, new Rect(rect.X, rect.Y, rect.Width, rect.Height));
                dc.Pop();
            }

            dc.DrawRectangle(band, borderPen, new Rect(0, viewH, width, stripH));
            string metaText = _controller.Metadata.FormatSummary();
            string zoomLabel = _controller.ZoomMode == ImageZoomMode.Custom
                ? $"{Math.Round(_controller.ZoomFactor * 100)}%"
                : _controller.ZoomMode.ToString();
            string strip = string.IsNullOrWhiteSpace(metaText) ? zoomLabel : $"{metaText} | {zoomLabel}";
            dc.DrawText(CreateText(strip, m.SmallTextSize, textPrimary), new Point(m.Gutter, viewH + 3));

            DrawFocusRing(dc, new Rect(0, 0, width, height));
        }
    }
}
