"""Count own-program vs system-tool shell and direct filedo MCP calls across all portfolio agents.

Reads shell/command tool calls and direct filedo MCP tool calls from session
transcripts of Claude Code, Codex, Gemini/Antigravity (CLI and GUI), Vibe,
Copilot, Cline and ZCode over a date window, loads step-family rules from
tools/own-programs-families.json, and reports own-program adoption by step kind,
agent and project (including MCP counts and share), along with hard failure
rates, elapsed timing (median/p90), throwaway scripts, fallback-reason
compliance (OWN_PROGRAMS_FIRST.md section 1 item 2), calls that used the
fallback marker, placebo split, and
optional baseline comparison (CANONR-0427, CANONR-0485, CANONR-0486, CANONR-1110).

Usage:
    python tools/count-own-programs.py [--days 7] [--since YYYY-MM-DD]
                                       [--until YYYY-MM-DD] [--home <dir>]
                                       [--agents claude,codex,...]
                                       [--families <json>]
                                       [--placebo-split YYYY-MM-DD[THH:MM]]
                                       [--baseline <adoption.json>]
                                       [--out <json>] [--write-portfolio]
                                       [--json]

Exit codes: 0 report written; 2 invalid arguments, missing home, or bad input file.
"""
import argparse
import datetime
import importlib.util
import json
import os
import re
import sys

ALL_AGENTS = ("claude", "codex", "gemini", "vibe", "copilot", "cline", "zcode")
SESSION_KINDS = ("interactive", "robot")
ROBOT_PROMPT_RE = re.compile(
    r"(?:SZA_PASS_LEASE|Your ticket lease for \S+ is already reserved|You have no slash commands\.|Read the prepared ticket context at\s+\")",
    re.IGNORECASE,
)
CLAUDE_ROBOT_ENTRYPOINTS = frozenset(("sdk-cli",))
CLAUDE_INTERACTIVE_ENTRYPOINTS = frozenset(("cli", "claude-vscode", "claude-desktop"))


def _load_filedo_cli():
    mod = sys.modules.get("sza_filedo_cli")
    if mod is not None:
        return mod
    helper = os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib", "filedo_cli.py")
    if not os.path.isfile(helper):
        return None
    spec = importlib.util.spec_from_file_location("sza_filedo_cli", helper)
    if spec is None or spec.loader is None:
        return None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["sza_filedo_cli"] = mod
    spec.loader.exec_module(mod)
    return mod


def _fd_read_text(path, encoding="utf-8-sig"):
    fd = _load_filedo_cli()
    if fd is not None:
        return fd.read_text(path, encoding=encoding)
    with open(path, "r", encoding=encoding) as fh:
        return fh.read()


def _fd_mkdir(path):
    fd = _load_filedo_cli()
    if fd is not None:
        fd.mkdir(path, permanent=True)
        return
    os.makedirs(path, exist_ok=True)


def _fd_write_text_atomic(path, content):
    fd = _load_filedo_cli()
    if fd is not None:
        fd.write_text(path, content, replace=True, encoding="utf-8", newline="\n", atomic=True)
        return
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(content)
    os.replace(tmp, path)
_HEAD = r"(?:^|[;&|\n(]\s*|-(?:c|command)\s+['\"]\s*)"

CODEX_CMD_RE = re.compile(r"""cmd\s*:\s*(?:"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)')""")
EXIT_CODE_RE = re.compile(r"(?im)(?:^|\b)(?:exit\s+code|process\s+exited\s+with\s+code)[:\s]+(\d+)\b")
DEFAULT_FILEDO_MCP_TOOL_MAP = {
    "copy": "copy",
    "checksum": "compare_hash",
    "compare": "compare_hash",
    "list": "list_size",
    "sizes": "list_size",
    "delete": "delete_move",
    "move": "delete_move",
    "undo": "delete_move",
    "find_text": "text_ops",
    "read_text": "text_ops",
    "replace_text": "text_ops",
    "wait": "wait_poll",
    "processes": "sys_query",
    "past": "sys_query",
    "file_info": "file_ops",
    "exists": "file_ops",
}
MCP_SERVER_FALLBACK_RE = re.compile(r'["\']?(?:ServerName|server_name|serverName)["\']?\s*:\s*"((?:[^"\\]|\\.)*)"')
MCP_TOOL_FALLBACK_RE = re.compile(r'["\']?(?:ToolName|tool_name|toolName)["\']?\s*:\s*"((?:[^"\\]|\\.)*)"')


def default_families_path():
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), "own-programs-families.json")


def load_families_config(path):
    """Load and validate the shared canon family table JSON."""
    try:
        data = json.loads(_fd_read_text(path, encoding="utf-8-sig"))
    except (OSError, ValueError, TypeError) as exc:
        raise ValueError(f"cannot load families table '{path}': {exc}") from exc
    if not isinstance(data, dict) or not isinstance(data.get("families"), list):
        raise ValueError(f"invalid families table '{path}': missing 'families' array")

    step_kinds = []
    own_patterns = {}
    bypass_specs = {}
    mcp_tool_map = {}
    explicit_mcp_families = set()
    for fam in data["families"]:
        if not isinstance(fam, dict) or not fam.get("id"):
            raise ValueError(f"invalid family entry in '{path}'")
        fid = str(fam["id"])
        step_kinds.append(fid)
        if fam.get("ownPattern"):
            own_patterns[fid] = re.compile(fam["ownPattern"])
        if "mcpTools" in fam and isinstance(fam.get("mcpTools"), list):
            explicit_mcp_families.add(fid)
            for tool in fam["mcpTools"]:
                if isinstance(tool, str) and tool.strip():
                    mcp_tool_map[tool.strip().lower()] = fid

        head_regexes = []
        if fam.get("bypassHeads"):
            alts = "|".join(re.escape(h) for h in fam["bypassHeads"])
            head_regexes.append(re.compile(rf"(?i){_HEAD}(?:{alts})(?:\.exe)?(?:\s|$)"))
        if fam.get("bypassHeadsRequireArg"):
            alts = "|".join(re.escape(h) for h in fam["bypassHeadsRequireArg"])
            head_regexes.append(re.compile(rf"(?i){_HEAD}(?:{alts})(?:\.exe)?\s+"))

        conditionals = []
        for cond in fam.get("bypassConditional") or []:
            c_heads = "|".join(re.escape(h) for h in (cond.get("heads") or []))
            if not c_heads:
                continue
            head_rx = re.compile(rf"(?i){_HEAD}(?:{c_heads})(?:\.exe)?(?=\s|$)([^;&|\n]*)")
            if cond.get("regex"):
                cond_rxs = [re.compile(cond["regex"])]
            elif cond.get("allRegex"):
                cond_rxs = [re.compile(p) for p in cond["allRegex"]]
            else:
                cond_rxs = []
            conditionals.append((head_rx, cond_rxs))

        extra_regexes = [re.compile(p) for p in (fam.get("bypassPatterns") or [])]
        extra_regexes.extend(re.compile(p) for p in (fam.get("counterExtraRegex") or []))
        bypass_specs[fid] = {
            "program": fam.get("program", "filedo"),
            "headRegexes": head_regexes,
            "conditionals": conditionals,
            "extraRegexes": extra_regexes,
            "excludeRx": re.compile(fam["bypassExcludeRegex"]) if fam.get("bypassExcludeRegex") else None,
        }

    reason_pat = data.get("fallbackReasonPattern")
    fallback_rx = re.compile(reason_pat) if reason_pat else None

    ts_cfg = data.get("throwawayScript") or {}
    throwaway = {
        "extensions": tuple(e.lower() for e in (ts_cfg.get("extensions") or ())),
        "pathFragments": tuple(f.lower() for f in (ts_cfg.get("pathFragments") or ())),
        "replaceRx": re.compile(ts_cfg["replacePattern"]) if ts_cfg.get("replacePattern") else None,
        "ioRx": re.compile(ts_cfg["ioPattern"]) if ts_cfg.get("ioPattern") else None,
    }

    step_kinds_set = set(step_kinds)
    for tool_name, fid in DEFAULT_FILEDO_MCP_TOOL_MAP.items():
        if fid in step_kinds_set and fid not in explicit_mcp_families and tool_name not in mcp_tool_map:
            mcp_tool_map[tool_name] = fid

    return {
        "stepKinds": tuple(step_kinds),
        "ownPatterns": own_patterns,
        "bypassSpecs": bypass_specs,
        "mcpToolMap": mcp_tool_map,
        "fallbackRx": fallback_rx,
        "throwaway": throwaway,
    }


def parse_date(value):
    try:
        return datetime.datetime.strptime(value, "%Y-%m-%d").date()
    except ValueError:
        return None


def parse_datetime_local(value):
    for fmt in ("%Y-%m-%dT%H:%M", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            dt = datetime.datetime.strptime(value, fmt)
            return dt
        except ValueError:
            continue
    return None


def parse_iso_timestamp(ts_str):
    if not ts_str or not isinstance(ts_str, str):
        return None
    s = ts_str.strip()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        dt = datetime.datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt.astimezone(datetime.timezone.utc)
    except ValueError:
        return None


def parse_args(argv):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--days", type=int, default=7, help="Lookback window in days when --since is omitted (default 7).")
    p.add_argument("--since", default=None, help="Inclusive YYYY-MM-DD lower bound.")
    p.add_argument("--until", default=None, help="Inclusive YYYY-MM-DD upper bound.")
    p.add_argument("--home", default=None, help="User home directory (default: current user's home).")
    p.add_argument("--agents", default=None, help="Comma-separated agent list to scan.")
    p.add_argument(
        "--session-kind",
        choices=("all", "interactive", "robot"),
        default="all",
        help="Filter report to interactive chats, robot passes, or all sessions (default: all).",
    )
    p.add_argument("--families", default=None, help="Path to own-programs-families.json.")
    p.add_argument("--placebo-split", default=None, help="Split timestamp YYYY-MM-DD[THH:MM] inside the window.")
    p.add_argument("--baseline", default=None, help="Earlier JSON report path for baseline comparison.")
    p.add_argument("--out", default=None, help="Write JSON report atomically to this file.")
    p.add_argument("--write-portfolio", action="store_true", help="Write dated snapshot to portfolio root.")
    p.add_argument("--json", action="store_true", dest="as_json", help="Emit JSON instead of text tables.")
    return p.parse_args(argv)


def in_window(ts_str, since_str, until_str):
    if not ts_str or not isinstance(ts_str, str):
        return True
    day = ts_str[:10]
    if len(day) == 10 and day[4] == "-" and day[7] == "-":
        if since_str and day < since_str:
            return False
        if until_str and day > until_str:
            return False
    return True


def iter_jsonl_files(root, since_epoch, filename_filter=None, max_depth=None):
    if not os.path.isdir(root):
        return
    fd = _load_filedo_cli()
    if fd is not None:
        pattern = filename_filter if filename_filter is not None else "*.jsonl"
        candidates = (str(p) for p in fd.list_files(root, name=pattern, recurse=True, max_depth=max_depth))
    else:
        root_depth = root.rstrip("\\/").count(os.sep)

        def _walk():
            for dirpath, dirnames, filenames in os.walk(root):
                if max_depth is not None:
                    depth = dirpath.rstrip("\\/").count(os.sep) - root_depth
                    if depth >= max_depth:
                        dirnames[:] = []
                for fn in filenames:
                    yield os.path.join(dirpath, fn)

        candidates = _walk()

    for full in candidates:
        fn = os.path.basename(full)
        if filename_filter is not None:
            if fn != filename_filter:
                continue
        elif not fn.endswith(".jsonl"):
            continue
        if since_epoch is not None:
            try:
                if os.path.getmtime(full) < since_epoch:
                    continue
            except OSError:
                continue
        yield full


def safe_json_loads(text):
    if not text:
        return None
    try:
        return json.loads(text)
    except (ValueError, TypeError):
        return None


def normalize_project_label(raw):
    if not raw:
        return "(unknown)"
    if raw.lower().startswith("c--users-"):
        return "(scratch)"
    m = re.match(r"^[A-Za-z]--(?:(?:WINDOWS|WEB|ANDROID|MIX)-)?(.+)$", raw, re.IGNORECASE)
    if m:
        return m.group(1)
    return raw


def project_from_cwd(cwd, fallback):
    if isinstance(cwd, str) and cwd.strip():
        clean = cwd.strip().rstrip("\\/")
        base = os.path.basename(clean)
        if base:
            return normalize_project_label(base)
    return fallback


def is_throwaway_script(file_path, body, throwaway_cfg):
    if not isinstance(file_path, str) or not file_path:
        return False, False
    ext = os.path.splitext(file_path)[1].lower()
    if ext not in throwaway_cfg["extensions"]:
        return False, False
    norm = file_path.replace("\\", "/").lower()
    if not any(frag in norm for frag in throwaway_cfg["pathFragments"]):
        return False, False
    text_edit = False
    if isinstance(body, str) and body:
        rrx = throwaway_cfg["replaceRx"]
        irx = throwaway_cfg["ioRx"]
        if rrx and irx and rrx.search(body) and irx.search(body):
            text_edit = True
    return True, text_edit


def classify_command(cmd, cfg):
    """Return (own_kinds, bypass_kinds) sets for one shell command."""
    own = set()
    for kind, rx in cfg["ownPatterns"].items():
        if rx.search(cmd):
            own.add(kind)
    bypass = set()
    if not own:
        for kind, spec in cfg["bypassSpecs"].items():
            matched = any(rx.search(cmd) for rx in spec["headRegexes"])
            if not matched:
                for head_rx, cond_rxs in spec["conditionals"]:
                    for m in head_rx.finditer(cmd):
                        tail = " " + m.group(1)
                        if all(crx.search(tail) for crx in cond_rxs):
                            matched = True
                            break
                    if matched:
                        break
            if not matched:
                matched = any(rx.search(cmd) for rx in spec["extraRegexes"])
            if matched and spec.get("excludeRx") is not None and spec["excludeRx"].search(cmd):
                matched = False
            if matched:
                bypass.add(kind)
    return own, bypass


def classify_mcp_tool(tool_name, cfg):
    """Return tuple of own step-family id(s) for a direct filedo MCP tool name."""
    key = (tool_name or "").strip().lower()
    if not key:
        return ()
    fid = cfg.get("mcpToolMap", {}).get(key)
    if fid:
        return (fid,)
    if "file_ops" in cfg.get("stepKinds", ()):
        return ("file_ops",)
    return ()


def parse_claude_mcp_filedo(tool_name):
    """Return lowercase filedo MCP function name for mcp__<server>__<func>, else None."""
    if not isinstance(tool_name, str) or not tool_name.startswith("mcp__"):
        return None
    rest = tool_name[5:]
    if "__" not in rest:
        return None
    server, func = rest.split("__", 1)
    if "filedo" not in server.lower():
        return None
    func_clean = func.strip().lower()
    return func_clean or None


def _parse_json_object(raw):
    val = raw
    for _ in range(2):
        if isinstance(val, dict):
            return val
        if isinstance(val, str):
            val = safe_json_loads(val)
        else:
            break
    return val if isinstance(val, dict) else None


def parse_antigravity_mcp_filedo(tc):
    """Return (tool_name, cwd_hint) for Antigravity call_mcp_tool targeting filedo, else (None, None)."""
    if not isinstance(tc, dict) or tc.get("name") != "call_mcp_tool":
        return None, None
    raw_args = tc.get("args") if tc.get("args") is not None else tc.get("arguments")
    parsed = _parse_json_object(raw_args)
    if isinstance(parsed, dict):
        server = _decode_json_quoted(
            parsed.get("ServerName") or parsed.get("server_name") or parsed.get("serverName") or ""
        )
        tool = _decode_json_quoted(
            parsed.get("ToolName") or parsed.get("tool_name") or parsed.get("toolName") or ""
        )
        cwd_hint = _decode_json_quoted(parsed.get("Cwd") or parsed.get("cwd") or "")
        if isinstance(server, str) and "filedo" in server.lower() and isinstance(tool, str) and tool.strip():
            return tool.strip().lower(), (cwd_hint if isinstance(cwd_hint, str) else "")
        return None, None
    if isinstance(raw_args, str):
        text = _decode_json_quoted(raw_args)
        if not isinstance(text, str):
            return None, None
        ms = MCP_SERVER_FALLBACK_RE.search(text)
        mt = MCP_TOOL_FALLBACK_RE.search(text)
        if ms and mt:
            s_raw = safe_json_loads(f'"{ms.group(1)}"')
            t_raw = safe_json_loads(f'"{mt.group(1)}"')
            server = _decode_json_quoted(s_raw if isinstance(s_raw, str) else ms.group(1))
            tool = _decode_json_quoted(t_raw if isinstance(t_raw, str) else mt.group(1))
            if isinstance(server, str) and "filedo" in server.lower() and isinstance(tool, str) and tool.strip():
                return tool.strip().lower(), ""
    return None, None


def has_fallback_reason(text, cfg):
    rx = cfg["fallbackRx"]
    if not rx or not text:
        return False
    return bool(rx.search(text))


FALLBACK_ENV_RE = re.compile(
    r"(?i)(?:^|[;\s&|])(?:\$env:)?SZA_OWN_PROGRAMS_FALLBACK\s*=\s*['\"]?([\w-]+)['\"]?(?=\s|;|$)"
)
FALLBACK_COMMENT_RE = re.compile(r"(?im)(?:^|(?<=\s))#\s*(?:filedo|cyrflip|fallback)\s*:[^\n]*")
QUOTED_RE = re.compile(r"'[^'\n]*'|\"[^\"\n]*\"")
FALLBACK_REASONS = ("no-command", "refused", "not-running")


def fallback_marker(cmd, cfg):
    """None when the command carries no fallback marker, else True if it states a reason."""
    # A quoted assignment value is kept; any other quoted text is data, not a marker.
    text = re.sub(r"(SZA_OWN_PROGRAMS_FALLBACK\s*=\s*)['\"]([\w-]+)['\"]", r"\1\2", cmd)
    text = QUOTED_RE.sub(" ", text)
    values = [m.group(1).lower() for m in FALLBACK_ENV_RE.finditer(text)]
    comments = [m.group(0) for m in FALLBACK_COMMENT_RE.finditer(text)]
    if not values and not comments:
        return None
    return any(v in FALLBACK_REASONS for v in values) or any(has_fallback_reason(c, cfg) for c in comments)


def content_to_text(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for x in content:
            if isinstance(x, dict) and isinstance(x.get("text"), str):
                parts.append(x["text"])
        return "\n".join(parts)
    return ""


def parse_exit_code(text, is_err):
    if text:
        m = EXIT_CODE_RE.search(text)
        if m:
            try:
                return int(m.group(1))
            except ValueError:
                pass
    return -1 if is_err else 0


def _is_robot_text(text):
    return bool(text and ROBOT_PROMPT_RE.search(text))


def _decode_json_quoted(value):
    if isinstance(value, str) and value.startswith('"') and value.endswith('"') and len(value) >= 2:
        try:
            decoded = json.loads(value)
            if isinstance(decoded, str):
                return decoded
        except (ValueError, TypeError):
            pass
    return value.strip('"') if isinstance(value, str) else value


def detect_session_kind(path, agent):
    """Classify a session transcript as 'robot' (pq/headless pass) or 'interactive'."""
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for idx, line in enumerate(fh):
                if idx >= 60:
                    break
                obj = safe_json_loads(line)
                if not isinstance(obj, dict):
                    continue
                if agent == "claude":
                    ep = str(obj.get("entrypoint") or "").strip().lower()
                    if ep in CLAUDE_ROBOT_ENTRYPOINTS:
                        return "robot"
                    if obj.get("type") == "user" and isinstance(obj.get("message"), dict):
                        txt = content_to_text(obj["message"].get("content"))
                        if _is_robot_text(txt):
                            return "robot"
                        if ep in CLAUDE_INTERACTIVE_ENTRYPOINTS or txt.strip():
                            return "interactive"
                elif agent == "codex":
                    pl = obj.get("payload") if obj.get("type") == "response_item" else None
                    if isinstance(pl, dict) and pl.get("type") == "message" and pl.get("role") == "user":
                        txt = content_to_text(pl.get("content"))
                        if txt.strip() and "<environment_context>" not in txt and not txt.lstrip().startswith("# AGENTS.md"):
                            return "robot" if _is_robot_text(txt) else "interactive"
                elif agent == "copilot":
                    if obj.get("type") == "user.message" and isinstance(obj.get("data"), dict):
                        txt = str(obj["data"].get("content") or "")
                        if txt.strip():
                            return "robot" if _is_robot_text(txt) else "interactive"
                elif obj.get("type") in ("USER_INPUT", "user") or obj.get("role") == "user":
                    txt = obj.get("text") or content_to_text(obj.get("content"))
                    if isinstance(txt, str) and txt.strip():
                        return "robot" if _is_robot_text(txt) else "interactive"
    except OSError:
        return "interactive"
    return "interactive"


class Collector:
    """Aggregates deduplicated shell calls, failures, timings, scripts, and reasons."""

    def __init__(self, cfg, agents, session_kind_filter="all"):
        self.cfg = cfg
        self.session_kind_filter = None if session_kind_filter == "all" else session_kind_filter
        self.seen_ids = set()
        self.duplicate_calls = 0
        self.records = []
        self.throwaway_total = 0
        self.throwaway_text_edit = 0
        self.throwaway_by_project = {}
        self.agent_shell_calls = {a: 0 for a in agents}
        self.agent_mcp_calls = {a: 0 for a in agents}
        self.sessions_by_kind = {k: 0 for k in SESSION_KINDS}
        self.sessions_by_agent_kind = {a: {k: 0 for k in SESSION_KINDS} for a in agents}
        self.pending = {}
        self.pending_reason_records = []

    def accepts_session(self, session_kind):
        return self.session_kind_filter is None or session_kind == self.session_kind_filter

    def record_session(self, agent, session_kind):
        if session_kind not in SESSION_KINDS:
            session_kind = "interactive"
        if not self.accepts_session(session_kind):
            return
        self.sessions_by_kind[session_kind] += 1
        if agent in self.sessions_by_agent_kind:
            self.sessions_by_agent_kind[agent][session_kind] += 1

    def claim_id(self, call_id):
        if call_id and isinstance(call_id, str):
            if call_id in self.seen_ids:
                self.duplicate_calls += 1
                return False
            self.seen_ids.add(call_id)
        return True

    def record_throwaway(self, project, text_edit, session_kind="interactive"):
        if not self.accepts_session(session_kind):
            return
        self.throwaway_total += 1
        if text_edit:
            self.throwaway_text_edit += 1
        row = self.throwaway_by_project.setdefault(project, {"total": 0, "textEditOnly": 0})
        row["total"] += 1
        if text_edit:
            row["textEditOnly"] += 1

    def record_shell(self, agent, project, tier, ts_dt, cmd, pre_text, call_id=None, session_kind="interactive"):
        if session_kind not in SESSION_KINDS:
            session_kind = "interactive"
        if not self.accepts_session(session_kind):
            return
        self.agent_shell_calls[agent] += 1
        own_k, bypass_k = classify_command(cmd, self.cfg)
        reason_ok = False
        if bypass_k and not own_k:
            combined = f"{pre_text}\n{cmd}" if pre_text else cmd
            reason_ok = has_fallback_reason(combined, self.cfg)
        rec = {
            "agent": agent,
            "project": project,
            "tier": tier,
            "sessionKind": session_kind,
            "channel": "shell",
            "ts": ts_dt,
            "own": tuple(sorted(own_k)),
            "bypass": tuple(sorted(bypass_k)),
            "reasonPresent": reason_ok,
            "marker": fallback_marker(cmd, self.cfg),
            "isErr": False,
            "exitCode": 0,
            "elapsedMs": None,
        }
        self.records.append(rec)
        if call_id:
            self.pending[(agent, call_id)] = rec
        if bypass_k and not own_k and not reason_ok:
            self.pending_reason_records.append(rec)

    def record_mcp(self, agent, project, tier, ts_dt, tool_name, call_id=None, session_kind="interactive"):
        if session_kind not in SESSION_KINDS:
            session_kind = "interactive"
        if not self.accepts_session(session_kind):
            return
        self.agent_mcp_calls[agent] += 1
        own_k = classify_mcp_tool(tool_name, self.cfg)
        rec = {
            "agent": agent,
            "project": project,
            "tier": tier,
            "sessionKind": session_kind,
            "channel": "mcp",
            "ts": ts_dt,
            "own": own_k,
            "bypass": (),
            "reasonPresent": False,
            "marker": None,
            "isErr": False,
            "exitCode": 0,
            "elapsedMs": None,
        }
        self.records.append(rec)
        if call_id:
            self.pending[(agent, call_id)] = rec

    def apply_post_text(self, text):
        if not text or not self.pending_reason_records:
            return
        if has_fallback_reason(text, self.cfg):
            for rec in self.pending_reason_records:
                rec["reasonPresent"] = True
            self.pending_reason_records.clear()

    def clear_post_reason_window(self):
        self.pending_reason_records.clear()

    def resolve_result(self, agent, call_id, ts_dt, is_err, exit_code):
        if not call_id:
            return
        rec = self.pending.pop((agent, call_id), None)
        if rec is None:
            return
        rec["isErr"] = bool(is_err)
        rec["exitCode"] = exit_code
        if ts_dt is not None and rec["ts"] is not None:
            ms = (ts_dt - rec["ts"]).total_seconds() * 1000.0
            if ms >= 0:
                rec["elapsedMs"] = ms


def scan_claude(home, since_str, until_str, since_epoch, collector):
    root = os.path.join(home, ".claude", "projects")
    if not os.path.isdir(root):
        return
    root_trim = root.rstrip("\\/")
    for path in iter_jsonl_files(root, since_epoch):
        rel = path[len(root_trim):].lstrip("\\/").replace("\\", "/")
        folder = rel.split("/", 1)[0] if "/" in rel else os.path.basename(root_trim)
        project = normalize_project_label(folder)
        tier = "subagent" if "/subagents/" in rel else "main"
        session_kind = detect_session_kind(path, "claude")
        if tier == "main":
            collector.record_session("claude", session_kind)
        if not collector.accepts_session(session_kind):
            continue
        turn_texts = []
        collector.clear_post_reason_window()
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if '"tool_use"' not in line and '"tool_result"' not in line and '"text"' not in line and '"user"' not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    ts_str = obj.get("timestamp")
                    if not in_window(ts_str, since_str, until_str):
                        continue
                    ts_dt = parse_iso_timestamp(ts_str)
                    rtype = obj.get("type")
                    msg = obj.get("message")
                    if not isinstance(msg, dict):
                        continue
                    content = msg.get("content")
                    if rtype == "user" and isinstance(content, str):
                        turn_texts.clear()
                        collector.clear_post_reason_window()
                        continue
                    if not isinstance(content, list):
                        continue

                    if rtype == "user" or any(isinstance(i, dict) and i.get("type") == "tool_result" for i in content):
                        has_tool_result = False
                        for item in content:
                            if not isinstance(item, dict):
                                continue
                            if item.get("type") == "tool_result":
                                has_tool_result = True
                                tid = item.get("tool_use_id")
                                is_err = bool(item.get("is_error"))
                                txt = content_to_text(item.get("content"))
                                code = parse_exit_code(txt, is_err)
                                collector.resolve_result("claude", tid, ts_dt, is_err, code)
                        if not has_tool_result:
                            turn_texts.clear()
                            collector.clear_post_reason_window()
                        continue

                    msg_texts = [
                        item.get("text", "")
                        for item in content
                        if isinstance(item, dict) and item.get("type") == "text" and isinstance(item.get("text"), str)
                    ]
                    joined_msg_text = "\n".join(msg_texts)
                    if joined_msg_text:
                        collector.apply_post_text(joined_msg_text)

                    pre_text = "\n".join(turn_texts[-8:] + msg_texts)
                    for item in content:
                        if not isinstance(item, dict) or item.get("type") != "tool_use":
                            continue
                        name = item.get("name")
                        call_id = item.get("id")
                        if name in ("Bash", "PowerShell"):
                            if not collector.claim_id(call_id):
                                continue
                            inp = item.get("input") or {}
                            cmd = inp.get("command")
                            if isinstance(cmd, str) and cmd.strip():
                                collector.record_shell("claude", project, tier, ts_dt, cmd, pre_text, call_id, session_kind)
                        elif name in ("Write", "write_file", "create_file"):
                            if not collector.claim_id(call_id):
                                continue
                            inp = item.get("input") or {}
                            fp = inp.get("file_path") or inp.get("path")
                            body = inp.get("content")
                            is_ts, is_te = is_throwaway_script(fp, body, collector.cfg["throwaway"])
                            if is_ts:
                                collector.record_throwaway(project, is_te, session_kind)
                        else:
                            mcp_tool = parse_claude_mcp_filedo(name)
                            if mcp_tool and collector.claim_id(call_id):
                                collector.record_mcp("claude", project, tier, ts_dt, mcp_tool, call_id, session_kind)

                    if msg_texts:
                        turn_texts.extend(msg_texts)
                        if len(turn_texts) > 10:
                            turn_texts = turn_texts[-10:]
        except OSError:
            continue


def scan_codex(home, since_str, until_str, since_epoch, collector):
    root = os.path.join(home, ".codex", "sessions")
    for path in iter_jsonl_files(root, since_epoch):
        session_kind = detect_session_kind(path, "codex")
        collector.record_session("codex", session_kind)
        if not collector.accepts_session(session_kind):
            continue
        project = "(codex)"
        turn_texts = []
        collector.clear_post_reason_window()
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if "session_meta" not in line and "call" not in line and "message" not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    otype = obj.get("type")
                    payload = obj.get("payload")
                    if otype == "session_meta" and isinstance(payload, dict):
                        project = project_from_cwd(payload.get("cwd"), project)
                        continue
                    if otype != "response_item" or not isinstance(payload, dict):
                        continue
                    ts_str = obj.get("timestamp")
                    if not in_window(ts_str, since_str, until_str):
                        continue
                    ts_dt = parse_iso_timestamp(ts_str)
                    ptype = payload.get("type")
                    if ptype == "message":
                        role = payload.get("role")
                        txt = content_to_text(payload.get("content"))
                        if role == "user":
                            turn_texts.clear()
                            collector.clear_post_reason_window()
                        elif role == "assistant" and txt:
                            collector.apply_post_text(txt)
                            turn_texts.append(txt)
                            if len(turn_texts) > 10:
                                turn_texts = turn_texts[-10:]
                        continue

                    if ptype in ("function_call_output", "custom_tool_call_output"):
                        cid = payload.get("call_id")
                        out_raw = payload.get("output")
                        out_txt = out_raw if isinstance(out_raw, str) else ""
                        code = parse_exit_code(out_txt, False)
                        is_err = code > 0
                        if isinstance(out_raw, dict):
                            is_err = bool(out_raw.get("is_error") or (out_raw.get("exit_code") not in (None, 0)))
                            if out_raw.get("exit_code") is not None:
                                code = int(out_raw["exit_code"])
                        collector.resolve_result("codex", cid, ts_dt, is_err, code)
                        continue

                    name = payload.get("name")
                    cid = payload.get("call_id") or payload.get("id")
                    pre_text = "\n".join(turn_texts[-8:])
                    if ptype == "function_call" and name in ("exec_command", "shell_command", "shell"):
                        if not collector.claim_id(cid):
                            continue
                        args = payload.get("arguments")
                        if isinstance(args, str):
                            args = safe_json_loads(args) or {}
                        if isinstance(args, dict):
                            cmd = args.get("cmd") or args.get("command")
                            if isinstance(cmd, str) and cmd.strip():
                                p = project_from_cwd(args.get("workdir"), project)
                                collector.record_shell("codex", p, "main", ts_dt, cmd, pre_text, cid, session_kind)
                    elif ptype == "custom_tool_call" and name in ("exec", "exec_command", "shell"):
                        if not collector.claim_id(cid):
                            continue
                        raw_in = payload.get("input")
                        if isinstance(raw_in, str) and raw_in.strip():
                            m = CODEX_CMD_RE.search(raw_in)
                            cmd = (m.group(1) if m.group(1) is not None else m.group(2)) if m else raw_in
                            if cmd and cmd.strip():
                                collector.record_shell("codex", project, "main", ts_dt, cmd, pre_text, cid, session_kind)
                    elif ptype == "function_call" and name in ("write_file", "create_file"):
                        if not collector.claim_id(cid):
                            continue
                        args = payload.get("arguments")
                        if isinstance(args, str):
                            args = safe_json_loads(args) or {}
                        if isinstance(args, dict):
                            fp = args.get("file_path") or args.get("path")
                            body = args.get("content")
                            is_ts, is_te = is_throwaway_script(fp, body, collector.cfg["throwaway"])
                            if is_ts:
                                collector.record_throwaway(project, is_te, session_kind)
                        else:
                            mcp_tool = parse_claude_mcp_filedo(name)
                            if mcp_tool and collector.claim_id(call_id):
                                collector.record_mcp("claude", project, tier, ts_dt, mcp_tool, call_id, session_kind)
        except OSError:
            continue


def scan_gemini(home, since_str, until_str, since_epoch, collector):
    roots = (
        os.path.join(home, ".gemini", "antigravity-cli", "brain"),
        os.path.join(home, ".gemini", "antigravity", "brain"),
    )
    fd = _load_filedo_cli()
    seen_paths = set()
    for root in roots:
        if not os.path.isdir(root):
            continue
        try:
            entries = [p.name for p in fd.list_dirs(root)] if fd is not None else os.listdir(root)
        except OSError:
            continue
        for name in entries:
            path = os.path.join(root, name, ".system_generated", "logs", "transcript.jsonl")
            if not os.path.isfile(path):
                continue
            norm_path = os.path.normcase(os.path.realpath(path))
            if norm_path in seen_paths:
                continue
            seen_paths.add(norm_path)
            if since_epoch is not None:
                try:
                    if os.path.getmtime(path) < since_epoch:
                        continue
                except OSError:
                    continue
            session_kind = detect_session_kind(path, "gemini")
            collector.record_session("gemini", session_kind)
            if not collector.accepts_session(session_kind):
                continue
            turn_texts = []
            collector.clear_post_reason_window()
            try:
                with open(path, "r", encoding="utf-8", errors="replace") as fh:
                    for line in fh:
                        if (
                            "run_command" not in line
                            and "run_shell_command" not in line
                            and "write_to_file" not in line
                            and "call_mcp_tool" not in line
                            and "mcp__" not in line
                            and "text" not in line
                            and "USER_INPUT" not in line
                        ):
                            continue
                        obj = safe_json_loads(line)
                        if not isinstance(obj, dict):
                            continue
                        ts_str = obj.get("created_at") or obj.get("timestamp")
                        if not in_window(ts_str, since_str, until_str):
                            continue
                        ts_dt = parse_iso_timestamp(ts_str)
                        txt = obj.get("text") or content_to_text(obj.get("content"))
                        role = obj.get("role")
                        if role == "user" or obj.get("type") == "USER_INPUT":
                            turn_texts.clear()
                            collector.clear_post_reason_window()
                        elif txt:
                            collector.apply_post_text(txt)
                            turn_texts.append(txt)
                            if len(turn_texts) > 10:
                                turn_texts = turn_texts[-10:]
                        pre_text = "\n".join(turn_texts[-8:])
                        default_proj = project_from_cwd(obj.get("cwd") or obj.get("workspace"), "gemini")
                        for tc in (obj.get("tool_calls") or []):
                            if not isinstance(tc, dict):
                                continue
                            tname = tc.get("name")
                            cid = tc.get("id") or tc.get("call_id")
                            if tname == "call_mcp_tool":
                                mcp_tool, cwd_hint = parse_antigravity_mcp_filedo(tc)
                                if mcp_tool and collector.claim_id(cid):
                                    proj = project_from_cwd(cwd_hint, default_proj)
                                    collector.record_mcp("gemini", proj, "main", ts_dt, mcp_tool, cid, session_kind)
                                    if tc.get("exit_code") is not None or tc.get("is_error") is not None:
                                        code = int(tc.get("exit_code") or 0)
                                        is_err = bool(tc.get("is_error") or code != 0)
                                        collector.resolve_result("gemini", cid, ts_dt, is_err, code)
                                continue
                            direct_mcp = parse_claude_mcp_filedo(tname)
                            if direct_mcp:
                                if collector.claim_id(cid):
                                    collector.record_mcp("gemini", default_proj, "main", ts_dt, direct_mcp, cid, session_kind)
                                    if tc.get("exit_code") is not None or tc.get("is_error") is not None:
                                        code = int(tc.get("exit_code") or 0)
                                        is_err = bool(tc.get("is_error") or code != 0)
                                        collector.resolve_result("gemini", cid, ts_dt, is_err, code)
                                continue
                            args = tc.get("args") or tc.get("arguments") or {}
                            if isinstance(args, str):
                                args = safe_json_loads(args) or {}
                            if not isinstance(args, dict):
                                continue
                            if tname in ("run_command", "run_shell_command"):
                                if not collector.claim_id(cid):
                                    continue
                                cmd = args.get("CommandLine") or args.get("command")
                                if isinstance(cmd, str) and cmd.strip():
                                    cmd_clean = _decode_json_quoted(cmd)
                                    proj = project_from_cwd(
                                        _decode_json_quoted(args.get("Cwd") or args.get("cwd") or ""), default_proj
                                    )
                                    collector.record_shell("gemini", proj, "main", ts_dt, cmd_clean, pre_text, cid, session_kind)
                                    if tc.get("exit_code") is not None or tc.get("is_error") is not None:
                                        code = int(tc.get("exit_code") or 0)
                                        is_err = bool(tc.get("is_error") or code != 0)
                                        collector.resolve_result("gemini", cid, ts_dt, is_err, code)
                            elif tname in ("write_to_file", "write_file"):
                                if not collector.claim_id(cid):
                                    continue
                                fp = _decode_json_quoted(args.get("TargetFile") or args.get("file_path") or args.get("path") or "")
                                body = args.get("CodeContent") or args.get("content")
                                is_ts, is_te = is_throwaway_script(fp, body, collector.cfg["throwaway"])
                                if is_ts:
                                    collector.record_throwaway(default_proj, is_te, session_kind)
            except OSError:
                continue


def scan_vibe(home, since_str, until_str, since_epoch, collector):
    root = os.path.join(home, ".vibe", "logs", "session")
    for path in iter_jsonl_files(root, since_epoch, filename_filter="messages.jsonl", max_depth=2):
        session_kind = detect_session_kind(path, "vibe")
        collector.record_session("vibe", session_kind)
        if not collector.accepts_session(session_kind):
            continue
        turn_texts = []
        collector.clear_post_reason_window()
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    ts_str = obj.get("timestamp")
                    if not in_window(ts_str, since_str, until_str):
                        continue
                    ts_dt = parse_iso_timestamp(ts_str)
                    role = obj.get("role")
                    txt = content_to_text(obj.get("content"))
                    if role == "user":
                        turn_texts.clear()
                        collector.clear_post_reason_window()
                    elif role == "tool":
                        cid = obj.get("tool_call_id")
                        is_err = bool(obj.get("is_error"))
                        code = parse_exit_code(txt, is_err)
                        collector.resolve_result("vibe", cid, ts_dt, is_err, code)
                    elif txt:
                        collector.apply_post_text(txt)
                        turn_texts.append(txt)
                        if len(turn_texts) > 10:
                            turn_texts = turn_texts[-10:]
                    pre_text = "\n".join(turn_texts[-8:])
                    proj = project_from_cwd(obj.get("cwd"), "vibe")
                    for tc in (obj.get("tool_calls") or []):
                        if not isinstance(tc, dict):
                            continue
                        fn = tc.get("function") or {}
                        fname = fn.get("name")
                        cid = tc.get("id")
                        args = fn.get("arguments")
                        if isinstance(args, str):
                            args = safe_json_loads(args) or {}
                        if not isinstance(args, dict):
                            continue
                        if fname in ("bash", "powershell", "shell"):
                            if not collector.claim_id(cid):
                                continue
                            cmd = args.get("command")
                            if isinstance(cmd, str) and cmd.strip():
                                collector.record_shell("vibe", proj, "main", ts_dt, cmd, pre_text, cid, session_kind)
                        elif fname in ("write_file", "create_file"):
                            if not collector.claim_id(cid):
                                continue
                            fp = args.get("file_path") or args.get("path")
                            body = args.get("content")
                            is_ts, is_te = is_throwaway_script(fp, body, collector.cfg["throwaway"])
                            if is_ts:
                                collector.record_throwaway(proj, is_te, session_kind)
        except OSError:
            continue


def scan_copilot(home, since_str, until_str, since_epoch, collector):
    root = os.path.join(home, ".copilot", "session-state")
    for path in iter_jsonl_files(root, since_epoch, filename_filter="events.jsonl", max_depth=2):
        session_kind = detect_session_kind(path, "copilot")
        collector.record_session("copilot", session_kind)
        if not collector.accepts_session(session_kind):
            continue
        project = "copilot"
        turn_texts = []
        collector.clear_post_reason_window()
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    etype = obj.get("type")
                    data = obj.get("data") or {}
                    if etype == "session.start" and isinstance(data, dict):
                        ctx = data.get("context") or {}
                        project = project_from_cwd(ctx.get("cwd"), project)
                        continue
                    ts_str = obj.get("timestamp")
                    if not in_window(ts_str, since_str, until_str):
                        continue
                    ts_dt = parse_iso_timestamp(ts_str)
                    if etype == "user.message":
                        turn_texts.clear()
                        collector.clear_post_reason_window()
                    elif etype == "assistant.message" and isinstance(data, dict):
                        txt = data.get("content") or ""
                        if isinstance(txt, str) and txt:
                            collector.apply_post_text(txt)
                            turn_texts.append(txt)
                            if len(turn_texts) > 10:
                                turn_texts = turn_texts[-10:]
                    elif etype == "tool.execution_complete" and isinstance(data, dict):
                        cid = data.get("toolCallId")
                        is_err = data.get("success") is False
                        res_txt = content_to_text((data.get("result") or {}).get("content")) if isinstance(data.get("result"), dict) else ""
                        code = parse_exit_code(res_txt, is_err)
                        collector.resolve_result("copilot", cid, ts_dt, is_err, code)
                    elif etype == "tool.execution_start" and isinstance(data, dict):
                        tname = data.get("toolName")
                        cid = data.get("toolCallId")
                        args = data.get("arguments") or {}
                        if not isinstance(args, dict):
                            continue
                        pre_text = "\n".join(turn_texts[-8:])
                        if tname in ("powershell", "bash", "run_in_terminal", "shell"):
                            if not collector.claim_id(cid):
                                continue
                            cmd = args.get("command")
                            if isinstance(cmd, str) and cmd.strip():
                                collector.record_shell("copilot", project, "main", ts_dt, cmd, pre_text, cid, session_kind)
                        elif tname in ("create", "write_file", "create_file"):
                            if not collector.claim_id(cid):
                                continue
                            fp = args.get("path") or args.get("file_path")
                            body = args.get("file_text") or args.get("content")
                            is_ts, is_te = is_throwaway_script(fp, body, collector.cfg["throwaway"])
                            if is_ts:
                                collector.record_throwaway(project, is_te, session_kind)
                        else:
                            mcp_tool = parse_claude_mcp_filedo(name)
                            if mcp_tool and collector.claim_id(call_id):
                                collector.record_mcp("claude", project, tier, ts_dt, mcp_tool, call_id, session_kind)
        except OSError:
            continue


def scan_generic_jsonl(agent, root, since_str, until_str, since_epoch, collector):
    shell_names = ("Bash", "PowerShell", "bash", "powershell", "shell", "execute_command", "run_command")
    for path in iter_jsonl_files(root, since_epoch, max_depth=3):
        session_kind = detect_session_kind(path, agent)
        collector.record_session(agent, session_kind)
        if not collector.accepts_session(session_kind):
            continue
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if "command" not in line and "CommandLine" not in line and "write_file" not in line:
                        continue
                    obj = safe_json_loads(line)
                    if not isinstance(obj, dict):
                        continue
                    ts_str = obj.get("timestamp") or obj.get("created_at")
                    if not in_window(ts_str, since_str, until_str):
                        continue
                    ts_dt = parse_iso_timestamp(ts_str)
                    name = obj.get("name") or obj.get("tool_name")
                    cid = obj.get("id") or obj.get("call_id")
                    inp = obj.get("input") or obj.get("arguments") or {}
                    if not isinstance(inp, dict):
                        continue
                    proj = project_from_cwd(obj.get("cwd") or inp.get("cwd"), agent)
                    if name in shell_names:
                        if not collector.claim_id(cid):
                            continue
                        cmd = inp.get("command") or inp.get("CommandLine")
                        if isinstance(cmd, str) and cmd.strip():
                            collector.record_shell(agent, proj, "main", ts_dt, cmd, "", cid, session_kind)
                    elif name in ("Write", "write_file", "write_to_file", "create_file"):
                        if not collector.claim_id(cid):
                            continue
                        fp = inp.get("file_path") or inp.get("path")
                        body = inp.get("content")
                        is_ts, is_te = is_throwaway_script(fp, body, collector.cfg["throwaway"])
                        if is_ts:
                            collector.record_throwaway(proj, is_te, session_kind)
        except OSError:
            continue


SCANNERS = {
    "claude": scan_claude,
    "codex": scan_codex,
    "gemini": scan_gemini,
    "vibe": scan_vibe,
    "copilot": scan_copilot,
    "cline": lambda h, s, u, e, c: scan_generic_jsonl("cline", os.path.join(h, ".cline", "data", "sessions"), s, u, e, c),
    "zcode": lambda h, s, u, e, c: scan_generic_jsonl("zcode", os.path.join(h, ".zcode"), s, u, e, c),
}


def pct(part, total):
    if total <= 0:
        return 0.0
    return round((part * 100.0) / total, 1)


def quantile_ms(sorted_vals, q):
    if not sorted_vals:
        return None
    idx = int(round(q * (len(sorted_vals) - 1)))
    return round(sorted_vals[idx], 1)


def summarize_way(recs, is_own):
    n = len(recs)
    fail = sum(1 for r in recs if r["isErr"])
    ms = sorted(r["elapsedMs"] for r in recs if r["elapsedMs"] is not None)
    out = {
        "calls": n,
        "fail": fail,
        "failPct": pct(fail, n),
        "timed": len(ms),
        "medianMs": quantile_ms(ms, 0.5),
        "p90Ms": quantile_ms(ms, 0.9),
    }
    if is_own:
        fail_nv = sum(1 for r in recs if r["isErr"] and r["exitCode"] not in (1, 2))
        out["failWithoutVerdict"] = fail_nv
        out["failWithoutVerdictPct"] = pct(fail_nv, n)
    return out


def compute_placebo(records, since_date, until_date, split_str):
    start_dt = datetime.datetime(since_date.year, since_date.month, since_date.day, 0, 0, 0, tzinfo=datetime.timezone.utc)
    end_dt = datetime.datetime(until_date.year, until_date.month, until_date.day, 23, 59, 59, tzinfo=datetime.timezone.utc)
    if split_str:
        parsed = parse_datetime_local(split_str)
        if parsed is None:
            return None, f"invalid --placebo-split '{split_str}' (expected YYYY-MM-DD[THH:MM])"
        split_dt = parsed.replace(tzinfo=datetime.timezone.utc)
        if split_dt < start_dt or split_dt > end_dt:
            return None, f"--placebo-split '{split_str}' is outside [{since_date}, {until_date}]"
        split_label = parsed.strftime("%Y-%m-%dT%H:%M")
    else:
        split_dt = start_dt + (end_dt - start_dt) / 2
        split_label = split_dt.strftime("%Y-%m-%dT%H:%M")

    h1_own = h1_byp = h2_own = h2_byp = 0
    for r in records:
        if r["ts"] is None:
            continue
        is_own = bool(r["own"])
        is_byp = bool(r["bypass"]) and not is_own
        if not is_own and not is_byp:
            continue
        if r["ts"] < split_dt:
            if is_own:
                h1_own += 1
            else:
                h1_byp += 1
        else:
            if is_own:
                h2_own += 1
            else:
                h2_byp += 1

    h1_tot = h1_own + h1_byp
    h2_tot = h2_own + h2_byp
    h1_share = pct(h1_own, h1_tot) if h1_tot > 0 else None
    h2_share = pct(h2_own, h2_tot) if h2_tot > 0 else None
    drift = round(abs(h2_share - h1_share), 1) if (h1_share is not None and h2_share is not None) else None
    return {
        "splitAt": split_label,
        "half1": {"own": h1_own, "bypass": h1_byp, "sharePct": h1_share},
        "half2": {"own": h2_own, "bypass": h2_byp, "sharePct": h2_share},
        "driftPoints": drift,
    }, None


def build_baseline_comparison(baseline_path, overall_share, total_classified, window_days, current_placebo):
    try:
        base = json.loads(_fd_read_text(baseline_path, encoding="utf-8-sig"))
    except (OSError, ValueError, TypeError) as exc:
        return None, f"cannot read --baseline '{baseline_path}': {exc}"
    if not isinstance(base, dict) or not isinstance(base.get("totals"), dict) or "sharePct" not in base["totals"]:
        return None, f"invalid --baseline '{baseline_path}': missing totals.sharePct"

    base_totals = base["totals"]
    base_share = float(base_totals["sharePct"])
    base_classified = int(base_totals.get("own", 0)) + int(base_totals.get("bypass", 0))
    delta = round(overall_share - base_share, 1)

    base_placebo = base.get("placebo") if isinstance(base.get("placebo"), dict) else {}
    drift = base_placebo.get("driftPoints")
    if drift is None:
        drift = current_placebo.get("driftPoints")

    is_partial = window_days < 14
    exceeds = (drift is not None) and (abs(delta) > float(drift))
    if total_classified == 0 or base_classified == 0:
        verdict = "insufficient-data"
    elif drift is None:
        verdict = "partial-window-difference" if is_partial else "no-placebo-baseline"
    elif not exceeds:
        verdict = "indistinguishable-from-drift"
    elif is_partial:
        verdict = "partial-window-difference"
    else:
        verdict = "above-placebo-change"

    return {
        "baselinePeriod": base.get("period"),
        "baselineSharePct": base_share,
        "currentSharePct": overall_share,
        "deltaSharePoints": delta,
        "placeboDriftPoints": drift,
        "exceedsPlacebo": exceeds,
        "windowDays": window_days,
        "isPartialWindow": is_partial,
        "verdict": verdict,
    }, None


def write_json_atomic(path, payload):
    full = os.path.abspath(path)
    parent = os.path.dirname(full)
    if parent:
        _fd_mkdir(parent)
    _fd_write_text_atomic(full, json.dumps(payload, indent=2) + "\n")


def fmt_ms(val):
    return "-" if val is None else f"{val:.0f}"


def main(argv=None):
    args = parse_args(argv if argv is not None else sys.argv[1:])
    home = os.path.abspath(args.home) if args.home else os.path.expanduser("~")
    if not os.path.isdir(home):
        sys.stderr.write(f"count-own-programs: home directory not found: {home}\n")
        return 2

    families_path = os.path.abspath(args.families) if args.families else default_families_path()
    try:
        cfg = load_families_config(families_path)
    except ValueError as exc:
        sys.stderr.write(f"count-own-programs: {exc}\n")
        return 2

    today = datetime.date.today()
    if args.since:
        since_date = parse_date(args.since)
        if since_date is None:
            sys.stderr.write(f"count-own-programs: invalid --since date '{args.since}' (expected YYYY-MM-DD)\n")
            return 2
    else:
        since_date = today - datetime.timedelta(days=max(0, args.days - 1))

    if args.until:
        until_date = parse_date(args.until)
        if until_date is None:
            sys.stderr.write(f"count-own-programs: invalid --until date '{args.until}' (expected YYYY-MM-DD)\n")
            return 2
    else:
        until_date = today

    if until_date < since_date:
        sys.stderr.write(f"count-own-programs: --until '{until_date}' precedes --since '{since_date}'\n")
        return 2

    if args.agents:
        agents = [a.strip().lower() for a in args.agents.split(",") if a.strip()]
        bad = [a for a in agents if a not in SCANNERS]
        if bad:
            sys.stderr.write(f"count-own-programs: unknown agent(s): {', '.join(bad)}\n")
            return 2
    else:
        agents = list(ALL_AGENTS)

    since_str = since_date.strftime("%Y-%m-%d")
    until_str = until_date.strftime("%Y-%m-%d")
    since_epoch = datetime.datetime(since_date.year, since_date.month, since_date.day).timestamp()

    collector = Collector(cfg, agents, session_kind_filter=args.session_kind)
    for agent in agents:
        SCANNERS[agent](home, since_str, until_str, since_epoch, collector)

    placebo, p_err = compute_placebo(collector.records, since_date, until_date, args.placebo_split)
    if p_err:
        sys.stderr.write(f"count-own-programs: {p_err}\n")
        return 2

    step_kinds = cfg["stepKinds"]
    kind_own_recs = {k: [] for k in step_kinds}
    kind_byp_recs = {k: [] for k in step_kinds}
    by_agent_recs = {a: {"own": [], "bypass": []} for a in agents}
    by_project_recs = {}
    own_recs_all = []
    byp_recs_all = []
    tiers = {"main": 0, "subagent": 0}
    sk_buckets = {
        k: {
            "shellCalls": 0,
            "mcpCalls": 0,
            "own": 0,
            "bypass": 0,
            "byAgent": {a: {"shellCalls": 0, "mcpCalls": 0, "own": 0, "bypass": 0} for a in agents},
        }
        for k in SESSION_KINDS
    }

    for r in collector.records:
        tiers[r["tier"]] = tiers.get(r["tier"], 0) + 1
        is_mcp = r.get("channel") == "mcp"
        sk = r.get("sessionKind", "interactive")
        sb = sk_buckets[sk]
        if is_mcp:
            sb["mcpCalls"] += 1
            sb["byAgent"][r["agent"]]["mcpCalls"] += 1
        else:
            sb["shellCalls"] += 1
            sb["byAgent"][r["agent"]]["shellCalls"] += 1
        proj = r["project"]
        p_bucket = by_project_recs.setdefault(proj, {"shellCalls": 0, "mcpCalls": 0, "own": [], "bypass": []})
        if is_mcp:
            p_bucket["mcpCalls"] += 1
        else:
            p_bucket["shellCalls"] += 1

        if r["own"]:
            sb["own"] += 1
            sb["byAgent"][r["agent"]]["own"] += 1
            own_recs_all.append(r)
            by_agent_recs[r["agent"]]["own"].append(r)
            p_bucket["own"].append(r)
            for k in r["own"]:
                if k in kind_own_recs:
                    kind_own_recs[k].append(r)
        elif r["bypass"]:
            sb["bypass"] += 1
            sb["byAgent"][r["agent"]]["bypass"] += 1
            byp_recs_all.append(r)
            by_agent_recs[r["agent"]]["bypass"].append(r)
            p_bucket["bypass"].append(r)
            for k in r["bypass"]:
                if k in kind_byp_recs:
                    kind_byp_recs[k].append(r)

    total_shell = sum(1 for r in collector.records if r.get("channel") != "mcp")
    total_mcp = sum(1 for r in collector.records if r.get("channel") == "mcp")
    total_own = len(own_recs_all)
    total_mcp_own = sum(1 for r in own_recs_all if r.get("channel") == "mcp")
    total_bypass = len(byp_recs_all)
    overall_share = pct(total_own, total_own + total_bypass)

    reason_present = sum(1 for r in byp_recs_all if r["reasonPresent"])
    reason_missing = total_bypass - reason_present
    markers = [r["marker"] for r in collector.records if r["marker"] is not None]
    marker_counts = {
        "calls": len(markers),
        "withReason": sum(1 for m in markers if m),
        "bare": sum(1 for m in markers if not m),
    }

    by_kind = {}
    for k in step_kinds:
        orecs = kind_own_recs[k]
        brecs = kind_byp_recs[k]
        o_cnt = len(orecs)
        b_cnt = len(brecs)
        mcp_cnt = sum(1 for r in orecs if r.get("channel") == "mcp")
        rp = sum(1 for r in brecs if r["reasonPresent"])
        rm = b_cnt - rp
        by_kind[k] = {
            "own": o_cnt,
            "mcpCalls": mcp_cnt,
            "mcpSharePct": pct(mcp_cnt, o_cnt),
            "bypass": b_cnt,
            "total": o_cnt + b_cnt,
            "sharePct": pct(o_cnt, o_cnt + b_cnt),
            "ways": {
                "own": summarize_way(orecs, is_own=True),
                "bypass": summarize_way(brecs, is_own=False),
            },
            "fallbackReasonPresent": rp,
            "fallbackReasonMissing": rm,
            "missingReasonPct": pct(rm, b_cnt),
        }

    by_agent = {}
    for a in agents:
        o_cnt = len(by_agent_recs[a]["own"])
        b_cnt = len(by_agent_recs[a]["bypass"])
        m_cnt = collector.agent_mcp_calls[a]
        by_agent[a] = {
            "shellCalls": collector.agent_shell_calls[a],
            "mcpCalls": m_cnt,
            "mcpSharePct": pct(m_cnt, o_cnt),
            "own": o_cnt,
            "bypass": b_cnt,
            "sharePct": pct(o_cnt, o_cnt + b_cnt),
        }

    by_project = {}
    for proj in sorted(by_project_recs.keys()):
        pb = by_project_recs[proj]
        orecs = pb["own"]
        brecs = pb["bypass"]
        o_cnt = len(orecs)
        b_cnt = len(brecs)
        m_cnt = pb["mcpCalls"]
        rp = sum(1 for r in brecs if r["reasonPresent"])
        rm = b_cnt - rp
        tw = collector.throwaway_by_project.get(proj, {"total": 0, "textEditOnly": 0})
        by_project[proj] = {
            "shellCalls": pb["shellCalls"],
            "mcpCalls": m_cnt,
            "mcpSharePct": pct(m_cnt, o_cnt),
            "own": o_cnt,
            "bypass": b_cnt,
            "total": o_cnt + b_cnt,
            "sharePct": pct(o_cnt, o_cnt + b_cnt),
            "ways": {
                "own": summarize_way(orecs, is_own=True),
                "bypass": summarize_way(brecs, is_own=False),
            },
            "fallbackReasonPresent": rp,
            "fallbackReasonMissing": rm,
            "missingReasonPct": pct(rm, b_cnt),
            "throwawayScripts": tw,
        }
    for proj, tw in sorted(collector.throwaway_by_project.items()):
        if proj not in by_project:
            by_project[proj] = {
                "shellCalls": 0,
                "mcpCalls": 0,
                "mcpSharePct": 0.0,
                "own": 0,
                "bypass": 0,
                "total": 0,
                "sharePct": 0.0,
                "ways": {"own": summarize_way([], True), "bypass": summarize_way([], False)},
                "fallbackReasonPresent": 0,
                "fallbackReasonMissing": 0,
                "missingReasonPct": 0.0,
                "throwawayScripts": tw,
            }

    window_days = (until_date - since_date).days + 1
    baseline_cmp = None
    if args.baseline:
        baseline_cmp, b_err = build_baseline_comparison(
            args.baseline, overall_share, total_own + total_bypass, window_days, placebo
        )
        if b_err:
            sys.stderr.write(f"count-own-programs: {b_err}\n")
            return 2

    by_session_kind = {}
    for sk in SESSION_KINDS:
        sb = sk_buckets[sk]
        by_session_kind[sk] = {
            "sessions": collector.sessions_by_kind[sk],
            "shellCalls": sb["shellCalls"],
            "mcpCalls": sb["mcpCalls"],
            "mcpSharePct": pct(sb["mcpCalls"], sb["own"]),
            "own": sb["own"],
            "bypass": sb["bypass"],
            "sharePct": pct(sb["own"], sb["own"] + sb["bypass"]),
            "byAgent": {
                a: {
                    "sessions": collector.sessions_by_agent_kind[a][sk],
                    "shellCalls": sb["byAgent"][a]["shellCalls"],
                    "mcpCalls": sb["byAgent"][a]["mcpCalls"],
                    "mcpSharePct": pct(sb["byAgent"][a]["mcpCalls"], sb["byAgent"][a]["own"]),
                    "own": sb["byAgent"][a]["own"],
                    "bypass": sb["byAgent"][a]["bypass"],
                    "sharePct": pct(sb["byAgent"][a]["own"], sb["byAgent"][a]["own"] + sb["byAgent"][a]["bypass"]),
                }
                for a in agents
            },
        }

    report = {
        "schema": 2,
        "generatedAt": datetime.datetime.now().strftime("%Y-%m-%d %H:%M"),
        "period": {"since": since_str, "until": until_str, "days": window_days},
        "sessionKindFilter": args.session_kind,
        "totalShellCalls": total_shell,
        "totalMcpCalls": total_mcp,
        "tiers": tiers,
        "duplicateCallsDropped": collector.duplicate_calls,
        "totals": {
            "own": total_own,
            "cliOwn": total_own - total_mcp_own,
            "mcpCalls": total_mcp,
            "mcpSharePct": pct(total_mcp_own, total_own),
            "bypass": total_bypass,
            "sharePct": overall_share,
            "ways": {
                "own": summarize_way(own_recs_all, is_own=True),
                "bypass": summarize_way(byp_recs_all, is_own=False),
            },
            "fallbackReason": {
                "present": reason_present,
                "missing": reason_missing,
                "missingPct": pct(reason_missing, total_bypass),
            },
            "fallbackMarker": marker_counts,
            "throwawayScripts": {
                "total": collector.throwaway_total,
                "textEditOnly": collector.throwaway_text_edit,
            },
        },
        "byKind": by_kind,
        "byAgent": by_agent,
        "bySessionKind": by_session_kind,
        "byProject": by_project,
        "placebo": placebo,
    }
    if baseline_cmp is not None:
        report["baselineComparison"] = baseline_cmp

    if args.out:
        try:
            write_json_atomic(args.out, report)
        except OSError as exc:
            sys.stderr.write(f"count-own-programs: cannot write --out '{args.out}': {exc}\n")
            return 2

    if args.write_portfolio:
        p_root = os.environ.get("SZA_PORTFOLIO_ROOT") or os.path.join(home, ".sza", "portfolio")
        p_target = os.path.join(os.path.abspath(p_root), "own-programs-adoption.json")
        try:
            write_json_atomic(p_target, report)
        except OSError as exc:
            sys.stderr.write(f"count-own-programs: cannot write portfolio snapshot '{p_target}': {exc}\n")
            return 2

    if args.as_json:
        print(json.dumps(report, indent=2))
        return 0

    print(f"Own-programs-first report ({since_str} .. {until_str})")
    print("")
    print("By step kind:")
    print(f"  {'kind':<18} {'own':>6} {'mcp':>6} {'bypass':>8} {'total':>7} {'share':>7} {'no-why':>7}")
    for k in step_kinds:
        row = report["byKind"][k]
        print(
            f"  {k:<18} {row['own']:>6} {row['mcpCalls']:>6} {row['bypass']:>8} {row['total']:>7} "
            f"{row['sharePct']:>6.1f}% {row['fallbackReasonMissing']:>7}"
        )
    print("")
    print("By agent:")
    print(f"  {'agent':<10} {'shell':>7} {'mcp':>6} {'own':>6} {'bypass':>8} {'share':>7} {'mcp%':>7}")
    for a in agents:
        row = report["byAgent"][a]
        print(
            f"  {a:<10} {row['shellCalls']:>7} {row['mcpCalls']:>6} {row['own']:>6} "
            f"{row['bypass']:>8} {row['sharePct']:>6.1f}% {row['mcpSharePct']:>6.1f}%"
        )
    print("")
    print("By session kind:")
    print(f"  {'kind':<12} {'sess':>6} {'shell':>7} {'mcp':>6} {'own':>6} {'bypass':>8} {'share':>7}")
    for sk in SESSION_KINDS:
        row = report["bySessionKind"][sk]
        print(
            f"  {sk:<12} {row['sessions']:>6} {row['shellCalls']:>7} {row['mcpCalls']:>6} "
            f"{row['own']:>6} {row['bypass']:>8} {row['sharePct']:>6.1f}%"
        )
    print("")
    print("By project:")
    if by_project:
        print(f"  {'project':<26} {'shell':>7} {'mcp':>6} {'own':>6} {'bypass':>8} {'share':>7} {'no-why':>7} {'scripts':>7}")
        proj_order = sorted(
            by_project.keys(),
            key=lambda p: (by_project[p]["sharePct"], -by_project[p]["bypass"], p.lower()),
        )
        for p in proj_order:
            row = by_project[p]
            print(
                f"  {p:<26} {row['shellCalls']:>7} {row['mcpCalls']:>6} {row['own']:>6} {row['bypass']:>8} "
                f"{row['sharePct']:>6.1f}% {row['fallbackReasonMissing']:>7} "
                f"{row['throwawayScripts']['total']:>7}"
            )
    else:
        print("  (none)")
    print("")
    wo = report["totals"]["ways"]["own"]
    wb = report["totals"]["ways"]["bypass"]
    print("Ways (hard failure & median/p90 time):")
    print(
        f"  own:    calls={wo['calls']} fail={wo['fail']} ({wo['failPct']:.1f}%, "
        f"no-verdict {wo['failWithoutVerdictPct']:.1f}%) "
        f"median={fmt_ms(wo['medianMs'])} ms p90={fmt_ms(wo['p90Ms'])} ms"
    )
    print(
        f"  bypass: calls={wb['calls']} fail={wb['fail']} ({wb['failPct']:.1f}%) "
        f"median={fmt_ms(wb['medianMs'])} ms p90={fmt_ms(wb['p90Ms'])} ms"
    )
    print("")
    print(
        f"Fallback reasons & throwaway scripts: reason-present={reason_present} "
        f"reason-missing={reason_missing} ({report['totals']['fallbackReason']['missingPct']:.1f}%); "
        f"throwaway-scripts={collector.throwaway_total} (text-edit-only={collector.throwaway_text_edit})"
    )
    print(
        f"Fallback marker: calls={marker_counts['calls']} with-reason={marker_counts['withReason']} "
        f"bare={marker_counts['bare']}"
    )
    drift_txt = f"{placebo['driftPoints']:.1f} pts" if placebo["driftPoints"] is not None else "n/a"
    print(
        f"Placebo split ({placebo['splitAt']}): "
        f"h1={placebo['half1']['sharePct'] if placebo['half1']['sharePct'] is not None else '-'}% "
        f"h2={placebo['half2']['sharePct'] if placebo['half2']['sharePct'] is not None else '-'}% "
        f"drift={drift_txt}"
    )
    if baseline_cmp is not None:
        print(
            f"Baseline comparison: {baseline_cmp['baselineSharePct']:.1f}% -> "
            f"{baseline_cmp['currentSharePct']:.1f}% ({baseline_cmp['deltaSharePoints']:+.1f} pts, "
            f"verdict={baseline_cmp['verdict']})"
        )
    print("")
    print(
        f"count-own-programs: own={total_own} bypass={total_bypass} "
        f"share={overall_share:.1f}% across {total_shell} shell call(s), "
        f"{total_mcp} MCP call(s) (MCP share {report['totals']['mcpSharePct']:.1f}%)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
