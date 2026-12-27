"""Shared FileDO CLI wrapper for Python tools with probing, telemetry, and native fallbacks.

Python counterpart to tools/harness/lib/filedo-cli.ps1 (CANONR-0786).
Probes ``filedo commands --compact --json`` (else the full list) once per process, appends ``nohist`` only on
operations that advertise it in ``commands --json``, appends ``--json``, passes
stdin as raw bytes on Windows so LF is never translated to CRLF, honors
``FILEDO_CLI_DISABLE=1`` and ``FILEDO_CLI_NO_SERVICE=1``, records per-call
telemetry in ``filedo-stats.jsonl`` when the portfolio root exists (unless
``FILEDO_CLI_STATS_LOG=0``), optionally logs friction to
``FILEDO_CLI_FRICTION_LOG``, and falls back cleanly to native Python when
``filedo`` is absent or lacks the operation.

Python 3.10+ stdlib only.
"""

from __future__ import annotations

import base64
import datetime as _dt
import fnmatch
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

_PROBED = False
_CACHE: dict[str, Any] | None = None
_FALLBACK_REASON = ""
_DEFAULT_MAX_BYTES = 1_048_576
_CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0) if os.name == "nt" else 0
_HAS_CONSOLE: bool | None = None
_WIN_EXTS = ("filedo.exe", "filedo.com", "filedo.cmd", "filedo.bat")
_DISABLED_VALUES = frozenset({"0", "off", "none", "false"})


def reset_cache() -> None:
    """Clear the per-process capability probe cache."""
    global _PROBED, _CACHE, _FALLBACK_REASON
    _PROBED = False
    _CACHE = None
    _FALLBACK_REASON = ""


def resolve_stats_log_path() -> str:
    override = os.environ.get("FILEDO_CLI_STATS_LOG", "").strip()
    if override:
        return "" if override.lower() in _DISABLED_VALUES else override
    pq_root = os.environ.get("SZA_PORTFOLIO_ROOT", "").strip()
    if not pq_root:
        home = os.environ.get("USERPROFILE") or str(Path.home())
        if not home:
            return ""
        pq_root = os.path.join(home, ".sza", "portfolio")
    if not os.path.isdir(pq_root):
        return ""
    return os.path.join(pq_root, "filedo-stats.jsonl")


def _repo_name() -> str:
    proj = os.environ.get("SZA_PROJECT_ROOT", "").strip()
    if not proj:
        return ""
    return os.path.basename(proj.rstrip("\\/"))


def _fallback_reason(default: str = "op-missing") -> str:
    if os.environ.get("FILEDO_CLI_DISABLE") == "1":
        return "disabled"
    return _FALLBACK_REASON or default


def write_stat(
    step: str,
    way: str,
    ms: float | None,
    exit_code: int = 0,
    reason: str = "",
    operation: str = "",
    repo: str = "",
) -> None:
    try:
        log_path = resolve_stats_log_path()
        if not log_path:
            return
        if os.environ.get("FILEDO_CLI_STATS_LOG", "").strip():
            parent = os.path.dirname(log_path)
            if parent and not os.path.isdir(parent):
                os.makedirs(parent, exist_ok=True)
        row = {
            "timestampUtc": _dt.datetime.now(_dt.timezone.utc).isoformat().replace("+00:00", "Z"),
            "step": step,
            "operation": operation,
            "way": way,
            "ms": None if ms is None else round(max(0.0, ms), 2),
            "exitCode": int(exit_code),
            "reason": reason,
            "repo": repo or _repo_name(),
            "pid": os.getpid(),
        }
        line = json.dumps(row, separators=(",", ":")) + "\n"
        for attempt in range(2):
            try:
                with open(log_path, "a", encoding="utf-8", newline="\n") as fh:
                    fh.write(line)
                break
            except OSError:
                if attempt == 0:
                    time.sleep(0.015)
    except Exception:
        # Telemetry must never fail the caller.
        pass


def _write_friction(
    operation: str,
    arguments: list[str],
    exit_code: int,
    friction: str,
    fix_hint: str,
    raw_tail: str,
) -> None:
    log_path = os.environ.get("FILEDO_CLI_FRICTION_LOG", "").strip()
    if not log_path:
        return
    try:
        parent = os.path.dirname(log_path)
        if parent and not os.path.isdir(parent):
            os.makedirs(parent, exist_ok=True)
        tail = raw_tail[-600:] if len(raw_tail) > 600 else raw_tail
        row = {
            "timestampUtc": _dt.datetime.now(_dt.timezone.utc).isoformat().replace("+00:00", "Z"),
            "operation": operation,
            "arguments": list(arguments),
            "exitCode": int(exit_code),
            "friction": friction,
            "fixHint": fix_hint,
            "outputTail": tail,
        }
        with open(log_path, "a", encoding="utf-8", newline="\n") as fh:
            fh.write(json.dumps(row, separators=(",", ":")) + "\n")
    except Exception:
        pass


def _friction_hint(operation: str, exit_code: int, friction_text: str, raw_text: str) -> str:
    combined = f"{friction_text} {raw_text}"
    if "nohist" in combined:
        return "Filter 'nohist' by 'commands --json' options."
    if "non-JSON" in combined or "JSON parse" in combined or "empty output" in combined:
        return f"Ensure 'filedo {operation} --json' emits one valid JSON object on stdout."
    if "ExitCode mismatch" in combined:
        return f"Align process exitCode with JSON 'exitCode' for 'filedo {operation}'."
    if exit_code == 10:
        return f"Verify CLI flags for 'filedo {operation}' against 'filedo commands --json'."
    return f"Inspect 'filedo {operation}' failure (exit {exit_code})."


def _find_exe() -> str | None:
    cands: list[str] = []
    override = os.environ.get("FILEDO_CLI_EXE", "").strip()
    if override:
        cands.append(override)
    names = _WIN_EXTS if os.name == "nt" else ("filedo",)
    for raw_dir in os.environ.get("PATH", "").split(os.pathsep):
        d = raw_dir.strip().strip('"')
        if not d:
            continue
        for name in names:
            cands.append(os.path.join(d, name))
    delivery = os.environ.get("SZA_DELIVERY_ROOT", "").strip()
    if delivery:
        cands.append(os.path.join(delivery, "filedo.exe" if os.name == "nt" else "filedo"))
    for cand in cands:
        if cand and os.path.isfile(cand):
            return cand
    return None


def _has_console() -> bool:
    """Return True when attached to a Windows console (visible or hidden CREATE_NO_WINDOW).

    Uses GetConsoleProcessList instead of GetConsoleWindow because GetConsoleWindow returns 0
    for a CREATE_NO_WINDOW console even though a child inherits it without a new conhost.exe.
    """
    global _HAS_CONSOLE
    if os.name != "nt":
        return True
    if _HAS_CONSOLE is None:
        try:
            import ctypes

            buf = (ctypes.c_uint * 1)()
            _HAS_CONSOLE = int(ctypes.windll.kernel32.GetConsoleProcessList(buf, 1)) > 0
        except Exception:
            _HAS_CONSOLE = False
    return _HAS_CONSOLE


def _creation_flags() -> int:
    if os.name != "nt" or _has_console():
        return 0
    return _CREATE_NO_WINDOW


def _run_raw(exe: str, argv: list[str], input_bytes: bytes | None = None) -> tuple[int, str, str]:
    proc = subprocess.run(
        [exe, *argv],
        input=input_bytes,
        capture_output=True,
        creationflags=_creation_flags(),
        check=False,
    )
    out = (proc.stdout or b"").decode("utf-8", errors="replace")
    err = (proc.stderr or b"").decode("utf-8", errors="replace")
    return proc.returncode, out, err


def resolve() -> dict[str, Any] | None:
    """Probe the FileDO command list once per process and return cached metadata."""
    global _PROBED, _CACHE, _FALLBACK_REASON
    if os.environ.get("FILEDO_CLI_DISABLE") == "1":
        _FALLBACK_REASON = "disabled"
        return None
    if _PROBED:
        return _CACHE
    _PROBED = True
    _CACHE = None
    _FALLBACK_REASON = ""
    t0 = time.perf_counter()

    exe = _find_exe()
    if not exe:
        _FALLBACK_REASON = "exe-missing"
        write_stat("probe", "fallback", (time.perf_counter() - t0) * 1000.0, -1, "exe-missing", "commands")
        return None

    try:
        # The short list first (CANONR-0815). A FileDO without the option refuses it with exit 10,
        # which is an expected answer and not friction.
        probe_args = ["commands", "--compact", "--json"]
        code, out, err = _run_raw(exe, probe_args)
        if code == 10:
            probe_args = ["commands", "--json"]
            code, out, err = _run_raw(exe, probe_args)
        text = out.strip()
        if code != 0 or not text:
            friction = f"friction on 'commands --json': exit={code}"
            hint = "Ensure 'filedo commands --json' returns exit 0 and valid JSON."
            sys.stderr.write(f"[filedo-cli] {friction} | fix: {hint}\n")
            _write_friction("commands", probe_args, code, friction, hint, out + err)
            _FALLBACK_REASON = "probe-failed"
            write_stat("probe", "fallback", (time.perf_counter() - t0) * 1000.0, code, "probe-failed", "commands")
            return None
        manifest = json.loads(text)
        ops: set[str] = set()
        no_hist: set[str] = set()
        options: dict[str, set[str]] = {}
        for fam in manifest.get("families") or []:
            if not isinstance(fam, dict):
                continue
            for op in fam.get("operations") or []:
                if not isinstance(op, dict) or not op.get("name"):
                    continue
                op_name = str(op["name"]).lower()
                ops.add(op_name)
                opts = op.get("options") or []
                if isinstance(opts, list):
                    options[op_name] = {str(o) for o in opts}
                    if "nohist" in opts:
                        no_hist.add(op_name)
        for cmd in manifest.get("commands") or []:
            if isinstance(cmd, dict) and cmd.get("name"):
                ops.add(str(cmd["name"]).lower())
    except Exception as exc:
        friction = f"friction probing '{exe} commands --json': {exc}"
        hint = "Ensure 'filedo commands --json' outputs valid UTF-8 JSON."
        sys.stderr.write(f"[filedo-cli] {friction} | fix: {hint}\n")
        _write_friction("commands", ["commands", "--json"], -1, friction, hint, str(exc))
        _FALLBACK_REASON = "probe-error"
        write_stat("probe", "fallback", (time.perf_counter() - t0) * 1000.0, -1, "probe-error", "commands")
        return None

    _CACHE = {"exe": exe, "ops": ops, "no_hist_ops": no_hist, "options": options}
    write_stat("probe", "filedo", (time.perf_counter() - t0) * 1000.0, 0, "", "commands")
    return _CACHE


def has_operation(name: str) -> bool:
    cli = resolve()
    return cli is not None and name.lower() in cli["ops"]


def has_option(operation: str, option: str) -> bool:
    """Whether the command list declares ``option`` for ``operation``."""
    cli = resolve()
    return cli is not None and option in cli["options"].get(operation.lower(), ())


def _parse_last_json(out: str, err: str) -> tuple[dict[str, Any] | None, str | None, str]:
    for stream in (out, err):
        lines = [ln.strip() for ln in stream.splitlines() if ln.strip()]
        if lines and lines[-1].startswith("{"):
            last = lines[-1]
            try:
                parsed = json.loads(last)
            except ValueError as exc:
                return None, f"JSON parse error: {exc}", last
            if isinstance(parsed, dict):
                return parsed, None, last
    combined = "\n".join(s for s in (out.strip(), err.strip()) if s)
    lines = [ln.strip() for ln in combined.splitlines() if ln.strip()]
    if lines:
        return None, f"non-JSON output: {lines[-1]}", lines[-1]
    return None, "empty output", ""


def invoke_json(
    operation: str,
    arguments: list[str],
    allow_exit_codes: tuple[int, ...] = (0,),
    input_bytes: bytes | None = None,
    step: str = "",
    no_stat: bool = False,
) -> dict[str, Any]:
    t0 = time.perf_counter()
    stat_step = step or operation
    cli = resolve()
    op_key = operation.lower()
    if cli is None or op_key not in cli["ops"]:
        if not no_stat:
            # The caller has not run the native fallback yet, so there is no time to record.
            write_stat(
                stat_step,
                "fallback",
                None,
                -1,
                _fallback_reason("op-missing"),
                operation,
            )
        return {"available": False, "ok": False, "exit_code": -1, "json": None, "raw": "", "friction": None}

    argv = [str(a) for a in arguments if a is not None and str(a) != ""]
    if op_key in cli["no_hist_ops"] and "nohist" not in argv and "no_history" not in argv:
        argv.append("nohist")
    if "--json" not in argv:
        argv.append("--json")

    try:
        code, out, err = _run_raw(cli["exe"], argv, input_bytes=input_bytes)
    except OSError as exc:
        if not no_stat:
            write_stat(stat_step, "fallback", None, -1, "exec-error", operation)
        return {"available": False, "ok": False, "exit_code": -1, "json": None, "raw": str(exc), "friction": None}

    raw_text = (out + ("\n" if out and err else "") + err)
    parsed, parse_err, last_line = _parse_last_json(out, err)

    friction: str | None = None
    if parse_err:
        friction = f"JSON parse friction on '{operation}' (exit {code}): {parse_err}"
    elif parsed is not None and "exitCode" in parsed and int(parsed["exitCode"]) != code:
        friction = f"ExitCode mismatch on '{operation}': process={code} json={parsed['exitCode']}"
    elif code not in allow_exit_codes:
        msg = (parsed.get("message") if parsed else None) or last_line
        friction = f"Command '{operation}' exited {code}: {msg}"

    if friction:
        hint = _friction_hint(operation, code, friction, raw_text)
        sys.stderr.write(f"[filedo-cli] {friction} | fix: {hint}\n")
        _write_friction(operation, argv, code, friction, hint, raw_text)

    if not no_stat:
        write_stat(stat_step, "filedo", (time.perf_counter() - t0) * 1000.0, code, "", operation)

    ok = (code in allow_exit_codes) and (parsed is not None)
    return {"available": True, "ok": ok, "exit_code": code, "json": parsed, "raw": raw_text, "friction": friction}


def _full(path: str | os.PathLike[str]) -> str:
    return os.path.abspath(os.fspath(path))


_BROKEN_ZERO_COUNT_KEYS = frozenset({
    "invalidUtf8Count",
    "replacementCount",
    "strayBomCount",
    "loneSurrogateCount",
    "c1Count",
    "nulCount",
})
_BROKEN_EMPTY_LINE_KEYS = frozenset({
    "invalidUtf8Lines",
    "replacementLines",
    "strayBomLines",
    "loneSurrogateLines",
    "c1Lines",
    "nulLines",
})


def _is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _is_control_chars_only(data: dict[str, Any]) -> bool:
    enc = data.get("encoding")
    if not isinstance(enc, dict):
        return False
    enc_name = str(enc.get("name") or "").lower()
    if enc_name not in ("utf-8", "ascii"):
        return False
    broken = data.get("broken")
    if not isinstance(broken, dict) or not broken:
        return False
    has_ctrl = False
    ctrl_count = 0.0
    for key, val in broken.items():
        if key == "controlCharCount":
            if not _is_number(val):
                return False
            ctrl_count = float(val)
            has_ctrl = True
        elif key == "controlCharLines":
            if val is not None and not isinstance(val, list):
                return False
        elif key in _BROKEN_ZERO_COUNT_KEYS:
            if val is not None and (not _is_number(val) or float(val) != 0.0):
                return False
        elif key in _BROKEN_EMPTY_LINE_KEYS:
            if val is not None and (not isinstance(val, list) or len(val) != 0):
                return False
        elif key == "oddUtf16Bytes":
            if val is not None and (not isinstance(val, bool) or val):
                return False
        else:
            return False
    return has_ctrl and ctrl_count > 0.0


def _reconstruct_text(
    data: dict[str, Any],
    encoding: str,
    preserve_eol: bool,
) -> tuple[bool, str, str]:
    enc = data.get("encoding")
    enc_name = ""
    has_bom = False
    if isinstance(enc, dict):
        enc_name = str(enc.get("name") or "").lower()
        has_bom = bool(enc.get("bom"))
    if enc_name and enc_name not in ("utf-8", "ascii"):
        return False, "", "encoding-fallback"
    if data.get("hasBroken") and not _is_control_chars_only(data):
        return False, "", "utf8-broken"
    text = str(data.get("text") or "")
    trail = str(data.get("trailingNewline") or "none").lower()
    if preserve_eol:
        if data.get("mixed"):
            return False, "", "eol-mixed"
        le = str(data.get("lineEndings") or "none").lower()
        if le not in ("lf", "crlf", "none") or trail not in ("lf", "crlf", "none"):
            return False, "", "eol-cr"
        if le == "crlf":
            text = text.replace("\n", "\r\n")
        if trail == "crlf":
            text += "\r\n"
        elif trail == "lf":
            text += "\n"
    else:
        if trail not in ("lf", "crlf", "cr", "none"):
            return False, "", "eol-unknown"
        if trail != "none":
            text += "\n"
    if encoding.lower() == "utf-8" and has_bom:
        text = "\ufeff" + text
    return True, text, ""


def read_text(
    path: str | os.PathLike[str],
    encoding: str = "utf-8-sig",
    errors: str = "strict",
    preserve_eol: bool = False,
    max_bytes: int = 0,
) -> str:
    """Read a text file via ``filedo read-text``, falling back to native Python.

    With ``preserve_eol=False`` (default), normalizes CRLF/CR to LF and preserves
    any trailing newline, matching Python's ``Path.read_text()`` universal newlines.
    When the installed FileDO declares ``--keep-eol`` and ``--only``, exact reads
    (including mixed and CR-only EOLs) stay on FileDO without legacy reconstruction.
    """
    full = _full(path)
    step = "read-text-exact" if preserve_eol else "read-text"
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_operation("read-text"):
            use_only = has_option("read-text", "--only")
            use_keep_eol = preserve_eol and use_only and has_option("read-text", "--keep-eol")
            argv = ["read-text", full]
            if use_only:
                argv.extend(["--only", "text"])
            if use_keep_eol:
                argv.append("--keep-eol")
            limit = max_bytes
            if limit <= 0:
                try:
                    sz = os.path.getsize(full)
                    if sz > _DEFAULT_MAX_BYTES:
                        limit = sz + 4096
                except OSError:
                    pass
            if limit > 0:
                argv.extend(["--max-bytes", str(limit)])
            res = invoke_json("read-text", argv, allow_exit_codes=(0, 11), step=step, no_stat=True)
            if res["available"]:
                code = res["exit_code"]
                if code == 11:
                    way = "filedo"
                    raise FileNotFoundError(f"File not found: '{path}'")
                data = (res["json"] or {}).get("data") if isinstance(res["json"], dict) else None
                if res["ok"] and isinstance(data, dict) and "text" in data:
                    if use_keep_eol:
                        enc = data.get("encoding")
                        enc_name = str(enc.get("name") or "").lower() if isinstance(enc, dict) else ""
                        has_bom = bool(enc.get("bom")) if isinstance(enc, dict) else False
                        broken_ok = not data.get("hasBroken") or _is_control_chars_only(data)
                        if (not enc_name or enc_name in ("utf-8", "ascii")) and broken_ok:
                            text = str(data.get("text") or "")
                            if encoding.lower() == "utf-8" and has_bom:
                                text = "\ufeff" + text
                            way = "filedo"
                            return text
                        reason = "utf8-broken" if data.get("hasBroken") else "encoding-fallback"
                    else:
                        exact, text, fb_reason = _reconstruct_text(data, encoding, preserve_eol)
                        if exact:
                            way = "filedo"
                            return text
                        reason = fb_reason
                else:
                    reason = "filedo-failed"
            else:
                reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        code = 0
        newline = "" if preserve_eol else None
        with open(full, "r", encoding=encoding, errors=errors, newline=newline) as fh:
            return fh.read()
    except FileNotFoundError:
        raise
    except Exception:
        if code == 0:
            code = 1
        if way == "fallback" and not reason:
            reason = "error"
        raise
    finally:
        write_stat(step, way, (time.perf_counter() - t0) * 1000.0, code, reason, "read-text")


def read_bytes(path: str | os.PathLike[str], max_bytes: int = 0) -> bytes:
    """Read raw bytes via ``filedo read-text --base64`` (without ``--only text``), falling back to Python."""
    full = _full(path)
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_option("read-text", "--base64"):
            limit = int(max_bytes)
            if limit <= 0:
                try:
                    sz = os.path.getsize(full)
                    if sz > _DEFAULT_MAX_BYTES:
                        limit = sz + 4096
                except OSError:
                    pass
            chunks: list[bytes] = []
            offset = 0
            need_fallback = False
            while True:
                argv = ["read-text", full, "--base64"]
                if offset > 0:
                    argv.extend(["--offset", str(offset)])
                if limit > 0:
                    argv.extend(["--max-bytes", str(limit)])
                res = invoke_json("read-text", argv, allow_exit_codes=(0, 11), step="read-bytes", no_stat=True)
                if not res["available"]:
                    reason = _fallback_reason("op-missing")
                    need_fallback = True
                    break
                code = res["exit_code"]
                if code == 11:
                    way = "filedo"
                    raise FileNotFoundError(f"File not found: '{path}'")
                data = (res["json"] or {}).get("data") if isinstance(res["json"], dict) else None
                if not (res["ok"] and isinstance(data, dict) and "base64" in data):
                    reason = "filedo-failed"
                    need_fallback = True
                    break
                b64 = str(data.get("base64") or "")
                if b64:
                    chunks.append(base64.b64decode(b64))
                if max_bytes > 0 or data.get("endOfFile", True):
                    break
                next_offset = int(data.get("nextOffset") or offset)
                if next_offset <= offset:
                    reason = "partial-result"
                    need_fallback = True
                    break
                offset = next_offset
            if not need_fallback:
                way = "filedo"
                return b"".join(chunks)
        else:
            reason = "option-missing" if has_operation("read-text") else _fallback_reason("op-missing")
        code = 0
        with open(full, "rb") as fh:
            return fh.read(max_bytes) if max_bytes > 0 else fh.read()
    except FileNotFoundError:
        raise
    except Exception:
        if code == 0:
            code = 1
        if way == "fallback" and not reason:
            reason = "error"
        raise
    finally:
        write_stat("read-bytes", way, (time.perf_counter() - t0) * 1000.0, code, reason, "read-text")


def read_text_lines(
    path: str | os.PathLike[str],
    head: int = 0,
    tail: int = 0,
    encoding: str = "utf-8-sig",
    errors: str = "strict",
) -> list[str]:
    """Read lines (or first ``head`` / last ``tail`` lines) via ``filedo read-text``."""
    full = _full(path)
    step = "read-text-head" if head > 0 else ("read-text-tail" if tail > 0 else "read-text-lines")
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_operation("read-text"):
            argv = ["read-text", full]
            if head > 0:
                argv.extend(["--head", str(head)])
            elif tail > 0:
                argv.extend(["--tail", str(tail)])
            else:
                try:
                    sz = os.path.getsize(full)
                    if sz > _DEFAULT_MAX_BYTES:
                        argv.extend(["--max-bytes", str(sz + 4096)])
                except OSError:
                    pass
            res = invoke_json("read-text", argv, allow_exit_codes=(0, 11), step=step, no_stat=True)
            if res["available"]:
                code = res["exit_code"]
                if code == 11:
                    way = "filedo"
                    raise FileNotFoundError(f"File not found: '{path}'")
                data = (res["json"] or {}).get("data") if isinstance(res["json"], dict) else None
                if res["ok"] and isinstance(data, dict) and isinstance(data.get("lines"), list):
                    enc = data.get("encoding")
                    enc_name = str(enc.get("name") or "").lower() if isinstance(enc, dict) else ""
                    has_bom = bool(enc.get("bom")) if isinstance(enc, dict) else False
                    broken_ok = not data.get("hasBroken") or _is_control_chars_only(data)
                    if (not enc_name or enc_name in ("utf-8", "ascii")) and broken_ok:
                        way = "filedo"
                        lines = [str(x) for x in data["lines"]]
                        if encoding.lower() == "utf-8" and has_bom and lines:
                            lines[0] = "\ufeff" + lines[0]
                        return lines
                    reason = "utf8-broken" if data.get("hasBroken") else "encoding-fallback"
                else:
                    reason = "filedo-failed"
            else:
                reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        code = 0
        with open(full, "r", encoding=encoding, errors=errors) as fh:
            if head > 0:
                out: list[str] = []
                for idx, line in enumerate(fh):
                    if idx >= head:
                        break
                    out.append(line.rstrip("\r\n"))
                return out
            all_lines = [line.rstrip("\r\n") for line in fh]
            if tail > 0:
                return all_lines[-tail:]
            return all_lines
    except FileNotFoundError:
        raise
    except Exception:
        if code == 0:
            code = 1
        if way == "fallback" and not reason:
            reason = "error"
        raise
    finally:
        write_stat(step, way, (time.perf_counter() - t0) * 1000.0, code, reason, "read-text")


def write_text(
    path: str | os.PathLike[str],
    content: str,
    replace: bool = True,
    encoding: str = "utf-8",
    newline: str | None = "\n",
    atomic: bool = False,
) -> None:
    """Write text via ``filedo write-text --stdin [--replace]``, falling back to native Python.

    With ``newline=None``, translates ``\\n`` to ``os.linesep`` to match Python's
    default text-mode writes; with ``newline="\\n"``, preserves LF bytes verbatim.
    """
    full = _full(path)
    step = "write-text-atomic" if atomic else "write-text"
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if encoding.lower() in ("utf-8", "ascii") and has_operation("write-text"):
            out_text = content
            if newline is None and os.linesep != "\n":
                out_text = out_text.replace("\r\n", "\n").replace("\r", "\n").replace("\n", os.linesep)
            elif newline and newline != "\n":
                out_text = out_text.replace("\r\n", "\n").replace("\r", "\n").replace("\n", newline)
            payload = out_text.encode("utf-8")
            argv = ["write-text", full, "--stdin"]
            if replace:
                argv.append("--replace")
            if len(payload) > _DEFAULT_MAX_BYTES:
                argv.extend(["--max-bytes", str(len(payload) + 4096)])
            res = invoke_json(
                "write-text",
                argv,
                allow_exit_codes=(0,),
                input_bytes=payload,
                step=step,
                no_stat=True,
            )
            if res["available"]:
                way = "filedo"
                code = res["exit_code"]
                if not res["ok"]:
                    raise OSError(f"filedo write-text failed for '{path}' (exit {code}): {res['friction']}")
                return
            reason = _fallback_reason("op-missing")
        else:
            reason = "encoding-fallback" if encoding.lower() not in ("utf-8", "ascii") else _fallback_reason("op-missing")
        code = 0
        if atomic:
            parent = os.path.dirname(full) or "."
            fd, tmp_name = tempfile.mkstemp(prefix=os.path.basename(full) + ".", suffix=".tmp", dir=parent)
            try:
                with os.fdopen(fd, "w", encoding=encoding, newline=newline) as fh:
                    fh.write(content)
                os.replace(tmp_name, full)
            finally:
                try:
                    os.unlink(tmp_name)
                except FileNotFoundError:
                    pass
        else:
            with open(full, "w", encoding=encoding, newline=newline) as fh:
                fh.write(content)
    except Exception:
        if code == 0:
            code = 1
        if way == "fallback" and not reason:
            reason = "error"
        raise
    finally:
        write_stat(step, way, (time.perf_counter() - t0) * 1000.0, code, reason, "write-text")


def mkdir(path: str | os.PathLike[str], permanent: bool = True) -> None:
    full = _full(path)
    if os.path.isdir(full):
        return
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_operation("mkdir"):
            argv = ["mkdir", full]
            if permanent:
                argv.append("--permanent")
            res = invoke_json("mkdir", argv, allow_exit_codes=(0,), step="mkdir", no_stat=True)
            if res["available"]:
                way = "filedo"
                code = res["exit_code"]
                if not res["ok"]:
                    raise OSError(f"filedo mkdir failed for '{path}' (exit {code}): {res['friction']}")
                return
            reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        os.makedirs(full, exist_ok=True)
        code = 0
    except Exception:
        if code == 0:
            code = 1
        if way == "fallback" and not reason:
            reason = "error"
        raise
    finally:
        write_stat("mkdir", way, (time.perf_counter() - t0) * 1000.0, code, reason, "mkdir")


def delete(
    path: str | os.PathLike[str],
    permanent: bool = True,
    no_undo: bool = True,
    missing_ok: bool = True,
) -> None:
    full = _full(path)
    if missing_ok and not os.path.lexists(full):
        return
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_operation("delete"):
            argv = ["delete", full, "--yes"]
            if permanent:
                argv.append("--permanent")
            if no_undo:
                argv.append("--no-undo")
            allowed = (0, 11) if missing_ok else (0,)
            res = invoke_json("delete", argv, allow_exit_codes=allowed, step="delete", no_stat=True)
            if res["available"]:
                way = "filedo"
                code = res["exit_code"]
                if not res["ok"]:
                    raise OSError(f"filedo delete failed for '{path}' (exit {code}): {res['friction']}")
                return
            reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        try:
            os.unlink(full)
        except FileNotFoundError:
            if not missing_ok:
                raise
        code = 0
    except Exception:
        if code == 0:
            code = 1
        if way == "fallback" and not reason:
            reason = "error"
        raise
    finally:
        write_stat("delete", way, (time.perf_counter() - t0) * 1000.0, code, reason, "delete")


def touch(path: str | os.PathLike[str], create: bool = False) -> None:
    full = _full(path)
    if create and not os.path.exists(full):
        if has_option("touch", "--create"):
            res = invoke_json("touch", ["touch", full, "--create", "--permanent"], step="touch-create")
            if res["ok"]:
                return
        write_text(full, "", replace=False, newline="\n")
        return
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_operation("touch"):
            res = invoke_json("touch", ["touch", full, "--permanent"], allow_exit_codes=(0,), step="touch", no_stat=True)
            if res["available"]:
                way = "filedo"
                code = res["exit_code"]
                if not res["ok"]:
                    raise OSError(f"filedo touch failed for '{path}' (exit {code}): {res['friction']}")
                return
            reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        Path(full).touch(exist_ok=create)
        code = 0
    except Exception:
        if code == 0:
            code = 1
        if way == "fallback" and not reason:
            reason = "error"
        raise
    finally:
        write_stat("touch", way, (time.perf_counter() - t0) * 1000.0, code, reason, "touch")


def file_size(path: str | os.PathLike[str]) -> int:
    full = _full(path)
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_operation("info"):
            res = invoke_json("info", [full, "info"], allow_exit_codes=(0, 11), step="info", no_stat=True)
            if res["available"]:
                way = "filedo"
                code = res["exit_code"]
                if code == 11:
                    raise FileNotFoundError(f"File not found: '{path}'")
                parsed = res["json"] or {}
                data = parsed.get("data") or {}
                nums = parsed.get("numbers") or {}
                if res["ok"] and isinstance(data, dict):
                    sz = data.get("sizeBytes")
                    if sz is None and isinstance(nums, dict):
                        sz = nums.get("sizeBytes")
                    return int(sz or 0)
                raise OSError(f"filedo info failed for '{path}' (exit {code}): {res['friction']}")
            reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        code = 0
        return os.path.getsize(full)
    except FileNotFoundError:
        raise
    except Exception:
        if code == 0:
            code = 1
        if way == "fallback" and not reason:
            reason = "error"
        raise
    finally:
        write_stat("info", way, (time.perf_counter() - t0) * 1000.0, code, reason, "info")


def _parse_duration_seconds(duration: str | float) -> tuple[str, float]:
    if isinstance(duration, (int, float)):
        secs = max(0.0, float(duration))
        return f"{max(0, int(round(secs * 1000.0)))}ms", secs
    text = str(duration).strip()
    if text.endswith("ms"):
        val = float(text[:-2])
        return text, max(0.0, val / 1000.0)
    if text.endswith("s"):
        val = float(text[:-1])
        return text, max(0.0, val)
    if text.endswith("m"):
        val = float(text[:-1])
        return text, max(0.0, val * 60.0)
    if text.endswith("h"):
        val = float(text[:-1])
        return text, max(0.0, val * 3600.0)
    raise ValueError(f"Unsupported duration format: {duration!r}")


def exists(path: str | os.PathLike[str], follow_links: bool = False) -> bool:
    """Test whether ``path`` exists via ``filedo exists``, falling back to ``os.path.exists``."""
    full = _full(path)
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        can_resolve = (not follow_links) or has_option("exists", "--resolve")
        if has_operation("exists") and can_resolve:
            argv = ["exists", full]
            if follow_links:
                argv.append("--resolve")
            res = invoke_json("exists", argv, allow_exit_codes=(0, 11), step="exists", no_stat=True)
            if res["available"]:
                code = res["exit_code"]
                data = (res["json"] or {}).get("data") if isinstance(res["json"], dict) else None
                paths = data.get("paths") if isinstance(data, dict) else None
                if res["ok"] and isinstance(paths, list) and paths and isinstance(paths[0], dict) and "exists" in paths[0]:
                    way = "filedo"
                    return bool(paths[0]["exists"])
                reason = "filedo-failed"
            else:
                reason = _fallback_reason("op-missing")
        else:
            reason = "option-missing" if has_operation("exists") else _fallback_reason("op-missing")
        code = 0
        return os.path.exists(full)
    finally:
        write_stat("exists", way, (time.perf_counter() - t0) * 1000.0, code, reason, "exists")


def wait_for(duration: str | float) -> bool:
    """Wait for ``duration`` via ``filedo wait --for``, falling back to ``time.sleep``."""
    dur_str, secs = _parse_duration_seconds(duration)
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_option("wait", "--for"):
            res = invoke_json("wait", ["wait", "--for", dur_str], allow_exit_codes=(0,), step="wait-for", no_stat=True)
            if res["available"]:
                code = res["exit_code"]
                if res["ok"]:
                    way = "filedo"
                    return True
                reason = "filedo-failed"
            else:
                reason = _fallback_reason("op-missing")
        else:
            reason = "option-missing" if has_operation("wait") else _fallback_reason("op-missing")
        if secs > 0:
            time.sleep(secs)
        code = 0
        return True
    finally:
        write_stat("wait-for", way, (time.perf_counter() - t0) * 1000.0, code, reason, "wait")


def list_files(
    root: str | os.PathLike[str],
    name: str = "*",
    recurse: bool = True,
    max_depth: int | None = None,
    include_hidden: bool = False,
) -> list[Path]:
    """List files under ``root`` via ``filedo list``, falling back to native ``os.walk``.

    Passes ``--exclude-hidden`` when advertised and ``include_hidden`` is false. Builds advertising
    ``--exclude-hidden`` and ``--links`` also accept ``answeredBy == "walk"`` without bypassing on
    stopped ``filedoserv``.
    ``max_depth`` matches directory descent depth: ``0`` lists files directly under ``root``,
    ``1`` includes immediate subdirectories, and so on.
    """
    full = _full(root)
    if not os.path.isdir(full):
        return []
    step = "list-files-recurse" if recurse else "list-files"
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        has_exclude_hidden = has_option("list", "--exclude-hidden")
        can_walk = has_exclude_hidden and has_option("list", "--links")
        if os.environ.get("FILEDO_CLI_NO_SERVICE") == "1" and not can_walk:
            reason = "no-service"
        elif has_operation("list"):
            argv = ["list", full]
            if os.environ.get("FILEDO_CLI_NO_SERVICE") == "1" and has_option("list", "--full-walk"):
                argv.append("--full-walk")
            if not recurse:
                argv.extend(["--depth", "1"])
            elif max_depth is not None:
                argv.extend(["--depth", str(max(1, max_depth + 1))])
            if name and name != "*":
                argv.extend(["--name", name])
            argv.extend(["--type", "file"])
            if not include_hidden and has_exclude_hidden:
                argv.append("--exclude-hidden")
            res = invoke_json("list", argv, allow_exit_codes=(0, 11), step=step, no_stat=True)
            if res["available"]:
                code = res["exit_code"]
                if code == 11:
                    way = "filedo"
                    return []
                parsed = res["json"] or {}
                data = parsed.get("data") or {}
                nums = parsed.get("numbers") or {}
                answered_ok = data.get("answeredBy") in ("index", "walk") if can_walk else data.get("answeredBy") == "index"
                if (
                    res["ok"]
                    and isinstance(data, dict)
                    and answered_ok
                    and not data.get("truncated")
                    and not data.get("incomplete")
                    and int((nums or {}).get("unreadableEntries") or 0) == 0
                ):
                    way = "filedo"
                    base = Path(full)
                    return [base / str(e["path"]) for e in (data.get("files") or []) if isinstance(e, dict) and e.get("path")]
                if res["ok"] and isinstance(data, dict) and not answered_ok:
                    reason = "no-service"
                else:
                    reason = "partial-result" if res["ok"] else "filedo-failed"
            else:
                reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        code = 0
        out: list[Path] = []
        root_trim = full.rstrip("\\/")
        root_depth = root_trim.count(os.sep)
        for dirpath, dirnames, filenames in os.walk(full):
            if not recurse:
                dirnames[:] = []
            elif max_depth is not None:
                depth = dirpath.rstrip("\\/").count(os.sep) - root_depth
                if depth >= max_depth:
                    dirnames[:] = []
            for fn in filenames:
                if name and name != "*" and not fnmatch.fnmatch(fn, name):
                    continue
                out.append(Path(dirpath) / fn)
        return out
    finally:
        write_stat(step, way, (time.perf_counter() - t0) * 1000.0, code, reason, "list")


def list_dirs(
    root: str | os.PathLike[str],
    name: str = "*",
    include_hidden: bool = False,
) -> list[Path]:
    full = _full(root)
    if not os.path.isdir(full):
        return []
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        has_exclude_hidden = has_option("list", "--exclude-hidden")
        can_walk = has_exclude_hidden and has_option("list", "--links")
        if os.environ.get("FILEDO_CLI_NO_SERVICE") == "1" and not can_walk:
            reason = "no-service"
        elif has_operation("list"):
            argv = ["list", full, "--depth", "1"]
            if os.environ.get("FILEDO_CLI_NO_SERVICE") == "1" and has_option("list", "--full-walk"):
                argv.append("--full-walk")
            if name and name != "*":
                argv.extend(["--name", name])
            argv.extend(["--type", "dir"])
            if not include_hidden and has_exclude_hidden:
                argv.append("--exclude-hidden")
            res = invoke_json("list", argv, allow_exit_codes=(0, 11), step="list-dirs", no_stat=True)
            if res["available"]:
                code = res["exit_code"]
                if code == 11:
                    way = "filedo"
                    return []
                parsed = res["json"] or {}
                data = parsed.get("data") or {}
                nums = parsed.get("numbers") or {}
                answered_ok = data.get("answeredBy") in ("index", "walk") if can_walk else data.get("answeredBy") == "index"
                if (
                    res["ok"]
                    and isinstance(data, dict)
                    and answered_ok
                    and not data.get("truncated")
                    and not data.get("incomplete")
                    and int((nums or {}).get("unreadableEntries") or 0) == 0
                ):
                    way = "filedo"
                    base = Path(full)
                    return [base / str(e["path"]) for e in (data.get("entries") or []) if isinstance(e, dict) and e.get("path")]
                if res["ok"] and isinstance(data, dict) and not answered_ok:
                    reason = "no-service"
                else:
                    reason = "partial-result" if res["ok"] else "filedo-failed"
            else:
                reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        code = 0
        out: list[Path] = []
        for entry in Path(full).iterdir():
            if not entry.is_dir():
                continue
            if name and name != "*" and not fnmatch.fnmatch(entry.name, name):
                continue
            out.append(entry)
        return out
    finally:
        write_stat("list-dirs", way, (time.perf_counter() - t0) * 1000.0, code, reason, "list")


def wait_absent(path: str | os.PathLike[str], timeout_ms: int = 100, poll_ms: int = 50) -> bool:
    full = _full(path)
    t0 = time.perf_counter()
    way = "fallback"
    code = 0
    reason = ""
    try:
        if has_operation("wait"):
            argv = [
                "wait",
                full,
                "--absent",
                "--timeout",
                f"{max(1, int(timeout_ms))}ms",
                "--poll",
                f"{max(1, int(poll_ms))}ms",
            ]
            res = invoke_json("wait", argv, allow_exit_codes=(0, 2), step="wait-absent", no_stat=True)
            if res["available"]:
                way = "filedo"
                code = res["exit_code"]
                if code == 0:
                    return True
                if code == 2:
                    return False
                reason = "filedo-failed"
                way = "fallback"
            else:
                reason = _fallback_reason("op-missing")
        else:
            reason = _fallback_reason("op-missing")
        time.sleep(max(0.0, timeout_ms / 1000.0))
        code = 0
        return not os.path.exists(full)
    finally:
        write_stat("wait-absent", way, (time.perf_counter() - t0) * 1000.0, code, reason, "wait")
