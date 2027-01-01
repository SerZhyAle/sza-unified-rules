// The store: built from the project files and thrown away whenever it cannot be trusted.
using System;
using System.IO;

namespace PQShell.Tickets;

internal static class Store
{
    private const string SchemaVersion = "4";

    // The parts of the record model: core, attributes, links, events, sections, attachments, aliases.
    private static readonly string[] Schema =
    {
        "create table meta(key text primary key, value text)",
        "create table reported(name text primary key)",
        "create table project(key text primary key, path text, flow text)",
        "create table source(project text, kind text, path text, bom int, tail blob)",
        "create table stamp(project text, path text, size int, mtime int, sha text, primary key(project, path))",
        "create table ticket(key integer primary key, project text not null, ledger text not null, pos int not null, id, name, type, title, status, priority, grade int,"
            + " source, created, updated, status_note, file, key_order text, row blob, lead blob, eol text, file_sha text, file_size int, body_lost int)",
        "create index ticket_project on ticket(project, ledger, pos)",
        "create index ticket_id on ticket(project, id)",
        "create index ticket_name on ticket(name)",
        "create table attr(ticket int, idx int, name text, value text, kind text)",
        "create index attr_ticket on attr(ticket)",
        "create index attr_name on attr(name, kind)",
        "create table link(ticket int, a_project text, a_id text, type text, b_project text, b_id text, was text, since text, released text, source text)",
        "create index link_ticket on link(ticket)",
        "create index link_a on link(a_project, a_id)",
        "create index link_b on link(b_project, b_id)",
        "create table alias(project text, id text, ticket int, kind text, primary key(project, id, kind)) without rowid",
        "create index alias_ticket on alias(ticket)",
        "create table event(ticket int, ts text, actor text, kind text, frm text, too text, note text, source text)",
        "create table section(ticket int, level int, heading text, start int, finish int)",
        "create table attachment(ticket int, path text, size int, sha text, kind text)",
        // The text index and what comes from sources the ledgers do not hold; keyed by project and ticket id (TextIndex.cs).
        "create virtual table fts using fts5(title, note, body, content='', contentless_delete=1, tokenize=\"unicode61 remove_diacritics 2\")",
        "create table doc(id integer primary key, project text, tid text, kind text, path text, stamp text)",
        "create index doc_ticket on doc(project, tid, kind)",
        "create table shipment(project text, tid text, version text, date text)",
        "create index shipment_ticket on shipment(project, tid)",
        "create table audit(project text, tid text, date text, verdict text)",
        "create index audit_ticket on audit(project, tid)",
        "create table pass(project text, tid text, ts text, frm text, too text, actor text, outcome text, minutes text)",
        "create index pass_ticket on pass(project, tid)",
    };

    public static void CheckFts5()
    {
        try
        {
            using var db = new Sqlite(":memory:");
            db.Rows("create virtual table probe using fts5(a, content='', contentless_delete=1)");
        }
        catch (Exception e) when (e is SqliteException or DllNotFoundException or EntryPointNotFoundException)
        {
            throw new InvalidOperationException("this Windows has no usable winsqlite3.dll with FTS5: " + e.Message);
        }
    }

    public static Sqlite Open(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        if (File.Exists(path))
        {
            Sqlite? db = null;
            try
            {
                db = new Sqlite(path);
                Configure(db);
                var check = db.Rows("pragma quick_check(1)");
                var version = db.Rows("select value from meta where key='schemaVersion'");
                if (check.Count == 1 && check[0][0] as string == "ok" && version.Count == 1 && version[0][0] as string == SchemaVersion) return db;
                Console.Error.WriteLine("store: another schema version or damaged, building again");
            }
            catch (SqliteException e)
            {
                Console.Error.WriteLine("store: damaged, building again (" + e.Message + ")");
            }
            db?.Dispose();
            Delete(path);
        }
        var created = new Sqlite(path);
        Configure(created);
        created.Rows("begin immediate");
        foreach (var statement in Schema) created.Rows(statement);
        created.Rows("insert into meta values('schemaVersion', ?)", SchemaVersion);
        created.Rows("commit");
        return created;
    }

    public static void Delete(string path)
    {
        foreach (var suffix in new[] { "", "-wal", "-shm" }) File.Delete(path + suffix);
    }

    private static void Configure(Sqlite db)
    {
        db.Rows("pragma busy_timeout=10000");
        db.Rows("pragma journal_mode=wal");
        // The first index build grows the write-ahead log to tens of MB; without a limit the file keeps that size.
        db.Rows("pragma journal_size_limit=8388608");
        // The store can always be built again, so it does not pay for a flush per commit.
        db.Rows("pragma synchronous=normal");
    }
}
