// A ledger file as rows and columns, and back to the same bytes.
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.Json;

namespace PQShell.Tickets;

internal sealed record Line(byte[] Lead, byte[] Body, string Eol);

internal sealed record LedgerText(bool Bom, List<Line> Lines, byte[] Tail)
{
    /// <summary>Blank lines travel with the row that follows them, or with the end of the file.</summary>
    public static LedgerText Split(byte[] data)
    {
        var bom = data is [0xEF, 0xBB, 0xBF, ..];
        var lines = new List<Line>();
        var start = bom ? 3 : 0;
        var blankFrom = start;
        while (start < data.Length)
        {
            var lf = Array.IndexOf(data, (byte)'\n', start);
            var next = lf < 0 ? data.Length : lf + 1;
            var end = lf < 0 ? data.Length : lf;
            var eol = lf < 0 ? "" : "\n";
            if (lf >= 0 && end > start && data[end - 1] == '\r') { end--; eol = "\r\n"; }
            if (!Blank(data, start, end))
            {
                lines.Add(new Line(data[blankFrom..start], data[start..end], eol));
                blankFrom = next;
            }
            start = next;
        }
        return new LedgerText(bom, lines, data[blankFrom..]);
    }

    private static bool Blank(byte[] data, int from, int to)
    {
        for (var i = from; i < to; i++)
            if (data[i] is not ((byte)' ' or (byte)'\t' or (byte)'\r')) return false;
        return true;
    }
}

internal sealed record Attr(int Index, string Name, string Value, string Kind);

internal static class Columns
{
    /// <summary>Ledger fields that have a column of their own; every other field is an attribute row.</summary>
    public static readonly string[] Core = { "id", "name", "title", "status", "priority", "source", "created", "updated", "statusNote", "file" };

    /// <summary>A string as the ledger writers spell it (ConvertTo-Json -Compress).</summary>
    public static string Quote(string s)
    {
        var b = new StringBuilder(s.Length + 2).Append('"');
        foreach (var c in s)
        {
            switch (c)
            {
                case '"': b.Append("\\\""); break;
                case '\\': b.Append("\\\\"); break;
                case '\b': b.Append("\\b"); break;
                case '\t': b.Append("\\t"); break;
                case '\n': b.Append("\\n"); break;
                case '\f': b.Append("\\f"); break;
                case '\r': b.Append("\\r"); break;
                default:
                    if (c < ' ' || c is '\u0085' or '\u2028' or '\u2029') b.Append("\\u").Append(((int)c).ToString("x4"));
                    else b.Append(c);
                    break;
            }
        }
        return b.Append('"').ToString();
    }

    public static string Encode(object? value) => value switch
    {
        null => "null",
        long n => n.ToString(System.Globalization.CultureInfo.InvariantCulture),
        _ => Quote((string)value),
    };

    /// <summary>The row composed from the columns: key order, core values, attributes.</summary>
    public static byte[] Compose(string keyOrder, object?[] core, IReadOnlyDictionary<int, string> raw)
    {
        using var doc = JsonDocument.Parse(keyOrder);
        var b = new StringBuilder("{");
        var i = 0;
        foreach (var element in doc.RootElement.EnumerateArray())
        {
            var name = element.GetString()!;
            if (i > 0) b.Append(',');
            b.Append(Quote(name)).Append(':');
            if (raw.TryGetValue(i, out var value)) b.Append(value);
            else
            {
                var column = Array.IndexOf(Core, name);
                b.Append(column < 0 ? "null" : Encode(core[column]));
            }
            i++;
        }
        return Encoding.UTF8.GetBytes(b.Append('}').ToString());
    }

    /// <summary>The whole ledger file of one project written from the columns of the store.</summary>
    public static (byte[] File, List<(string? Id, byte[] Body)> Rows) Rebuild(Sqlite db, string project, string ledger)
    {
        var raw = new Dictionary<long, Dictionary<int, string>>();
        foreach (var a in db.Rows("select a.ticket, a.idx, a.value from attr a join ticket t on t.key=a.ticket where t.project=? and t.ledger=? and a.kind<>'header'", project, ledger))
        {
            var key = (long)a[0]!;
            if (!raw.TryGetValue(key, out var values)) raw[key] = values = new Dictionary<int, string>();
            values[(int)(long)a[1]!] = (string)a[2]!;
        }
        var file = new MemoryStream();
        var rows = new List<(string?, byte[])>();
        var source = db.Rows("select bom, tail from source where project=? and kind=?", project, ledger);
        if (source.Count == 1 && (long)source[0][0]! == 1) file.Write(new byte[] { 0xEF, 0xBB, 0xBF });
        var none = new Dictionary<int, string>();
        foreach (var r in db.Rows("select key, key_order, lead, eol, row, id, name, title, status, priority, source, created, updated, status_note, file from ticket where project=? and ledger=? order by pos", project, ledger))
        {
            // A line that is not a JSON object has no columns to be composed from.
            var body = r[1] is string order ? Compose(order, r[5..], raw.GetValueOrDefault((long)r[0]!, none)) : (byte[])r[4]!;
            file.Write((byte[])r[2]!);
            file.Write(body);
            file.Write(Encoding.UTF8.GetBytes((string)r[3]!));
            rows.Add((r[5]?.ToString(), body));
        }
        if (source.Count == 1) file.Write((byte[])source[0][1]!);
        return (file.ToArray(), rows);
    }
}
