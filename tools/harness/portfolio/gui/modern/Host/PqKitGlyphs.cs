using System;
using System.Collections.Generic;
using System.Windows.Media;
using Sza.UiKit.Host;

namespace PQShell.Modern.Host
{
    /// <summary>
    /// Supplies frozen 24x24 silhouette vector geometries for core <see cref="Sza.UiKit"/> chrome,
    /// navigation, and status glyph identifiers without runtime SVG parsing.
    /// </summary>
    public sealed class PqKitGlyphs : IKitGlyphProvider
    {
        private static readonly Dictionary<string, string> Paths = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["app.settings"] = "M12,15.5A3.5,3.5 0 1,1 15.5,12A3.5,3.5 0 0,1 12,15.5M19.4,13A7.8,7.8 0 0,0 19.5,12A7.8,7.8 0 0,0 19.4,11L21.5,9.3L19.5,5.9L17,6.9A7.4,7.4 0 0,0 15.2,5.9L14.8,3.2H10.8L10.4,5.9A7.4,7.4 0 0,0 8.6,6.9L6.1,5.9L4.1,9.3L6.2,11A7.8,7.8 0 0,0 6.1,12A7.8,7.8 0 0,0 6.2,13L4.1,14.7L6.1,18.1L8.6,17.1A7.4,7.4 0 0,0 10.4,18.1L10.8,20.8H14.8L15.2,18.1A7.4,7.4 0 0,0 17,17.1L19.5,18.1L21.5,14.7Z",
            ["app.help"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M13,18H11V16H13ZM14.6,11.3L13.7,12.2C13.1,12.8 12.8,13.3 12.8,14.5H11.2V14C11.2,13 11.6,12.2 12.3,11.5L13.4,10.4A1.8,1.8 0 0,0 14,9.1A2,2 0 0,0 12,7.1A2,2 0 0,0 10,9.1H8.2A3.8,3.8 0 0,1 12,5.3A3.8,3.8 0 0,1 15.8,9.1A3.1,3.1 0 0,1 14.6,11.3Z",
            ["app.info"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M13,17H11V11H13ZM13,9H11V7H13Z",
            ["nav.search"] = "M15.5,14H14.7L14.4,13.7A6.5,6.5 0 1,0 13.7,14.4L14,14.7V15.5L19,20.5L20.5,19ZM9.5,14A4.5,4.5 0 1,1 14,9.5A4.5,4.5 0 0,1 9.5,14Z",
            ["nav.back"] = "M15.4,7.4L14,6L8,12L14,18L15.4,16.6L10.8,12Z",
            ["nav.forward"] = "M8.6,7.4L10,6L16,12L10,18L8.6,16.6L13.2,12Z",
            ["nav.close"] = "M18.3,5.7L12,12L18.3,18.3L16.9,19.7L10.6,13.4L4.3,19.7L2.9,18.3L9.2,12L2.9,5.7L4.3,4.3L10.6,10.6L16.9,4.3Z",
            ["nav.open-external"] = "M14,3V5H17.6L7.8,14.8L9.2,16.2L19,6.4V10H21V3ZM19,19H5V5H12V3H5A2,2 0 0,0 3,5V19A2,2 0 0,0 5,21H19A2,2 0 0,0 21,19V12H19Z",
            ["action.refresh"] = "M17.6,6.4A8,8 0 1,0 19.7,14H17.6A6,6 0 1,1 16.2,7.8L13,11H20V4Z",
            ["action.copy"] = "M16,1H4A2,2 0 0,0 2,3V17H4V3H16ZM19,5H8A2,2 0 0,0 6,7V21A2,2 0 0,0 8,23H19A2,2 0 0,0 21,21V7A2,2 0 0,0 19,5M19,21H8V7H19Z",
            ["action.clear"] = "M6,19A2,2 0 0,0 8,21H16A2,2 0 0,0 18,19V7H6ZM19,4H15.5L14.5,3H9.5L8.5,4H5V6H19Z",
            ["status.ok"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M10,17L5,12L6.4,10.6L10,14.2L17.6,6.6L19,8Z",
            ["status.warning"] = "M1,21H23L12,2ZM13,18H11V16H13ZM13,14H11V10H13Z",
            ["status.error"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M13,17H11V15H13ZM13,13H11V7H13Z",
            ["status.info"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M13,17H11V11H13ZM13,9H11V7H13Z",
            ["status.locked"] = "M18,8H17V6A5,5 0 0,0 7,6V8H6A2,2 0 0,0 4,10V20A2,2 0 0,0 6,22H18A2,2 0 0,0 20,20V10A2,2 0 0,0 18,8M9,6A3,3 0 0,1 15,6V8H9ZM18,20H6V10H18Z",
            ["pq.workspace"] = "M3,5A2,2 0 0,1 5,3H10L12,5H19A2,2 0 0,1 21,7V19A2,2 0 0,1 19,21H5A2,2 0 0,1 3,19ZM5,7V19H19V7Z",
            ["pq.workers"] = "M12,2A4,4 0 0,1 16,6A4,4 0 0,1 12,10A4,4 0 0,1 8,6A4,4 0 0,1 12,2M4,18C4,14.7 7.6,12 12,12C16.4,12 20,14.7 20,18V20H4Z",
            ["pq.terminal"] = "M4,4H20A2,2 0 0,1 22,6V18A2,2 0 0,1 20,20H4A2,2 0 0,1 2,18V6A2,2 0 0,1 4,4M5.5,8.5L9,12L5.5,15.5L7,17L12,12L7,7ZM12,15V17H18V15Z",
            ["pq.inbox"] = "M19,3H5A2,2 0 0,0 3,5V19A2,2 0 0,0 5,21H19A2,2 0 0,0 21,19V5A2,2 0 0,0 19,3M19,15H15A3,3 0 0,1 9,15H5V5H19Z",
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
            ["action.pin"] = "M16,12V4H17V2H7V4H8V12L6,14V16H11.2V22H12.8V16H18V14L16,12Z",
            ["action.hold"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M10,16H8V8H10ZM16,16H14V8H16Z",
            ["action.release"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M10,16.5V7.5L16,12L10,16.5Z",
            ["action.preview"] = "M12,9A3,3 0 0,0 9,12A3,3 0 0,0 12,15A3,3 0 0,0 15,12A3,3 0 0,0 12,9M12,17A5,5 0 0,1 7,12A5,5 0 0,1 12,7A5,5 0 0,1 17,12A5,5 0 0,1 12,17M12,4.5C7,4.5 2.73,7.61 1,12C2.73,16.39 7,19.5 12,19.5C17,19.5 21.27,16.39 23,12C21.27,7.61 17,4.5 12,4.5Z",
            ["action.open"] = "M19,20H5A2,2 0 0,1 3,18V6A2,2 0 0,1 5,4H10L12,6H19A2,2 0 0,1 21,8V18A2,2 0 0,1 19,20M5,8V18H19V8H5Z",
            ["action.console"] = "M4,4H20A2,2 0 0,1 22,6V18A2,2 0 0,1 20,20H4A2,2 0 0,1 2,18V6A2,2 0 0,1 4,4M4,8V18H20V8H4M6,10.5L9.5,13L6,15.5L7,16.8L12,13L7,9.2L6,10.5M12,15H17V16.5H12V15Z",
            ["action.up"] = "M7.4,15.4L6,14L12,8L18,14L16.6,15.4L12,10.8Z",
            ["action.down"] = "M7.4,8.6L12,13.2L16.6,8.6L18,10L12,16L6,10Z",
            ["action.add"] = "M19,13H13V19H11V13H5V11H11V5H13V11H19Z",
            ["action.edit"] = "M3,17.25V21H6.75L17.81,9.94L14.06,6.19ZM20.71,7.04A1,1 0 0,0 20.71,5.63L18.37,3.29A1,1 0 0,0 16.96,3.29L15.13,5.12L18.88,8.87Z",
            ["action.delete"] = "M6,19A2,2 0 0,0 8,21H16A2,2 0 0,0 18,19V7H6ZM8,9H16V19H8ZM15.5,4L14.5,3H9.5L8.5,4H5V6H19V4Z",
            ["action.paste"] = "M19,3H14.82A3,3 0 0,0 9.18,3H5A2,2 0 0,0 3,5V19A2,2 0 0,0 5,21H19A2,2 0 0,0 21,19V5A2,2 0 0,0 19,3M12,3A1,1 0 0,1 13,4A1,1 0 0,1 12,5A1,1 0 0,1 11,4A1,1 0 0,1 12,3M19,19H5V5H7V8H17V5H19Z",
            ["action.attach"] = "M16.5,6V17.5A4,4 0 0,1 8.5,17.5V5A2.5,2.5 0 0,1 13.5,5V15.5A1,1 0 0,1 11.5,15.5V6H10V15.5A2.5,2.5 0 0,0 15,15.5V5A4,4 0 0,0 7,5V17.5A5.5,5.5 0 0,0 18,17.5V6Z",
            ["action.doctor"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M13,17H11V13H7V11H11V7H13V11H17V13H13Z",
            ["action.report"] = "M14,2H6A2,2 0 0,0 4,4V20A2,2 0 0,0 6,22H18A2,2 0 0,0 20,20V8ZM18,20H6V4H13V9H18ZM8,13H16V15H8ZM8,17H13V19H8ZM8,9H11V11H8Z",
            ["action.limits"] = "M12,2A10,10 0 1,0 22,12A10,10 0 0,0 12,2M12,20A8,8 0 1,1 20,12A8,8 0 0,1 12,20M12.5,7H11V13L16.2,16.1L17,14.9L12.5,12.2Z",
            ["action.providers"] = "M4,6H20V8H4ZM4,11H20V13H4ZM4,16H20V18H4Z",
            ["action.routes"] = "M4,5H10V7H4ZM14,5H20V7H14ZM4,11H14V13H4ZM18,11H20V13H18ZM4,17H8V19H4ZM12,17H20V19H12ZM10,4H14V8H10ZM14,10H18V14H14ZM8,16H12V20H8Z",
            ["action.register"] = "M14,10H2V12H14ZM14,6H2V8H14ZM18,14V10H16V14H12V16H16V20H18V16H22V14ZM2,16H10V14H2Z"
        };

        private readonly Dictionary<string, Geometry?> _cache = new Dictionary<string, Geometry?>(StringComparer.Ordinal);
        private readonly object _gate = new object();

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
                if (Paths.TryGetValue(glyphId, out string? data))
                {
                    Geometry parsed = Geometry.Parse(data);
                    PathGeometry path = parsed as PathGeometry ?? PathGeometry.CreateFromGeometry(parsed);
                    PathGeometry clone = path.Clone();
                    clone.FillRule = FillRule.EvenOdd;
                    clone.Freeze();
                    built = clone;
                }

                _cache[glyphId] = built;
                return built;
            }
        }
    }
}
