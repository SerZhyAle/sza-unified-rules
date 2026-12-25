#nullable enable
using System;
using System.IO;

namespace PQShell.Modern.Surfaces
{
    public enum ImageZoomMode
    {
        Fit = 0,
        ActualSize = 1,
        Custom = 2
    }

    public sealed class ImageMetadata
    {
        public string FileName { get; set; } = string.Empty;
        public string Format { get; set; } = "Unknown";
        public int PixelWidth { get; set; }
        public int PixelHeight { get; set; }
        public double? DpiX { get; set; }
        public double? DpiY { get; set; }
        public long? FileSizeBytes { get; set; }
        public DateTimeOffset? LastModifiedUtc { get; set; }

        public string FormatSummary()
        {
            string dims = PixelWidth > 0 && PixelHeight > 0 ? $"{PixelWidth} x {PixelHeight} px" : "Unknown size";
            string dpi = DpiX.HasValue && DpiY.HasValue ? $"{Math.Round(DpiX.Value)}x{Math.Round(DpiY.Value)} DPI" : string.Empty;
            string size = FileSizeBytes.HasValue ? $"{Math.Max(1, FileSizeBytes.Value / 1024)} KB" : string.Empty;
            return string.Join(" | ", new[] { FileName, Format, dims, dpi, size }.AsNonEmpty());
        }
    }

    internal static class ImageMetadataStringExtensions
    {
        public static string[] AsNonEmpty(this string[] items)
        {
            int count = 0;
            foreach (string s in items)
            {
                if (!string.IsNullOrWhiteSpace(s))
                {
                    count++;
                }
            }
            var result = new string[count];
            int idx = 0;
            foreach (string s in items)
            {
                if (!string.IsNullOrWhiteSpace(s))
                {
                    result[idx++] = s;
                }
            }
            return result;
        }
    }

    public sealed class ImageViewportRect
    {
        public double X { get; }
        public double Y { get; }
        public double Width { get; }
        public double Height { get; }
        public double EffectiveZoom { get; }

        public ImageViewportRect(double x, double y, double width, double height, double effectiveZoom)
        {
            X = x;
            Y = y;
            Width = width;
            Height = height;
            EffectiveZoom = effectiveZoom;
        }
    }

    public static class ImageMetadataReader
    {
        public static ImageMetadata ReadFromFile(string path)
        {
            if (string.IsNullOrWhiteSpace(path))
            {
                throw new ArgumentException("Image path is required.", nameof(path));
            }
            var info = new FileInfo(path);
            byte[] bytes;
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                int toRead = (int)Math.Min(fs.Length, 256 * 1024);
                bytes = new byte[toRead];
                int offset = 0;
                while (offset < toRead)
                {
                    int read = fs.Read(bytes, offset, toRead - offset);
                    if (read <= 0)
                    {
                        break;
                    }
                    offset += read;
                }
                if (offset < bytes.Length)
                {
                    Array.Resize(ref bytes, offset);
                }
            }

            return ReadFromBytes(bytes, info.Name, info.Exists ? info.Length : null, info.Exists ? info.LastWriteTimeUtc : null);
        }

        public static ImageMetadata ReadFromBytes(
            byte[]? bytes,
            string fileName = "",
            long? fileSizeBytes = null,
            DateTimeOffset? lastModifiedUtc = null)
        {
            var meta = new ImageMetadata
            {
                FileName = fileName ?? string.Empty,
                FileSizeBytes = fileSizeBytes ?? (bytes?.LongLength),
                LastModifiedUtc = lastModifiedUtc
            };
            if (bytes == null || bytes.Length < 10)
            {
                return meta;
            }

            // PNG signature + IHDR + optional pHYs chunk
            if (bytes.Length >= 24 &&
                bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 &&
                bytes[4] == 0x0D && bytes[5] == 0x0A && bytes[6] == 0x1A && bytes[7] == 0x0A)
            {
                meta.Format = "PNG";
                meta.PixelWidth = ReadBigEndianInt32(bytes, 16);
                meta.PixelHeight = ReadBigEndianInt32(bytes, 20);
                int pos = 8;
                while (pos + 12 <= bytes.Length)
                {
                    int len = ReadBigEndianInt32(bytes, pos);
                    if (len < 0 || pos + 12 + len > bytes.Length)
                    {
                        break;
                    }
                    if (bytes[pos + 4] == (byte)'p' && bytes[pos + 5] == (byte)'H' && bytes[pos + 6] == (byte)'Y' && bytes[pos + 7] == (byte)'s' && len >= 9)
                    {
                        int ppuX = ReadBigEndianInt32(bytes, pos + 8);
                        int ppuY = ReadBigEndianInt32(bytes, pos + 12);
                        byte unit = bytes[pos + 16];
                        if (unit == 1 && ppuX > 0 && ppuY > 0)
                        {
                            meta.DpiX = ppuX * 0.0254;
                            meta.DpiY = ppuY * 0.0254;
                        }
                        break;
                    }
                    if (bytes[pos + 4] == (byte)'I' && bytes[pos + 5] == (byte)'D' && bytes[pos + 6] == (byte)'A' && bytes[pos + 7] == (byte)'T')
                    {
                        break;
                    }
                    pos += 12 + len;
                }
                return meta;
            }

            // GIF87a / GIF89a
            if (bytes.Length >= 10 &&
                bytes[0] == (byte)'G' && bytes[1] == (byte)'I' && bytes[2] == (byte)'F' &&
                bytes[3] == (byte)'8' && (bytes[4] == (byte)'7' || bytes[4] == (byte)'9') && bytes[5] == (byte)'a')
            {
                meta.Format = "GIF";
                meta.PixelWidth = ReadLittleEndianUInt16(bytes, 6);
                meta.PixelHeight = ReadLittleEndianUInt16(bytes, 8);
                return meta;
            }

            // BMP header
            if (bytes.Length >= 26 && bytes[0] == (byte)'B' && bytes[1] == (byte)'M')
            {
                meta.Format = "BMP";
                meta.PixelWidth = Math.Abs(ReadLittleEndianInt32(bytes, 18));
                meta.PixelHeight = Math.Abs(ReadLittleEndianInt32(bytes, 22));
                if (bytes.Length >= 46)
                {
                    int ppmX = ReadLittleEndianInt32(bytes, 38);
                    int ppmY = ReadLittleEndianInt32(bytes, 42);
                    if (ppmX > 0 && ppmY > 0)
                    {
                        meta.DpiX = ppmX * 0.0254;
                        meta.DpiY = ppmY * 0.0254;
                    }
                }
                return meta;
            }

            // JPEG SOF0 / SOF2
            if (bytes.Length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8)
            {
                meta.Format = "JPEG";
                int pos = 2;
                while (pos + 9 < bytes.Length)
                {
                    if (bytes[pos] != 0xFF)
                    {
                        pos++;
                        continue;
                    }
                    byte marker = bytes[pos + 1];
                    if (marker == 0xD8 || marker == 0xD9)
                    {
                        pos += 2;
                        continue;
                    }
                    int segLen = ReadBigEndianUInt16(bytes, pos + 2);
                    if (segLen < 2 || pos + 2 + segLen > bytes.Length)
                    {
                        break;
                    }
                    if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2)
                    {
                        meta.PixelHeight = ReadBigEndianUInt16(bytes, pos + 5);
                        meta.PixelWidth = ReadBigEndianUInt16(bytes, pos + 7);
                        break;
                    }
                    pos += 2 + segLen;
                }
                return meta;
            }

            return meta;
        }

        private static int ReadBigEndianInt32(byte[] b, int o) =>
            (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

        private static int ReadBigEndianUInt16(byte[] b, int o) =>
            (b[o] << 8) | b[o + 1];

        private static int ReadLittleEndianUInt16(byte[] b, int o) =>
            b[o] | (b[o + 1] << 8);

        private static int ReadLittleEndianInt32(byte[] b, int o) =>
            b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);
    }

    public sealed class ImagePreviewSurfaceController : IRichSurfaceHost
    {
        public const double MinZoom = 0.1;
        public const double MaxZoom = 8.0;

        public ImagePreviewSurfaceController(string surfaceId = "image-preview", string title = "Image preview")
        {
            SurfaceId = string.IsNullOrWhiteSpace(surfaceId) ? "image-preview" : surfaceId;
            Accessibility = new RichSurfaceAccessibility
            {
                AccessibleName = string.IsNullOrWhiteSpace(title) ? "Screenshot and image preview" : title,
                AutomationId = "pq.surface." + SurfaceId,
                HelpTopicKey = "surface.image",
                KeyboardHint = "F fit to window, 1 actual size (100%), +/- zoom, arrow keys pan, R reset view."
            };
        }

        public string SurfaceId { get; }
        public RichSurfaceKind Kind => RichSurfaceKind.ImagePreview;
        public RichSurfaceAccessibility Accessibility { get; }
        public RichSurfaceThemeTokenMap ThemeTokens { get; private set; } = RichSurfaceThemeTokenMap.CreateDefault();
        public RichSurfaceMetricsSnapshot Metrics { get; private set; } = RichSurfaceMetricsSnapshot.Compact();
        public bool SupportsSearch => false;

        public ImageMetadata Metadata { get; private set; } = new ImageMetadata();
        public ImageZoomMode ZoomMode { get; private set; } = ImageZoomMode.Fit;
        public double ZoomFactor { get; private set; } = 1.0;
        public double PanX { get; private set; }
        public double PanY { get; private set; }

        public event EventHandler? ViewChanged;

        public void SetMetadata(ImageMetadata? metadata)
        {
            Metadata = metadata ?? new ImageMetadata();
            FitToWindow();
        }

        public void FitToWindow()
        {
            ZoomMode = ImageZoomMode.Fit;
            ZoomFactor = 1.0;
            PanX = 0.0;
            PanY = 0.0;
            UpdateLiveStatus();
            ViewChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetActualSize()
        {
            ZoomMode = ImageZoomMode.ActualSize;
            ZoomFactor = 1.0;
            PanX = 0.0;
            PanY = 0.0;
            UpdateLiveStatus();
            ViewChanged?.Invoke(this, EventArgs.Empty);
        }

        public void SetZoom(double zoomFactor)
        {
            ZoomMode = ImageZoomMode.Custom;
            ZoomFactor = double.IsNaN(zoomFactor) || double.IsInfinity(zoomFactor)
                ? 1.0
                : Math.Clamp(zoomFactor, MinZoom, MaxZoom);
            UpdateLiveStatus();
            ViewChanged?.Invoke(this, EventArgs.Empty);
        }

        public void ZoomIn(double factor = 1.25)
        {
            SetZoom(ZoomFactor * Math.Max(1.05, factor));
        }

        public void ZoomOut(double factor = 1.25)
        {
            SetZoom(ZoomFactor / Math.Max(1.05, factor));
        }

        public void PanBy(double deltaX, double deltaY)
        {
            PanX += deltaX;
            PanY += deltaY;
            UpdateLiveStatus();
            ViewChanged?.Invoke(this, EventArgs.Empty);
        }

        public void ResetView()
        {
            FitToWindow();
        }

        public ImageViewportRect ComputeViewport(double viewportWidth, double viewportHeight)
        {
            double vw = Math.Max(1.0, viewportWidth);
            double vh = Math.Max(1.0, viewportHeight);
            double iw = Math.Max(1.0, Metadata.PixelWidth > 0 ? Metadata.PixelWidth : vw);
            double ih = Math.Max(1.0, Metadata.PixelHeight > 0 ? Metadata.PixelHeight : vh);

            double effectiveZoom = ZoomMode switch
            {
                ImageZoomMode.Fit => Math.Min(vw / iw, vh / ih),
                ImageZoomMode.ActualSize => 1.0,
                _ => ZoomFactor
            };
            effectiveZoom = Math.Clamp(effectiveZoom, MinZoom, MaxZoom);

            double drawW = iw * effectiveZoom;
            double drawH = ih * effectiveZoom;
            double maxPanX = Math.Max(0.0, (drawW - vw) / 2.0);
            double maxPanY = Math.Max(0.0, (drawH - vh) / 2.0);
            PanX = Math.Clamp(PanX, -maxPanX, maxPanX);
            PanY = Math.Clamp(PanY, -maxPanY, maxPanY);

            double x = (vw - drawW) / 2.0 + PanX;
            double y = (vh - drawH) / 2.0 + PanY;
            return new ImageViewportRect(x, y, drawW, drawH, effectiveZoom);
        }

        public bool HandleKeyCommand(string commandName)
        {
            switch ((commandName ?? string.Empty).Trim().ToLowerInvariant())
            {
                case "fit":
                case "f":
                case "reset":
                case "r":
                    FitToWindow();
                    return true;
                case "actual":
                case "1":
                    SetActualSize();
                    return true;
                case "zoomin":
                case "+":
                case "add":
                    ZoomIn();
                    return true;
                case "zoomout":
                case "-":
                case "subtract":
                    ZoomOut();
                    return true;
                case "left":
                    PanBy(40, 0);
                    return true;
                case "right":
                    PanBy(-40, 0);
                    return true;
                case "up":
                    PanBy(0, 40);
                    return true;
                case "down":
                    PanBy(0, -40);
                    return true;
                default:
                    return false;
            }
        }

        public void ApplyTheme(RichSurfaceThemeTokenMap tokens)
        {
            ThemeTokens = tokens ?? throw new ArgumentNullException(nameof(tokens));
        }

        public void ApplyMetrics(RichSurfaceMetricsSnapshot metrics)
        {
            Metrics = metrics ?? throw new ArgumentNullException(nameof(metrics));
        }

        public string GetAccessibleSummary()
        {
            string info = Metadata.FormatSummary();
            string mode = ZoomMode == ImageZoomMode.Custom ? $"{Math.Round(ZoomFactor * 100)}%" : ZoomMode.ToString();
            return $"{Accessibility.AccessibleName}: {(string.IsNullOrWhiteSpace(info) ? "No image loaded" : info)} ({mode}).";
        }

        private void UpdateLiveStatus()
        {
            Accessibility.LiveStatusText = GetAccessibleSummary();
        }
    }
}
