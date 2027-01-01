// The SQLite that ships with Windows (winsqlite3.dll, FTS5 included): no package, no native file of its own.
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace PQShell.Tickets;

internal sealed class SqliteException : Exception
{
    public SqliteException(string message) : base(message) { }
}

internal sealed class Sqlite : IDisposable
{
    private const string Lib = "winsqlite3";
    private const int Row = 100, Done = 101, OpenReadWriteCreate = 6;
    private static readonly nint Transient = -1;

    [DllImport(Lib)] private static extern int sqlite3_open_v2(byte[] file, out nint db, int flags, nint vfs);
    [DllImport(Lib)] private static extern int sqlite3_close_v2(nint db);
    [DllImport(Lib)] private static extern int sqlite3_prepare_v2(nint db, byte[] sql, int n, out nint st, nint tail);
    [DllImport(Lib)] private static extern int sqlite3_step(nint st);
    [DllImport(Lib)] private static extern int sqlite3_reset(nint st);
    [DllImport(Lib)] private static extern int sqlite3_finalize(nint st);
    [DllImport(Lib)] private static extern int sqlite3_bind_text(nint st, int i, byte[] v, int n, nint d);
    [DllImport(Lib)] private static extern int sqlite3_bind_blob(nint st, int i, byte[] v, int n, nint d);
    [DllImport(Lib)] private static extern int sqlite3_bind_int64(nint st, int i, long v);
    [DllImport(Lib)] private static extern int sqlite3_bind_null(nint st, int i);
    [DllImport(Lib)] private static extern int sqlite3_column_count(nint st);
    [DllImport(Lib)] private static extern int sqlite3_column_type(nint st, int i);
    [DllImport(Lib)] private static extern long sqlite3_column_int64(nint st, int i);
    [DllImport(Lib)] private static extern nint sqlite3_column_blob(nint st, int i);
    [DllImport(Lib)] private static extern int sqlite3_column_bytes(nint st, int i);
    [DllImport(Lib)] private static extern nint sqlite3_errmsg(nint db);
    [DllImport(Lib)] private static extern long sqlite3_last_insert_rowid(nint db);

    private nint _db;
    private readonly Dictionary<string, nint> _cache = new();

    public Sqlite(string path)
    {
        if (sqlite3_open_v2(Z(path), out _db, OpenReadWriteCreate, 0) != 0)
        {
            var message = Error();
            Dispose();
            throw new SqliteException("cannot open " + path + ": " + message);
        }
    }

    public long LastId => sqlite3_last_insert_rowid(_db);

    private static byte[] Z(string s)
    {
        var b = Encoding.UTF8.GetBytes(s);
        Array.Resize(ref b, b.Length + 1);
        return b;
    }

    private string Error() => Marshal.PtrToStringUTF8(sqlite3_errmsg(_db)) ?? "unknown error";

    public List<object?[]> Rows(string sql, params object?[] args)
    {
        if (!_cache.TryGetValue(sql, out var st))
        {
            if (sqlite3_prepare_v2(_db, Z(sql), -1, out st, 0) != 0) throw new SqliteException(Error() + " in " + sql);
            _cache[sql] = st;
        }
        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case null: sqlite3_bind_null(st, i + 1); break;
                case byte[] blob: sqlite3_bind_blob(st, i + 1, blob.Length == 0 ? new byte[1] : blob, blob.Length, Transient); break;
                case string s:
                    var bytes = Encoding.UTF8.GetBytes(s);
                    sqlite3_bind_text(st, i + 1, bytes.Length == 0 ? new byte[1] : bytes, bytes.Length, Transient);
                    break;
                default: sqlite3_bind_int64(st, i + 1, Convert.ToInt64(args[i])); break;
            }
        }
        var rows = new List<object?[]>();
        int rc;
        while ((rc = sqlite3_step(st)) == Row)
        {
            var row = new object?[sqlite3_column_count(st)];
            for (var i = 0; i < row.Length; i++)
            {
                var type = sqlite3_column_type(st, i);
                if (type == 1) row[i] = sqlite3_column_int64(st, i);
                else if (type is 3 or 4)
                {
                    var p = sqlite3_column_blob(st, i);
                    var n = sqlite3_column_bytes(st, i);
                    var b = new byte[n];
                    if (n > 0) Marshal.Copy(p, b, 0, n);
                    row[i] = type == 4 ? b : Encoding.UTF8.GetString(b);
                }
            }
            rows.Add(row);
        }
        var message = rc == Done ? null : Error();
        sqlite3_reset(st);
        if (message != null) throw new SqliteException(message + " in " + sql);
        return rows;
    }

    public void Dispose()
    {
        foreach (var st in _cache.Values) sqlite3_finalize(st);
        _cache.Clear();
        if (_db != 0) sqlite3_close_v2(_db);
        _db = 0;
    }
}
