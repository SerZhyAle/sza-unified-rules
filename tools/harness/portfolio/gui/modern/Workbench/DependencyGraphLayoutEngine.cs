#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;

namespace PQShell.Modern.Workbench
{
    public readonly struct GraphPoint
    {
        public double X { get; }
        public double Y { get; }

        public GraphPoint(double x, double y)
        {
            X = x;
            Y = y;
        }
    }

    public readonly struct GraphRect
    {
        public double X { get; }
        public double Y { get; }
        public double Width { get; }
        public double Height { get; }

        public GraphRect(double x, double y, double width, double height)
        {
            X = x;
            Y = y;
            Width = width;
            Height = height;
        }

        public double Right => X + Width;
        public double Bottom => Y + Height;
        public double CenterX => X + Width / 2.0;
        public double CenterY => Y + Height / 2.0;

        public bool Contains(double px, double py) => px >= X && px <= Right && py >= Y && py <= Bottom;

        public bool Intersects(GraphRect other) =>
            X < other.Right && Right > other.X && Y < other.Bottom && Bottom > other.Y;
    }

    public sealed class DependencyGraphLayoutOptions
    {
        public double NodeWidth { get; set; } = 232.0;
        public double NodeHeight { get; set; } = 84.0;
        public double LayerGapX { get; set; } = 96.0;
        public double NodeGapY { get; set; } = 24.0;
        public double Padding { get; set; } = 36.0;
    }

    public sealed class DependencyGraphNodeLayout
    {
        public DependencyGraphNode Node { get; init; } = new DependencyGraphNode();
        public int Layer { get; init; }
        public int OrderInLayer { get; init; }
        public GraphRect Bounds { get; init; }
    }

    public sealed class DependencyGraphEdgeLayout
    {
        public DependencyGraphEdge Edge { get; init; } = new DependencyGraphEdge();
        public bool IsBackEdge { get; init; }
        public IReadOnlyList<GraphPoint> Points { get; init; } = Array.Empty<GraphPoint>();
    }

    public sealed class DependencyGraphLayout
    {
        public IReadOnlyList<DependencyGraphNodeLayout> Nodes { get; init; } = Array.Empty<DependencyGraphNodeLayout>();
        public IReadOnlyList<DependencyGraphEdgeLayout> Edges { get; init; } = Array.Empty<DependencyGraphEdgeLayout>();
        public GraphRect ContentBounds { get; init; }
        public int LayerCount { get; init; }

        public DependencyGraphNodeLayout? FindNodeLayout(string? key)
        {
            if (string.IsNullOrWhiteSpace(key)) return null;
            for (int i = 0; i < Nodes.Count; i++)
            {
                if (string.Equals(Nodes[i].Node.Key, key, StringComparison.Ordinal))
                {
                    return Nodes[i];
                }
            }
            return null;
        }

        public DependencyGraphNodeLayout? HitTestNode(double worldX, double worldY)
        {
            for (int i = Nodes.Count - 1; i >= 0; i--)
            {
                if (Nodes[i].Bounds.Contains(worldX, worldY))
                {
                    return Nodes[i];
                }
            }
            return null;
        }
    }

    /// <summary>
    /// Deterministic pure-.NET Sugiyama-style layered layout engine. Breaks cycle back-edges via
    /// deterministic DFS before topological layering so dependency cycles always terminate cleanly.
    /// </summary>
    public static class DependencyGraphLayoutEngine
    {
        public static DependencyGraphLayout ComputeLayout(
            DependencyGraphSnapshot snapshot,
            DependencyGraphLayoutOptions? options = null)
        {
            if (snapshot == null) throw new ArgumentNullException(nameof(snapshot));
            var opt = options ?? new DependencyGraphLayoutOptions();

            if (snapshot.Nodes.Count == 0)
            {
                return new DependencyGraphLayout
                {
                    Nodes = Array.Empty<DependencyGraphNodeLayout>(),
                    Edges = Array.Empty<DependencyGraphEdgeLayout>(),
                    ContentBounds = new GraphRect(0, 0, 0, 0),
                    LayerCount = 0
                };
            }

            var nodes = snapshot.Nodes.OrderBy(n => n.Key, StringComparer.Ordinal).ToList();
            int n = nodes.Count;
            var idxByKey = new Dictionary<string, int>(n, StringComparer.Ordinal);
            for (int i = 0; i < n; i++) idxByKey[nodes[i].Key] = i;

            var allOut = new List<int>[n];
            for (int i = 0; i < n; i++) allOut[i] = new List<int>();
            var activeEdges = new List<DependencyGraphEdge>();
            foreach (DependencyGraphEdge e in snapshot.Edges.OrderBy(e => e.BlockerKey, StringComparer.Ordinal).ThenBy(e => e.DependentKey, StringComparer.Ordinal))
            {
                if (!idxByKey.TryGetValue(e.BlockerKey, out int b) || !idxByKey.TryGetValue(e.DependentKey, out int d)) continue;
                activeEdges.Add(e);
                allOut[b].Add(d);
            }

            // Step 1: Break cycle back-edges via iterative DFS (roots first, then Key asc).
            var backEdgePairs = new HashSet<(int From, int To)>();
            var color = new byte[n]; // 0 = white, 1 = gray (on stack), 2 = black
            var dfsOrder = nodes
                .Select((node, idx) => (node, idx))
                .OrderByDescending(p => p.node.IsChainRoot)
                .ThenBy(p => p.node.DirectBlockers.Count)
                .ThenBy(p => p.node.Key, StringComparer.Ordinal)
                .Select(p => p.idx)
                .ToList();

            foreach (int root in dfsOrder)
            {
                if (color[root] != 0) continue;
                var stack = new Stack<(int Node, int ChildIdx)>();
                color[root] = 1;
                stack.Push((root, 0));

                while (stack.Count > 0)
                {
                    (int u, int ci) = stack.Pop();
                    List<int> outs = allOut[u];
                    if (ci < outs.Count)
                    {
                        stack.Push((u, ci + 1));
                        int v = outs[ci];
                        if (u == v || color[v] == 1)
                        {
                            backEdgePairs.Add((u, v));
                        }
                        else if (color[v] == 0)
                        {
                            color[v] = 1;
                            stack.Push((v, 0));
                        }
                    }
                    else
                    {
                        color[u] = 2;
                    }
                }
            }

            // Step 2: Longest-path layering via Kahn topological sort over the DAG.
            var dagOut = new List<int>[n];
            var dagIn = new List<int>[n];
            var inDegree = new int[n];
            for (int i = 0; i < n; i++)
            {
                dagOut[i] = new List<int>();
                dagIn[i] = new List<int>();
            }
            foreach (DependencyGraphEdge e in activeEdges)
            {
                int b = idxByKey[e.BlockerKey];
                int d = idxByKey[e.DependentKey];
                if (backEdgePairs.Contains((b, d))) continue;
                if (!dagOut[b].Contains(d))
                {
                    dagOut[b].Add(d);
                    dagIn[d].Add(b);
                    inDegree[d]++;
                }
            }

            var layerOf = new int[n];
            var queue = new Queue<int>();
            for (int i = 0; i < n; i++)
            {
                if (inDegree[i] == 0) queue.Enqueue(i);
            }
            while (queue.Count > 0)
            {
                int u = queue.Dequeue();
                foreach (int v in dagOut[u])
                {
                    if (layerOf[v] < layerOf[u] + 1) layerOf[v] = layerOf[u] + 1;
                    inDegree[v]--;
                    if (inDegree[v] == 0) queue.Enqueue(v);
                }
            }

            int layerCount = layerOf.Max() + 1;
            var layers = new List<int>[layerCount];
            for (int l = 0; l < layerCount; l++) layers[l] = new List<int>();
            for (int i = 0; i < n; i++) layers[layerOf[i]].Add(i);

            // Initial deterministic ordering within each layer.
            for (int l = 0; l < layerCount; l++)
            {
                layers[l] = layers[l]
                    .OrderByDescending(i => nodes[i].UnblocksCount)
                    .ThenBy(i => nodes[i].Key, StringComparer.Ordinal)
                    .ToList();
            }

            // Step 3: 2-sweep barycenter crossing minimization.
            var posInLayer = new int[n];
            void RebuildPositions()
            {
                for (int l = 0; l < layerCount; l++)
                {
                    for (int p = 0; p < layers[l].Count; p++) posInLayer[layers[l][p]] = p;
                }
            }

            RebuildPositions();
            for (int sweep = 0; sweep < 2; sweep++)
            {
                for (int l = 1; l < layerCount; l++)
                {
                    layers[l] = layers[l]
                        .OrderBy(v => dagIn[v].Count == 0 ? posInLayer[v] : dagIn[v].Average(u => posInLayer[u]))
                        .ThenBy(v => nodes[v].Key, StringComparer.Ordinal)
                        .ToList();
                    RebuildPositions();
                }
                for (int l = layerCount - 2; l >= 0; l--)
                {
                    layers[l] = layers[l]
                        .OrderBy(u => dagOut[u].Count == 0 ? posInLayer[u] : dagOut[u].Average(v => posInLayer[v]))
                        .ThenBy(u => nodes[u].Key, StringComparer.Ordinal)
                        .ToList();
                    RebuildPositions();
                }
            }

            // Step 4: Non-overlapping coordinate assignment (vertically centered per layer).
            int maxLayerNodes = layers.Max(list => list.Count);
            double maxColHeight = maxLayerNodes * opt.NodeHeight + Math.Max(0, maxLayerNodes - 1) * opt.NodeGapY;

            var nodeLayouts = new DependencyGraphNodeLayout[n];
            double maxRight = opt.Padding;
            double maxBottom = opt.Padding;
            for (int l = 0; l < layerCount; l++)
            {
                List<int> col = layers[l];
                double colHeight = col.Count * opt.NodeHeight + Math.Max(0, col.Count - 1) * opt.NodeGapY;
                double startY = opt.Padding + (maxColHeight - colHeight) / 2.0;
                double x = opt.Padding + l * (opt.NodeWidth + opt.LayerGapX);

                for (int p = 0; p < col.Count; p++)
                {
                    int idx = col[p];
                    double y = startY + p * (opt.NodeHeight + opt.NodeGapY);
                    var rect = new GraphRect(x, y, opt.NodeWidth, opt.NodeHeight);
                    nodeLayouts[idx] = new DependencyGraphNodeLayout
                    {
                        Node = nodes[idx],
                        Layer = l,
                        OrderInLayer = p,
                        Bounds = rect
                    };
                    if (rect.Right > maxRight) maxRight = rect.Right;
                    if (rect.Bottom > maxBottom) maxBottom = rect.Bottom;
                }
            }

            // Step 5: Orthogonal polyline routing for forward edges and overhead detours for back-edges.
            double minTop = opt.Padding;
            var edgeLayouts = new List<DependencyGraphEdgeLayout>(activeEdges.Count);
            var outCountByNode = new int[n];
            var inCountByNode = new int[n];
            foreach (DependencyGraphEdge e in activeEdges)
            {
                outCountByNode[idxByKey[e.BlockerKey]]++;
                inCountByNode[idxByKey[e.DependentKey]]++;
            }
            var outCursor = new int[n];
            var inCursor = new int[n];

            for (int i = 0; i < activeEdges.Count; i++)
            {
                DependencyGraphEdge e = activeEdges[i];
                int b = idxByKey[e.BlockerKey];
                int d = idxByKey[e.DependentKey];
                bool isBack = backEdgePairs.Contains((b, d));
                GraphRect fromRect = nodeLayouts[b].Bounds;
                GraphRect toRect = nodeLayouts[d].Bounds;

                IReadOnlyList<GraphPoint> pts;
                if (isBack || fromRect.Right >= toRect.X)
                {
                    double detourY = Math.Min(fromRect.Y, toRect.Y) - 18.0 - (i % 3) * 8.0;
                    if (detourY < minTop) minTop = detourY;
                    pts = new[]
                    {
                        new GraphPoint(fromRect.CenterX, fromRect.Y),
                        new GraphPoint(fromRect.CenterX, detourY),
                        new GraphPoint(toRect.CenterX, detourY),
                        new GraphPoint(toRect.CenterX, toRect.Y)
                    };
                }
                else
                {
                    double outSlot = ComputePortY(fromRect, outCursor[b]++, outCountByNode[b]);
                    double inSlot = ComputePortY(toRect, inCursor[d]++, inCountByNode[d]);
                    double midX = (fromRect.Right + toRect.X) / 2.0;
                    pts = new[]
                    {
                        new GraphPoint(fromRect.Right, outSlot),
                        new GraphPoint(midX, outSlot),
                        new GraphPoint(midX, inSlot),
                        new GraphPoint(toRect.X, inSlot)
                    };
                }

                edgeLayouts.Add(new DependencyGraphEdgeLayout
                {
                    Edge = e,
                    IsBackEdge = isBack,
                    Points = pts
                });
            }

            double originY = Math.Min(0.0, minTop - 16.0);
            var contentBounds = new GraphRect(
                0.0,
                originY,
                maxRight + opt.Padding,
                (maxBottom + opt.Padding) - originY);

            return new DependencyGraphLayout
            {
                Nodes = nodeLayouts,
                Edges = edgeLayouts,
                ContentBounds = contentBounds,
                LayerCount = layerCount
            };
        }

        private static double ComputePortY(GraphRect rect, int index, int total)
        {
            if (total <= 1) return rect.CenterY;
            double usable = Math.Max(12.0, rect.Height - 24.0);
            double step = usable / (total - 1);
            return rect.Y + 12.0 + index * step;
        }
    }

    /// <summary>
    /// Pure-.NET zoom/pan/fit viewport math for the dependency graph canvas.
    /// </summary>
    public sealed class DependencyGraphViewportController
    {
        public const double MinZoom = 0.2;
        public const double MaxZoom = 2.5;
        public const double DefaultZoom = 1.0;

        public double Zoom { get; private set; } = DefaultZoom;
        public double PanX { get; private set; }
        public double PanY { get; private set; }
        public double ViewportWidth { get; private set; } = 960.0;
        public double ViewportHeight { get; private set; } = 540.0;

        public void SetViewportSize(double width, double height)
        {
            ViewportWidth = Math.Max(1.0, width);
            ViewportHeight = Math.Max(1.0, height);
        }

        public GraphPoint ScreenToWorld(double screenX, double screenY)
        {
            return new GraphPoint((screenX - PanX) / Zoom, (screenY - PanY) / Zoom);
        }

        public GraphPoint WorldToScreen(double worldX, double worldY)
        {
            return new GraphPoint(worldX * Zoom + PanX, worldY * Zoom + PanY);
        }

        public void ZoomAt(double factor, double screenX, double screenY)
        {
            if (double.IsNaN(factor) || double.IsInfinity(factor) || factor <= 0) return;
            GraphPoint anchor = ScreenToWorld(screenX, screenY);
            Zoom = Math.Clamp(Zoom * factor, MinZoom, MaxZoom);
            PanX = screenX - anchor.X * Zoom;
            PanY = screenY - anchor.Y * Zoom;
        }

        public void ZoomIn(double factor = 1.15) => ZoomAt(factor, ViewportWidth / 2.0, ViewportHeight / 2.0);
        public void ZoomOut(double factor = 1.15) => ZoomAt(1.0 / factor, ViewportWidth / 2.0, ViewportHeight / 2.0);

        public void SetActualSize()
        {
            ZoomAt(DefaultZoom / Zoom, ViewportWidth / 2.0, ViewportHeight / 2.0);
        }

        public void PanBy(double deltaScreenX, double deltaScreenY)
        {
            PanX += deltaScreenX;
            PanY += deltaScreenY;
        }

        public void FitToGraph(DependencyGraphLayout layout, double margin = 24.0)
        {
            if (layout == null || layout.Nodes.Count == 0 || layout.ContentBounds.Width <= 0 || layout.ContentBounds.Height <= 0)
            {
                Zoom = DefaultZoom;
                PanX = 0.0;
                PanY = 0.0;
                return;
            }

            double availW = Math.Max(40.0, ViewportWidth - margin * 2.0);
            double availH = Math.Max(40.0, ViewportHeight - margin * 2.0);
            double scaleX = availW / layout.ContentBounds.Width;
            double scaleY = availH / layout.ContentBounds.Height;
            Zoom = Math.Clamp(Math.Min(scaleX, scaleY), MinZoom, Math.Min(MaxZoom, 1.25));

            double drawnW = layout.ContentBounds.Width * Zoom;
            double drawnH = layout.ContentBounds.Height * Zoom;
            PanX = (ViewportWidth - drawnW) / 2.0 - layout.ContentBounds.X * Zoom;
            PanY = (ViewportHeight - drawnH) / 2.0 - layout.ContentBounds.Y * Zoom;
        }

        public void ResetZoom(DependencyGraphLayout layout)
        {
            Zoom = DefaultZoom;
            if (layout == null || layout.Nodes.Count == 0)
            {
                PanX = 0.0;
                PanY = 0.0;
                return;
            }
            PanX = 16.0 - layout.ContentBounds.X;
            PanY = 16.0 - layout.ContentBounds.Y;
        }

        public void CenterOnNode(DependencyGraphNodeLayout nodeLayout)
        {
            if (nodeLayout == null) return;
            PanX = ViewportWidth / 2.0 - nodeLayout.Bounds.CenterX * Zoom;
            PanY = ViewportHeight / 2.0 - nodeLayout.Bounds.CenterY * Zoom;
        }
    }
}
