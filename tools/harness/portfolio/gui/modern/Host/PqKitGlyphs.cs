using System;
using System.Collections.Generic;
using System.Windows.Media;
using Sza.UiKit.Glyphs;
using Sza.UiKit.Host;

namespace PQShell.Modern.Host
{
    /// <summary>
    /// Supplies frozen 24x24 silhouette vector geometries for PQShell-specific custom glyphs while
    /// delegating standard ICON-SET chrome, navigation, action, and status glyphs to
    /// <see cref="KitGlyphPack.Default"/>.
    /// </summary>
    public sealed class PqKitGlyphs : IKitGlyphProvider
    {
        // Product-only glyphs not shipped in Sza.UiKit's embedded KitGlyphPack.Default (71 ids).
        // The 21 overlapping ICON-SET chrome/action/status glyphs resolve directly from KitGlyphPack.Default.
        private static readonly Dictionary<string, string> CustomPaths = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["nav.search"] = "M15.5,14H14.7L14.4,13.7A6.5,6.5 0 1,0 13.7,14.4L14,14.7V15.5L19,20.5L20.5,19ZM9.5,14A4.5,4.5 0 1,1 14,9.5A4.5,4.5 0 0,1 9.5,14Z",
            ["action.clear"] = "M6,19A2,2 0 0,0 8,21H16A2,2 0 0,0 18,19V7H6ZM19,4H15.5L14.5,3H9.5L8.5,4H5V6H19Z",
            ["status.info"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M13,17H11V11H13ZM13,9H11V7H13Z",
            ["pq.dashboard"] = "M3,3H11V13H3ZM13,3H21V9H13ZM13,11H21V21H13ZM3,15H11V21H3Z",
            ["pq.workspace"] = "M3,5A2,2 0 0,1 5,3H10L12,5H19A2,2 0 0,1 21,7V19A2,2 0 0,1 19,21H5A2,2 0 0,1 3,19ZM5,7V19H19V7Z",
            ["pq.flow"] = "M4,8A2.5,2.5 0 1,1 4,13A2.5,2.5 0 0,1 4,8M12,8A2.5,2.5 0 1,1 12,13A2.5,2.5 0 0,1 12,8M20,8A2.5,2.5 0 1,1 20,13A2.5,2.5 0 0,1 20,8M6.5,9.75H9.5V11.25H6.5ZM14.5,9.75H17.5V11.25H14.5ZM3,16H17V14.5L21,17L17,19.5V18H3Z",
            ["pq.workbench"] = "M5,3A2,2 0 0,0 3,5V19A2,2 0 0,0 5,21H19A2,2 0 0,0 21,19V11H19V19H5V5H13V3ZM17.8,3.3L20.7,6.2L12.9,14H10V11.1ZM7,16H17V18H7Z",
            ["pq.workers"] = "M12,2A4,4 0 0,1 16,6A4,4 0 0,1 12,10A4,4 0 0,1 8,6A4,4 0 0,1 12,2M4,18C4,14.7 7.6,12 12,12C16.4,12 20,14.7 20,18V20H4Z",
            ["pq.terminal"] = "M4,4H20A2,2 0 0,1 22,6V18A2,2 0 0,1 20,20H4A2,2 0 0,1 2,18V6A2,2 0 0,1 4,4M5.5,8.5L9,12L5.5,15.5L7,17L12,12L7,7ZM12,15V17H18V15Z",
            ["pq.inbox"] = "M19,3H5A2,2 0 0,0 3,5V19A2,2 0 0,0 5,21H19A2,2 0 0,0 21,19V5A2,2 0 0,0 19,3M19,15H15A3,3 0 0,1 9,15H5V5H19Z",
            ["pq.graph"] = "M5,4A2.5,2.5 0 1,1 5,9A2.5,2.5 0 0,1 5,4M19,4A2.5,2.5 0 1,1 19,9A2.5,2.5 0 0,1 19,4M12,15A2.5,2.5 0 1,1 12,20A2.5,2.5 0 0,1 12,15M7.2,6.5H16.8V8H7.2ZM6.4,8.6L11.2,15.4L9.9,16.3L5.1,9.5ZM17.6,8.6L18.9,9.5L14.1,16.3L12.8,15.4Z",
            ["pq.releases"] = "M12,2L21,7V17L12,22L3,17V7ZM12,4.3L5.6,7.9L12,11.5L18.4,7.9ZM5,9.9V15.8L11,19.1V13.2ZM13,13.2V19.1L19,15.8V9.9Z",
            ["pq.health"] = "M3,12H7L9.5,6L13.5,18L16.5,10L18.5,12H21V14H17.6L16.7,13.1L13.5,21.5L9.5,9.8L8.4,14H3Z",
            ["pq.lab"] = "M7,2V4H8V10.6L3.6,18.2A2.2,2.2 0 0,0 5.5,21.5H18.5A2.2,2.2 0 0,0 20.4,18.2L16,10.6V4H17V2ZM10,4H14V11.2L16.6,15.7H7.4L10,11.2Z",
            ["pq.changes"] = "M6,3A3,3 0 0,1 9,6C9,7.3 8.2,8.4 7,8.8V15.2C8.2,15.6 9,16.7 9,18A3,3 0 0,1 6,21A3,3 0 0,1 3,18C3,16.7 3.8,15.6 5,15.2V8.8C3.8,8.4 3,7.3 3,6A3,3 0 0,1 6,3M18,9A3,3 0 0,1 21,12C21,13.3 20.2,14.4 19,14.8V15A3,3 0 0,1 16,18H13V16H16A1,1 0 0,0 17,15V14.8C15.8,14.4 15,13.3 15,12A3,3 0 0,1 18,9Z",
            ["pq.telemetry"] = "M3,3H5V19H21V21H3ZM7,14L11,10L14.5,13.5L19.5,7.5L21,8.8L14.7,16.3L11,12.6L8.4,15.4Z",
            ["action.tearoff"] = "M14,3V5H17.6L10.3,12.3L11.7,13.7L19,6.4V10H21V3ZM5,5A2,2 0 0,0 3,7V19A2,2 0 0,0 5,21H17A2,2 0 0,0 19,19V13H17V19H5V7H11V5Z",
            ["action.theme"] = "M12,3A9,9 0 1,0 21,12A7,7 0 0,1 12,3Z",
            ["action.density"] = "M3,5H21V7H3ZM3,11H21V13H3ZM3,17H21V19H3Z",
            ["action.columns"] = "M3,4H8V20H3ZM9.5,4H14.5V20H9.5ZM16,4H21V20H16Z",
            ["action.zoom-in"] = "M15.5,14H14.7L14.4,13.7A6.5,6.5 0 1,0 13.7,14.4L14,14.7V15.5L19,20.5L20.5,19ZM9.5,14A4.5,4.5 0 1,1 14,9.5A4.5,4.5 0 0,1 9.5,14M8.5,7V9H6.5V10.5H8.5V12.5H10V10.5H12V9H10V7Z",
            ["action.zoom-out"] = "M15.5,14H14.7L14.4,13.7A6.5,6.5 0 1,0 13.7,14.4L14,14.7V15.5L19,20.5L20.5,19ZM9.5,14A4.5,4.5 0 1,1 14,9.5A4.5,4.5 0 0,1 9.5,14M6.5,9V10.5H12V9Z",
            ["action.fit"] = "M3,3H9V5H5V9H3ZM15,3H21V9H19V5H15ZM3,15H5V19H9V21H3ZM19,15H21V21H15V19H19Z",
            ["action.view-split"] = "M3,4H11V20H3ZM13,4H21V20H13ZM5,6V18H9V6ZM15,6V18H19V6Z",
            ["action.chart"] = "M3,3H5V19H21V21H3ZM7,11H10V17H7ZM12,7H15V17H12ZM17,13H20V17H17Z",
            ["action.prev"] = "M15,6L9,12L15,18L16.4,16.6L11.8,12L16.4,7.4Z",
            ["action.next"] = "M9,6L15,12L9,18L7.6,16.6L12.2,12L7.6,7.4Z",
            ["action.stop"] = "M6,6H18V18H6Z",
            ["action.pause"] = "M6,5H10V19H6ZM14,5H18V19H14Z",
            ["action.play"] = "M8,5.14V19.14L19,12.14L8,5.14Z",
            ["action.hold"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M10,16H8V8H10ZM16,16H14V8H16Z",
            ["action.release"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M10,16.5V7.5L16,12L10,16.5Z",
            ["action.preview"] = "M12,9A3,3 0 0,0 9,12A3,3 0 0,0 12,15A3,3 0 0,0 15,12A3,3 0 0,0 12,9M12,17A5,5 0 0,1 7,12A5,5 0 0,1 12,7A5,5 0 0,1 17,12A5,5 0 0,1 12,17M12,4.5C7,4.5 2.73,7.61 1,12C2.73,16.39 7,19.5 12,19.5C17,19.5 21.27,16.39 23,12C21.27,7.61 17,4.5 12,4.5Z",
            ["action.open"] = "M19,20H5A2,2 0 0,1 3,18V6A2,2 0 0,1 5,4H10L12,6H19A2,2 0 0,1 21,8V18A2,2 0 0,1 19,20M5,8V18H19V8H5Z",
            ["action.console"] = "M4,4H20A2,2 0 0,1 22,6V18A2,2 0 0,1 20,20H4A2,2 0 0,1 2,18V6A2,2 0 0,1 4,4M4,8V18H20V8H4M6,10.5L9.5,13L6,15.5L7,16.8L12,13L7,9.2L6,10.5M12,15H17V16.5H12V15Z",
            ["action.up"] = "M7.4,15.4L6,14L12,8L18,14L16.6,15.4L12,10.8Z",
            ["action.down"] = "M7.4,8.6L12,13.2L16.6,8.6L18,10L12,16L6,10Z",
            ["action.attach"] = "M16.5,6V17.5A4,4 0 0,1 8.5,17.5V5A2.5,2.5 0 0,1 13.5,5V15.5A1,1 0 0,1 11.5,15.5V6H10V15.5A2.5,2.5 0 0,0 15,15.5V5A4,4 0 0,0 7,5V17.5A5.5,5.5 0 0,0 18,17.5V6Z",
            ["action.mic"] = "M12,14A3,3 0 0,0 15,11V5A3,3 0 0,0 9,5V11A3,3 0 0,0 12,14M17,11A5,5 0 0,1 7,11H5A7,7 0 0,0 11,17.92V21H13V17.92A7,7 0 0,0 19,11Z",
            ["action.doctor"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M13,17H11V13H7V11H11V7H13V11H17V13H13Z",
            ["action.report"] = "M14,2H6A2,2 0 0,0 4,4V20A2,2 0 0,0 6,22H18A2,2 0 0,0 20,20V8ZM18,20H6V4H13V9H18ZM8,13H16V15H8ZM8,17H13V19H8ZM8,9H11V11H8Z",
            ["action.limits"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M12,20A8,8 0 1,1 20,12A8,8 0 0,1 12,20M12.5,7H11V13L16.2,16.1L17,14.9L12.5,12.2Z",
            ["action.providers"] = "M4,6H20V8H4ZM4,11H20V13H4ZM4,16H20V18H4Z",
            ["action.routes"] = "M4,5H10V7H4ZM14,5H20V7H14ZM4,11H14V13H4ZM18,11H20V13H18ZM4,17H8V19H4ZM12,17H20V19H12ZM10,4H14V8H10ZM14,10H18V14H14ZM8,16H12V20H8Z",
            ["action.register"] = "M14,10H2V12H14ZM14,6H2V8H14ZM18,14V10H16V14H12V16H16V20H18V16H22V14ZM2,16H10V14H2Z",
            ["action.observatory-tiles"] = "M3,3H11V11H3ZM13,3H21V11H13ZM3,13H11V21H3ZM13,13H21V21H13Z",
            ["action.observatory-raw"] = "M4,5H20V7H4ZM4,10H16V12H4ZM4,15H20V17H4ZM4,19H12V21H4Z",
            ["action.observatory-strip"] = "M3,4H21V14H3ZM5,6V12H19V6ZM3,16H21V20H3Z",
            ["action.observatory-expand"] = "M4,4H10V6H6V10H4ZM14,4H20V10H18V6H14ZM4,14H6V18H10V20H4ZM18,14H20V20H14V18H18Z",
            ["action.breaker"] = "M11,21H10L11,14H7.5C6.9,14 6.6,13.3 7,12.8L13,3H14L13,10H16.5C17.1,10 17.4,10.7 17,11.2Z",
            ["action.audit"] = "M12,2L4,5V11C4,16.5 7.4,21.7 12,23C16.6,21.7 20,16.5 20,11V5ZM10.5,16.2L6.8,12.5L8.2,11.1L10.5,13.4L15.8,8.1L17.2,9.5Z",
            ["action.chat"] = "M20,2H4A2,2 0 0,0 2,4V22L6,18H20A2,2 0 0,0 22,16V4A2,2 0 0,0 20,2M6,9H18V11H6ZM14,14H6V12H14ZM18,8H6V6H18Z",
            ["action.health-watch"] = "M12,2A10,10 0 1,0 22,12H20A8,8 0 1,1 12,4V7L16,3.5L12,0ZM7,12H9.5L11,8L13,16L14.5,12H17V14H15.8L13.5,19.8L11,11.6L10,14H7Z",
            ["action.snooze"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M12,20A8,8 0 1,1 20,12A8,8 0 0,1 12,20M9,9H15V10.5L11.2,14.5H15V16H9V14.5L12.8,10.5H9Z",
            ["action.bug"] = "M19,8H17.2A5.8,5.8 0 0,0 15.8,5.6L17,4.4L15.6,3L14.1,4.5A5.3,5.3 0 0,0 9.9,4.5L8.4,3L7,4.4L8.2,5.6A5.8,5.8 0 0,0 6.8,8H5V10H6.3V12H5V14H6.5A5.5,5.5 0 0,0 12,19A5.5,5.5 0 0,0 17.5,14H19V12H17.7V10H19ZM14,15H10V13H14ZM14,11H10V9H14Z",
            ["action.snapshot"] = "M12,2L4,5V11C4,16.5 7.4,21.7 12,23C16.6,21.7 20,16.5 20,11V5ZM12,7A4,4 0 1,0 12,15A4,4 0 1,0 12,7ZM12,9A2,2 0 1,0 12,13A2,2 0 1,0 12,9Z",
            ["action.restore-copy"] = "M13,3A9,9 0 0,0 4,12H1L4.9,16L9,12H6A7,7 0 1,1 8.1,16.9L6.7,18.3A9,9 0 1,0 13,3ZM12,8V13L16.2,15.5L17,14.2L13.5,12.2V8Z",
            ["action.commit"] = "M12,7A5,5 0 1,0 12,17A5,5 0 1,0 12,7ZM12,9.5A2.5,2.5 0 1,0 12,14.5A2.5,2.5 0 1,0 12,9.5ZM2,11H6V13H2ZM18,11H22V13H18Z",
            ["action.wrap"] = "M4,5H20V7H4ZM4,11H17A3,3 0 0,1 17,17H15V19L12,16L15,13V15H17A1,1 0 0,0 17,13H4ZM4,17H10V19H4Z",
            ["action.lab-sleep"] = "M12,3A9,9 0 1,0 21,12A7,7 0 0,1 12,3M14,6H19V7.5L16,10.5H19V12H14V10.5L17,7.5H14Z",
            ["action.lab-sweep"] = "M19.4,4.6L18,3.2L11.5,9.7L9.5,7.7L4,15.5L8.5,20L16.3,14.5L14.3,12.5ZM6.5,15.5L9.5,11.2L12.8,14.5L8.5,17.5ZM3,20H10V22H3Z",
            ["action.lab-screenshot"] = "M4,6H7L9,4H15L17,6H20A2,2 0 0,1 22,8V19A2,2 0 0,1 20,21H4A2,2 0 0,1 2,19V8A2,2 0 0,1 4,6M12,9A4.5,4.5 0 1,0 16.5,13.5A4.5,4.5 0 0,0 12,9M12,11A2.5,2.5 0 1,1 9.5,13.5A2.5,2.5 0 0,1 12,11Z",
            ["action.lab-apk"] = "M6,9H18V17A2,2 0 0,1 16,19H8A2,2 0 0,1 6,17ZM8.5,6.5L7,4.2L8.2,3.4L10,6H14L15.8,3.4L17,4.2L15.5,6.5A6.5,6.5 0 0,1 18,8H6A6.5,6.5 0 0,1 8.5,6.5M10,12H14V14H10ZM11,10H13V16H11ZM9,19.5V22H11V19.5ZM13,19.5V22H15V19.5Z",
            ["action.approve"] = "M9,16.17L4.83,12L3.41,13.41L9,19L21,7L19.59,5.59Z",
            ["action.reject"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M12,20A8,8 0 1,1 20,12A8,8 0 0,1 12,20M15.5,7.1L12,10.6L8.5,7.1L7.1,8.5L10.6,12L7.1,15.5L8.5,16.9L12,13.4L15.5,16.9L16.9,15.5L13.4,12L16.9,8.5Z",
            ["action.quiz"] = "M20,2H4A2,2 0 0,0 2,4V22L6,18H20A2,2 0 0,0 22,16V4A2,2 0 0,0 20,2M13,15H11V13H13ZM14.6,9.3L13.7,10.2C13.1,10.8 12.8,11.3 12.8,12H11.2V11.5C11.2,10.6 11.6,9.8 12.3,9.1L13.4,8A1.6,1.6 0 0,0 12,5.3A1.6,1.6 0 0,0 10.4,6.9H8.8A3.2,3.2 0 0,1 12,3.7A3.2,3.2 0 0,1 15.2,6.9A2.9,2.9 0 0,1 14.6,9.3Z",
            ["action.test-pass"] = "M19,3H14.82A3,3 0 0,0 9.18,3H5A2,2 0 0,0 3,5V19A2,2 0 0,0 5,21H19A2,2 0 0,0 21,19V5A2,2 0 0,0 19,3M12,3A1,1 0 0,1 13,4A1,1 0 0,1 12,5A1,1 0 0,1 11,4A1,1 0 0,1 12,3M10.5,17L6.5,13L7.9,11.6L10.5,14.2L16.1,8.6L17.5,10Z",
            ["action.test-fail"] = "M19,3H14.82A3,3 0 0,0 9.18,3H5A2,2 0 0,0 3,5V19A2,2 0 0,0 5,21H19A2,2 0 0,0 21,19V5A2,2 0 0,0 19,3M12,3A1,1 0 0,1 13,4A1,1 0 0,1 12,5A1,1 0 0,1 11,4A1,1 0 0,1 12,3M16.2,10.2L13.4,13L16.2,15.8L14.8,17.2L12,14.4L9.2,17.2L7.8,15.8L10.6,13L7.8,10.2L9.2,8.8L12,11.6L14.8,8.8Z",
            ["action.deliver"] = "M7,2H17A2,2 0 0,1 19,4V20A2,2 0 0,1 17,22H7A2,2 0 0,1 5,20V4A2,2 0 0,1 7,2M7,5V18H17V5ZM11,19V20.5H13V19ZM12,7.5L15.5,11H13V15.5H11V11H8.5Z",
            ["action.stage-package"] = "M12,2L21,7V17L12,22L3,17V7ZM12,4.3L5.6,7.9L12,11.5L18.4,7.9ZM10.5,16.5L7.5,13.5L8.7,12.3L10.5,14.1L15.3,9.3L16.5,10.5Z",
            ["action.go-gate"] = "M12,2L4,5V11C4,16.5 7.4,21.7 12,23C16.6,21.7 20,16.5 20,11V5ZM10.4,16.4L6.8,12.8L8.2,11.4L10.4,13.6L15.8,8.2L17.2,9.6Z",
            ["action.release-probe"] = "M12,4A8,8 0 1,0 20,12H18A6,6 0 1,1 12,6V9L16,5.5L12,2ZM12,9A3,3 0 1,0 15,12A3,3 0 0,0 12,9Z"
        };

        private readonly Dictionary<string, Geometry?> _cache = new Dictionary<string, Geometry?>(StringComparer.Ordinal);
        private readonly object _gate = new object();

        public static bool IsSupportedGlyph(string glyphId)
        {
            if (string.IsNullOrWhiteSpace(glyphId))
            {
                return false;
            }
            return CustomPaths.ContainsKey(glyphId) || KitGlyphPack.Default.Contains(glyphId);
        }

        public Geometry? TryGetGlyphGeometry(string glyphId)
        {
            if (string.IsNullOrWhiteSpace(glyphId))
            {
                return null;
            }

            lock (_gate)
            {
                if (_cache.TryGetValue(glyphId, out Geometry? cached))
                {
                    return cached;
                }

                Geometry? built = null;
                if (CustomPaths.TryGetValue(glyphId, out string? data))
                {
                    Geometry parsed = Geometry.Parse(data);
                    PathGeometry path = parsed as PathGeometry ?? PathGeometry.CreateFromGeometry(parsed);
                    PathGeometry clone = path.Clone();
                    clone.FillRule = FillRule.EvenOdd;
                    clone.Freeze();
                    built = clone;
                }
                else
                {
                    built = KitGlyphPack.Default.TryGetGlyphGeometry(glyphId);
                }

                _cache[glyphId] = built;
                return built;
            }
        }
    }
}
