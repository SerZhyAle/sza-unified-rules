'use strict';
// Fast Antigravity hook dispatcher & pre-filter for the sza plugin (~25 ms vs ~230 ms pwsh cold start).
// Canon file: the Antigravity plugin's hooks.json runs it through the plugin's `hooks` link, so there is
// no second copy. Keeps hooks/*.ps1 authoritative while skipping PowerShell startup on >95% of calls, tracks manual
// session occupancy for pq, and auto-injects matching .claude/rules/*.md files once per conversation.

const fs = require('fs');
const path = require('path');
const os = require('os');
const { spawnSync } = require('child_process');

const mode = process.argv[2] || '';
function isTruthyFlag(val) {
  return ['1', 'true', 'on', 'yes'].includes(String(val || '').trim().toLowerCase());
}
const hooksOff = isTruthyFlag(process.env.SZA_HOOKS_OFF);
function agentMessagesOff() {
  return hooksOff || isTruthyFlag(process.env.SZA_NO_AGENT_MESSAGES_HOOK);
}

function allowPreTool() {
  process.stdout.write('{"decision":"allow"}\n');
  process.exit(0);
}

function allowStop() {
  process.stdout.write('{"decision":"allow"}\n');
  process.exit(0);
}

function emptyPreInv() {
  process.stdout.write('{}\n');
  process.exit(0);
}

function findRepoRoot(startPath) {
  if (!startPath) return null;
  let dir = startPath;
  try {
    const st = fs.statSync(dir);
    if (!st.isDirectory()) dir = path.dirname(dir);
  } catch {
    dir = path.dirname(dir);
  }
  while (dir) {
    if (fs.existsSync(path.join(dir, '.sza-canon.json')) || fs.existsSync(path.join(dir, '.git'))) {
      return dir;
    }
    const parent = path.dirname(dir);
    if (!parent || parent === dir) break;
    dir = parent;
  }
  return null;
}

function globToRegExp(glob) {
  const norm = glob.trim().replace(/\\/g, '/').replace(/^\.\//, '');
  let re = '^';
  for (let i = 0; i < norm.length; i++) {
    const ch = norm[i];
    if (ch === '*') {
      if (norm[i + 1] === '*') {
        if (norm[i + 2] === '/') {
          re += '(?:.*/)?';
          i += 2;
        } else {
          re += '.*';
          i += 1;
        }
      } else {
        re += '[^/]*';
      }
    } else if (ch === '?') {
      re += '[^/]';
    } else if ('.+^${}()|[]\\'.includes(ch)) {
      re += '\\' + ch;
    } else {
      re += ch;
    }
  }
  re += '$';
  return new RegExp(re, 'i');
}

function parseAreaRulePaths(content) {
  const m = content.match(/^\uFEFF?---\r?\n([\s\S]*?)\r?\n---/);
  if (!m) return null;
  const fm = m[1];
  const lines = fm.split(/\r?\n/);
  const globs = [];
  let inPaths = false;
  for (const line of lines) {
    if (/^paths\s*:\s*$/.test(line)) {
      inPaths = true;
      continue;
    }
    const inline = line.match(/^paths\s*:\s*\[(.*)\]\s*$/);
    if (inline) {
      for (const item of inline[1].split(',')) {
        const cleaned = item.trim().replace(/^['"]|['"]$/g, '');
        if (cleaned) globs.push(cleaned);
      }
      return globs;
    }
    if (inPaths) {
      const item = line.match(/^\s*-\s*(.+?)\s*$/);
      if (item) {
        const cleaned = item[1].replace(/^['"]|['"]$/g, '');
        if (cleaned) globs.push(cleaned);
      } else if (/^\S/.test(line)) {
        inPaths = false;
      }
    }
  }
  return globs.length > 0 ? globs : null;
}

function queueMatchingAreaRules(targetFile, artifactDir) {
  if (!targetFile || !artifactDir) return;
  try {
    const repoRoot = findRepoRoot(targetFile);
    if (!repoRoot) return;
    const rulesDir = path.join(repoRoot, '.claude', 'rules');
    if (!fs.existsSync(rulesDir)) return;
    const rel = path.relative(repoRoot, path.resolve(targetFile)).replace(/\\/g, '/');
    if (!rel || rel.startsWith('..')) return;

    const sysGen = path.join(artifactDir, '.system_generated');
    if (!fs.existsSync(sysGen)) fs.mkdirSync(sysGen, { recursive: true });
    const loadedFile = path.join(sysGen, 'sza-loaded-area-rules.json');
    const pendingFile = path.join(sysGen, 'sza-pending-area-rules.json');

    let loaded = [];
    try { loaded = JSON.parse(fs.readFileSync(loadedFile, 'utf8')); } catch {}
    let pending = [];
    try { pending = JSON.parse(fs.readFileSync(pendingFile, 'utf8')); } catch {}

    const entries = fs.readdirSync(rulesDir).filter(f => f.toLowerCase().endsWith('.md')).sort();
    let pendingChanged = false;
    let loadedChanged = false;
    const resolvedTarget = path.resolve(targetFile).toLowerCase();
    for (const f of entries) {
      const full = path.join(rulesDir, f);
      if (path.resolve(full).toLowerCase() === resolvedTarget) {
        if (!loaded.includes(full)) { loaded.push(full); loadedChanged = true; }
        continue;
      }
      if (loaded.includes(full) || pending.includes(full)) continue;
      let text = '';
      try { text = fs.readFileSync(full, 'utf8'); } catch { continue; }
      const globs = parseAreaRulePaths(text);
      if (!globs) continue;
      if (globs.some(g => globToRegExp(g).test(rel))) {
        pending.push(full);
        pendingChanged = true;
      }
    }
    if (loadedChanged) {
      fs.writeFileSync(loadedFile, JSON.stringify(loaded), 'utf8');
    }
    if (pendingChanged) {
      fs.writeFileSync(pendingFile, JSON.stringify(pending), 'utf8');
    }
  } catch {}
}

function countLinesExceeded(filePath, limit) {
  try {
    const st = fs.statSync(filePath);
    if (!st.isFile() || st.size < limit * 2) return false;
    const fd = fs.openSync(filePath, 'r');
    const buf = Buffer.allocUnsafe(65536);
    let lines = 0;
    try {
      let bytesRead = 0;
      while ((bytesRead = fs.readSync(fd, buf, 0, buf.length, null)) > 0) {
        for (let i = 0; i < bytesRead; i++) {
          if (buf[i] === 10) {
            lines++;
            if (lines > limit) return true;
          }
        }
      }
    } finally {
      fs.closeSync(fd);
    }
    return lines > limit;
  } catch {
    return false;
  }
}

function delegatePwsh(scriptName, rawInput, fallbackJson) {
  const out = runHook(scriptName, rawInput, 9000);
  process.stdout.write((out || fallbackJson) + '\n');
  process.exit(0);
}

// Returns the hook's JSON verdict, or '' when it gave none. A hook that refuses with exit 2 and stderr
// (guard-host-gui) is turned into the Antigravity deny shape.
function runHook(scriptName, rawInput, timeout) {
  try {
    const res = spawnSync('pwsh', ['-NoProfile', '-File', path.join(__dirname, scriptName)], {
      input: rawInput,
      encoding: 'utf8',
      timeout
    });
    if (res.status === 2) {
      return JSON.stringify({ decision: 'deny', reason: (res.stderr || '').trim() });
    }
    return (res.stdout || '').trim();
  } catch {
    return '';
  }
}

// The command heads the own-programs guard can refuse, read from the family table at run time so this
// pre-filter cannot fall behind it. Any read error returns false (allow).
function mayBeGuarded(cmd) {
  try {
    const file = process.env.SZA_OWN_PROGRAMS_FAMILIES ||
      path.join(__dirname, '..', 'tools', 'own-programs-families.json');
    const spec = JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
    const heads = new Set();
    const triggers = [];
    for (const fam of spec.families) {
      if (fam.guard !== true) continue;
      for (const rule of fam.guardRules || []) {
        if (rule.agyTriggerRegex) {
          triggers.push(new RegExp(String(rule.agyTriggerRegex), 'is'));
          continue;
        }
        for (const h of rule.heads || []) heads.add(String(h).replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
      }
    }
    if (heads.size > 0 && new RegExp(`(?<![\\w-])(?:${[...heads].join('|')})(?:\\.exe)?(?![\\w-])`, 'i').test(cmd)) {
      return true;
    }
    return triggers.some(rx => rx.test(cmd));
  } catch {
    return false;
  }
}

function ownProgramsGuardOff() {
  const value = name => String(process.env[name] || '').trim().toLowerCase();
  return ['0', 'false', 'off', 'no'].includes(value('SZA_OWN_PROGRAMS_GUARD')) ||
    ['1', 'true', 'on', 'yes'].includes(value('SZA_NO_OWN_PROGRAMS_GUARD'));
}

// Same trigger strings as the guard-host-gui pre-filter in hooks.json.
const hostGuiPattern = /selftest|--self-test|PresentationFramework|PresentationCore|System\.Windows\.Forms|ShowDialog|Application\]::Run|MessageBox\]::Show|temp[\\/].*\.ps1|shutdown|(?:restart|stop)-computer|SetSuspendState|nircmd|\bpower\s|\bdevice\s|media_session|media\s+volume|keyevent|volume_music|volume_ring|volume_alarm|-avd|emulator\.exe|emulator\s+@|emulators\s|emulator\s+start|qemu-system/i;

// Same words as prefilter-host-gui.sh: a script the command names, or a library beside it, could show a window.
// The guard judges; this only decides whether it is started.
const windowWords = /CopyFromScreen|PrintWindow|SendInput|SetCursorPos|mouse_event|keybd_event|SetForegroundWindow|gdigrab|SendKeys|PresentationFramework|System\.Windows\.Forms|UiForm/i;

function namesWindowScript(cmd, cwd) {
  const read = file => { try { return fs.readFileSync(file, 'utf8'); } catch { return ''; } };
  const base = cwd ? String(cwd) : process.cwd();
  for (const [name] of cmd.matchAll(/[^\s"',;()]+\.ps1/gi)) {
    const file = path.resolve(base, name);
    const text = read(file);
    if (windowWords.test(text)) return true;
    for (const lib of text.matchAll(/^\s*\.\s.*?([\w./\\-]+\.ps1)/gm)) {
      if (windowWords.test(read(path.join(path.dirname(file), lib[1])))) return true;
    }
  }
  return false;
}

const AGENT_MSG_FILENAME_RX = /^\d{8}T\d{9}Z_(stop|pause|attention|info)_(agent|project|ticket)_([A-Za-z0-9\-]+)_([A-Za-z0-9\-]+)\.json$/;

function normalizeAgentKey(val) {
  if (val == null) return '';
  const trimmed = String(val).trim();
  if (!trimmed) return '';
  const safe = trimmed.replace(/[^A-Za-z0-9\-]/g, '-').replace(/-{2,}/g, '-').replace(/^-+|-+$/g, '');
  return safe || 'unknown';
}

function toEnvNameList(val) {
  if (val == null) return [];
  if (typeof val === 'string') {
    const t = val.trim();
    return t ? [t] : [];
  }
  if (Array.isArray(val)) {
    const out = [];
    for (const item of val) {
      if (item == null) continue;
      const t = String(item).trim();
      if (t) out.push(t);
    }
    return out;
  }
  const single = String(val).trim();
  return single ? [single] : [];
}

function firstEnvValue(names) {
  for (const name of names) {
    if (!name) continue;
    const v = process.env[name];
    if (v != null) {
      const t = String(v).trim();
      if (t) return t;
    }
  }
  return '';
}

function readAgentMessagesConfig() {
  let messagesDir = '';
  let idEnv = [];
  let projectEnv = [];
  let ticketEnv = [];
  let registryPath = '';

  let settingsPath = '';
  const stateDir = String(process.env.FILEDO_STATE_DIR || '').trim();
  if (stateDir) {
    settingsPath = path.join(stateDir, 'cli-settings.json');
  } else {
    const localApp = String(process.env.LOCALAPPDATA || '').trim();
    if (localApp) {
      settingsPath = path.join(localApp, 'FileDO', 'state', 'cli-settings.json');
    }
  }

  if (settingsPath) {
    try {
      const rawCfg = fs.readFileSync(settingsPath, 'utf8').replace(/^\uFEFF/, '');
      if (rawCfg.trim()) {
        const doc = JSON.parse(rawCfg);
        const agents = doc && doc.agents;
        if (agents && typeof agents === 'object') {
          if (typeof agents.messagesDir === 'string' && agents.messagesDir.trim()) {
            messagesDir = agents.messagesDir.trim();
          }
          idEnv = toEnvNameList(agents.idEnv);
          projectEnv = toEnvNameList(agents.projectEnv);
          ticketEnv = toEnvNameList(agents.ticketEnv);
          const registry = agents.activityRegistry;
          if (registry && typeof registry.path === 'string') registryPath = registry.path.trim();
        }
      }
    } catch {}
  }

  const overrideDir = String(process.env.SZA_AGENT_MESSAGES_DIR || '').trim();
  if (overrideDir) messagesDir = overrideDir;

  return {
    configured: Boolean(messagesDir),
    messagesDir,
    idEnv,
    projectEnv,
    ticketEnv,
    registryPath
  };
}

// The registry key of a repository root - the project name `filedo agents list` prints - or ''.
function registryKeyFor(registryPath, repoRoot) {
  if (!registryPath || !repoRoot) return '';
  try {
    const norm = p => String(p || '').replace(/\\/g, '/').replace(/\/+$/, '').toLowerCase();
    const doc = JSON.parse(fs.readFileSync(registryPath, 'utf8').replace(/^\uFEFF/, ''));
    const hit = (doc.repos || []).find(r => r && norm(r.path) === norm(repoRoot));
    return hit && hit.key ? String(hit.key).trim() : '';
  } catch {
    return '';
  }
}

function findProfileInfo(startDir) {
  let repoRoot = '';
  let projectName = '';
  let envPrefix = 'SZA';

  let dir = String(startDir || '').trim();
  if (dir) {
    try {
      const st = fs.statSync(dir);
      if (!st.isDirectory()) dir = path.dirname(dir);
      dir = path.resolve(dir);
    } catch {
      dir = path.dirname(path.resolve(dir));
    }
  }

  if (dir) {
    let cur = dir;
    while (cur) {
      const profilePath = path.join(cur, '.sza-profile.json');
      if (fs.existsSync(profilePath)) {
        repoRoot = cur;
        try {
          const rawProfile = fs.readFileSync(profilePath, 'utf8').replace(/^\uFEFF/, '');
          const cfg = JSON.parse(rawProfile);
          if (cfg && typeof cfg.projectName === 'string' && cfg.projectName.trim()) {
            projectName = cfg.projectName.trim();
          }
          if (cfg && typeof cfg.envPrefix === 'string' && cfg.envPrefix.trim()) {
            envPrefix = cfg.envPrefix.trim();
          }
        } catch {}
        break;
      }
      const parent = path.dirname(cur);
      if (!parent || parent === cur) break;
      cur = parent;
    }

    if (!repoRoot) {
      cur = dir;
      while (cur) {
        if (fs.existsSync(path.join(cur, '.sza-canon.json')) || fs.existsSync(path.join(cur, '.git'))) {
          repoRoot = cur;
          break;
        }
        const parent = path.dirname(cur);
        if (!parent || parent === cur) break;
        cur = parent;
      }
    }
  }

  return { repoRoot, projectName, envPrefix };
}

function resolveEffectiveCwd(payload, args) {
  if (payload && payload.cwd && String(payload.cwd).trim()) return String(payload.cwd).trim();
  if (args && args.Cwd && String(args.Cwd).trim()) return String(args.Cwd).trim();
  if (args && args.Path && String(args.Path).trim()) {
    try { return path.dirname(String(args.Path).trim()); } catch {}
  }
  if (payload && Array.isArray(payload.workspacePaths) && payload.workspacePaths.length > 0 && String(payload.workspacePaths[0]).trim()) {
    return String(payload.workspacePaths[0]).trim();
  }
  const envDir = firstEnvValue(['SZA_PROJECT_ROOT', 'CLAUDE_PROJECT_DIR']);
  if (envDir) return envDir;
  try { return process.cwd(); } catch { return ''; }
}

function buildAgentMessagesInput(payload, args, rawInput) {
  const effectiveCwd = (payload && payload.cwd)
    || (args && args.Cwd)
    || (payload && Array.isArray(payload.workspacePaths) && payload.workspacePaths[0])
    || '';
  const effectiveConvId = (payload && (payload.conversation_id || payload.conversationId)) || '';
  const needCwd = Boolean((!payload || !payload.cwd) && effectiveCwd);
  const needConv = Boolean((!payload || !payload.conversation_id) && effectiveConvId);
  if (!needCwd && !needConv) return rawInput;
  const next = { ...payload };
  if (needCwd) next.cwd = String(effectiveCwd);
  if (needConv) next.conversation_id = String(effectiveConvId);
  return JSON.stringify(next);
}

// Fast pure-Node AGENT-MESSAGES filename prefilter: never opens any JSON message body.
function hasMatchingAgentMessage(payload, args) {
  try {
    if (agentMessagesOff()) return false;
    const cfg = readAgentMessagesConfig();
    if (!cfg.configured) return false;
    let entries;
    try {
      entries = fs.readdirSync(path.join(cfg.messagesDir, 'messages'));
    } catch {
      return false;
    }
    const candidates = [];
    for (const fileName of entries) {
      if (!fileName.endsWith('.json') || fileName.includes('.tmp-')) continue;
      const m = AGENT_MSG_FILENAME_RX.exec(fileName);
      if (m) candidates.push({ targetType: m[2], targetKey: m[3] });
    }
    if (candidates.length === 0) return false;

    const profile = findProfileInfo(resolveEffectiveCwd(payload, args));
    const prefix = profile.envPrefix || 'SZA';

    const idCandidates = [...cfg.idEnv, 'SZA_AGENT_ID'];
    if (prefix && prefix.toUpperCase() !== 'SZA') idCandidates.push(`${prefix}_AGENT_ID`);
    idCandidates.push('CLAUDE_CODE_SESSION_ID');
    let agentId = firstEnvValue(idCandidates);
    if (!agentId && payload) {
      const sid = payload.session_id || payload.conversation_id || payload.conversationId || '';
      if (sid) agentId = String(sid).trim();
    }

    const projCandidates = [...cfg.projectEnv, 'SZA_PROJECT_KEY', 'SZA_PROJECT_NAME'];
    if (prefix && prefix.toUpperCase() !== 'SZA') {
      projCandidates.push(`${prefix}_PROJECT_KEY`, `${prefix}_PROJECT_NAME`);
    }
    let project = firstEnvValue(projCandidates);
    if (!project && candidates.some(c => c.targetType === 'project')) {
      project = registryKeyFor(cfg.registryPath, profile.repoRoot);
    }
    if (!project && profile.projectName) project = profile.projectName;
    if (!project && profile.repoRoot) {
      try { project = path.basename(profile.repoRoot.replace(/[\\/]+$/, '')); } catch {}
    }

    const tickCandidates = [...cfg.ticketEnv, 'SZA_PASS_TICKET', 'SZA_TICKET_ID'];
    if (prefix && prefix.toUpperCase() !== 'SZA') {
      tickCandidates.push(`${prefix}_PASS_TICKET`, `${prefix}_TICKET_ID`);
    }
    const ticket = firstEnvValue(tickCandidates);

    const agentKey = normalizeAgentKey(agentId).toLowerCase();
    const projectKey = normalizeAgentKey(project).toLowerCase();
    const ticketKey = normalizeAgentKey(ticket).toLowerCase();

    for (const cand of candidates) {
      const normKey = normalizeAgentKey(cand.targetKey).toLowerCase();
      if (cand.targetType === 'agent') {
        if (!agentKey) return true;
        if (normKey === agentKey) return true;
      } else if (cand.targetType === 'project') {
        if (projectKey && normKey === projectKey) return true;
      } else if (cand.targetType === 'ticket') {
        if (ticketKey && normKey === ticketKey) return true;
      }
    }
    return false;
  } catch {
    return false;
  }
}

// Runs a chain of guards sharing one 9 s deadline inside the 10 s hook timeout.
// First deny wins (retaining any prior allow notice); allow reasons and overwrite objects merge.
function runGuardChain(entries, defaultInput) {
  const deadline = Date.now() + 9000;
  const reasons = [];
  let mergedOverwrite = null;
  let lastAllow = null;
  for (const entry of entries) {
    const script = typeof entry === 'string' ? entry : entry.script;
    const input = typeof entry === 'string' ? defaultInput : (entry.input != null ? entry.input : defaultInput);
    const left = deadline - Date.now();
    if (left < 500) break;
    const out = runHook(script, input, left);
    let verdict = null;
    try { verdict = JSON.parse(out); } catch { continue; }
    if (!verdict || typeof verdict !== 'object') continue;
    if (verdict.decision === 'deny') {
      if (reasons.length > 0) {
        const denyReason = verdict.reason ? `${verdict.reason} | ${reasons.join(' | ')}` : reasons.join(' | ');
        process.stdout.write(JSON.stringify({ ...verdict, reason: denyReason }) + '\n');
      } else {
        process.stdout.write(out + '\n');
      }
      process.exit(0);
    }
    lastAllow = verdict;
    if (verdict.reason) reasons.push(String(verdict.reason));
    if (verdict.overwrite && typeof verdict.overwrite === 'object' && !Array.isArray(verdict.overwrite)) {
      mergedOverwrite = { ...(mergedOverwrite || {}), ...verdict.overwrite };
    }
  }
  if (reasons.length > 0 || mergedOverwrite) {
    const combined = { ...(lastAllow || {}), decision: 'allow' };
    if (reasons.length > 0) combined.reason = reasons.join('\n');
    if (mergedOverwrite) combined.overwrite = mergedOverwrite;
    process.stdout.write(JSON.stringify(combined) + '\n');
    process.exit(0);
  }
  allowPreTool();
}

function collectCommandGuards(args, cwd) {
  const cmd = args.CommandLine ? String(args.CommandLine) : '';
  const scripts = [];
  if (args.IsDaemon === true) scripts.push('guard-fire-and-forget.ps1');
  if (!ownProgramsGuardOff() && mayBeGuarded(cmd)) scripts.push('nudge-own-programs.ps1');
  if (hostGuiPattern.test(cmd) || /UiForm/i.test(cmd) || namesWindowScript(cmd, cwd)) scripts.push('guard-host-gui.ps1');
  return scripts;
}

function collectFileEditGuards(args) {
  const p = args.Path ? String(args.Path) : '';
  const base = path.basename(p);
  const scripts = [];
  if (String(process.env.SZA_PASS_ALLOWED_DOMAINS || '').trim()) {
    scripts.push('guard-domain-scope.ps1');
  }
  if (['CLAUDE.md', 'AGENTS.md', 'GEMINI.md', 'MEMORY.md'].includes(base)) {
    scripts.push('guard-rules-budget.ps1');
  }
  return scripts;
}

const filedoMutatingHostFields = {
  write_text: ['host'],
  replace_text: ['host'],
  delete: ['host'],
  undo: ['host'],
  android_packages: ['host'],
  power: ['host'],
  copy: ['host', 'to-host'],
  copy_batch: ['host', 'to-host'],
  move: ['host', 'to-host', 'from-host'],
  move_batch: ['host', 'to-host', 'from-host']
};

function hasRemoteFileDoMutation(args) {
  if (String(args.ServerName || '').trim().toLowerCase() !== 'filedo') return false;
  const tool = String(args.ToolName || '').trim();
  const fields = filedoMutatingHostFields[tool];
  if (!fields) return false;
  let toolArgs = args.Arguments;
  if (typeof toolArgs === 'string') {
    if (!toolArgs.trim()) return false;
    try { toolArgs = JSON.parse(toolArgs); } catch { return false; }
  }
  if (!toolArgs || typeof toolArgs !== 'object' || Array.isArray(toolArgs)) return false;
  if (toolArgs['dry-run'] === true) return false;
  if (tool === 'android_packages' && !String(toolArgs.install || '').trim()) return false;
  if (tool === 'power') {
    const action = String(toolArgs.action || '').trim().toLowerCase();
    if (action === 'status' || action === 'wake') return false;
    const host = String(toolArgs.host || '').trim().toLowerCase();
    // Without a host it is this PC: the guard refuses these actions without the owner's word.
    if (!host || host === 'local') return ['shutdown', 'restart', 'sleep', 'hibernate', 'screen-off'].includes(action);
  }
  if (tool === 'undo') {
    const rid = toolArgs['run-id'];
    if (rid == null || String(rid).trim() === '' || !(Number(rid) > 0)) return false;
  }
  for (const field of fields) {
    if (!Object.prototype.hasOwnProperty.call(toolArgs, field)) continue;
    const val = toolArgs[field];
    if (val == null) continue;
    const trimmed = String(val).trim();
    if (trimmed && trimmed.toLowerCase() !== 'local') return true;
  }
  return false;
}

// The FileDO functions that start a program; of `task` only the action that registers one.
function startsFileDoProgram(args) {
  if (String(args.ServerName || '').trim().toLowerCase() !== 'filedo') return false;
  const tool = String(args.ToolName || '').trim();
  if (tool === 'run_program' || tool === 'run_chain') return true;
  if (tool !== 'task') return false;
  let toolArgs = args.Arguments;
  if (typeof toolArgs === 'string') {
    try { toolArgs = JSON.parse(toolArgs); } catch { return false; }
  }
  return Boolean(toolArgs) && toolArgs.action === 'register';
}

let raw = '';
try {
  raw = fs.readFileSync(0, 'utf8');
} catch {
  if (mode === 'pretool') allowPreTool();
  if (mode === 'stop') allowStop();
  emptyPreInv();
}

if (hooksOff || !raw.trim()) {
  if (mode === 'pretool') allowPreTool();
  if (mode === 'stop') allowStop();
  emptyPreInv();
}

let payload = null;
try {
  payload = JSON.parse(raw);
} catch {
  if (mode === 'pretool') allowPreTool();
  if (mode === 'stop') allowStop();
  emptyPreInv();
}

if (mode === 'pretool') {
  const tc = payload && payload.toolCall;
  const name = tc && tc.name ? String(tc.name) : '';
  const args = (tc && tc.args) || {};
  const artifactDir = payload.artifactDirectoryPath || '';
  const chain = [];

  if (hasMatchingAgentMessage(payload, args)) {
    chain.push({
      script: 'guard-agent-messages.ps1',
      input: buildAgentMessagesInput(payload, args, raw)
    });
  }

  if (name === 'read_file' || name === 'edit_file' || name === 'write_file') {
    queueMatchingAreaRules(args.Path, artifactDir);
  }

  if (name === 'run_command') {
    const cmdInput = !payload.cwd && args.Cwd ? JSON.stringify({ ...payload, cwd: args.Cwd }) : raw;
    for (const s of collectCommandGuards(args, payload.cwd || args.Cwd)) {
      chain.push({ script: s, input: cmdInput });
    }
  } else if (name === 'edit_file' || name === 'write_file') {
    for (const s of collectFileEditGuards(args)) {
      chain.push({ script: s, input: raw });
    }
  } else if (name === 'call_mcp_tool') {
    if (String(args.ServerName || '').trim().toLowerCase() === 'filedo' && String(args.ToolName || '').trim() === 'run_script') {
      chain.push({ script: 'guard-filedo-mcp-script.ps1', input: raw });
    } else if (startsFileDoProgram(args)) {
      // It asks the lease guard itself for a call with a host.
      chain.push({ script: 'guard-filedo-mcp-program.ps1', input: raw });
    } else if (hasRemoteFileDoMutation(args)) {
      chain.push({ script: 'guard-filedo-mcp-lease.ps1', input: raw });
    }
  } else if (name === 'read_file') {
    if (args.StartLine == null && args.EndLine == null && args.ByteOffset == null) {
      const p = args.Path ? String(args.Path) : '';
      const ext = p ? path.extname(p).toLowerCase() : '';
      if (p && !['.pdf', '.ipynb', '.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp', '.svg'].includes(ext) && countLinesExceeded(p, 500)) {
        chain.push({ script: 'guard-uncapped-read.ps1', input: raw });
      }
    }
  }

  if (chain.length === 0) allowPreTool();
  runGuardChain(chain, raw);
}

if (mode === 'preinvocation') {
  const injectSteps = [];
  try {
    const convId = payload.conversationId ? String(payload.conversationId) : '';
    const txPath = payload.transcriptPath ? String(payload.transcriptPath) : '';
    const workspaces = Array.isArray(payload.workspacePaths) && payload.workspacePaths.length > 0
      ? payload.workspacePaths
      : (payload.cwd ? [payload.cwd] : []);

    if (convId && txPath && !/[\\/]antigravity-cli[\\/]/.test(txPath)) {
      for (const ws of workspaces) {
        const root = findRepoRoot(String(ws)) || String(ws);
        if (!root) continue;
        const slug = root.replace(/[^A-Za-z0-9]/g, '-').toLowerCase();
        const occDir = path.join(os.homedir(), '.gemini', 'sza-occupancy', slug);
        fs.mkdirSync(occDir, { recursive: true });
        fs.writeFileSync(
          path.join(occDir, convId + '.json'),
          JSON.stringify({ transcript: txPath, workspace: root }),
          'utf8'
        );
      }
    }

    const artifactDir = payload.artifactDirectoryPath || '';
    if (artifactDir) {
      const sysGen = path.join(artifactDir, '.system_generated');
      const pendingFile = path.join(sysGen, 'sza-pending-area-rules.json');
      if (fs.existsSync(pendingFile)) {
        const loadedFile = path.join(sysGen, 'sza-loaded-area-rules.json');
        let pending = [];
        let loaded = [];
        try { pending = JSON.parse(fs.readFileSync(pendingFile, 'utf8')); } catch {}
        try { loaded = JSON.parse(fs.readFileSync(loadedFile, 'utf8')); } catch {}
        try { fs.unlinkSync(pendingFile); } catch {}

        const chunks = [];
        for (const rulePath of pending) {
          if (loaded.includes(rulePath)) continue;
          try {
            const body = fs.readFileSync(rulePath, 'utf8').trim();
            if (body) {
              chunks.push(`# Area rule loaded (${path.basename(rulePath)})\n${body}`);
              loaded.push(rulePath);
            }
          } catch {}
        }
        if (chunks.length > 0) {
          fs.writeFileSync(loadedFile, JSON.stringify(loaded), 'utf8');
          injectSteps.push({
            systemMessage: {
              systemMessage: chunks.join('\n\n')
            }
          });
        }
      }
    }

    const invNum = Number(payload.invocationNum || 1);
    if (invNum <= 1) {
      const prompt = payload.lastUserInput ? String(payload.lastUserInput).trim() : '';
      let bigTx = false;
      if (txPath) {
        try { bigTx = fs.statSync(txPath).size > 500000; } catch {}
      }
      if ((prompt.length > 0 && prompt.length <= 200 && !prompt.startsWith('/')) || bigTx) {
        const scriptPath = path.join(__dirname, 'on-user-prompt.ps1');
        const res = spawnSync('pwsh', ['-NoProfile', '-File', scriptPath], {
          input: raw,
          encoding: 'utf8',
          timeout: 9000
        });
        const out = (res.stdout || '').trim();
        if (out) {
          try {
            const parsed = JSON.parse(out);
            if (parsed && Array.isArray(parsed.injectSteps)) {
              for (const s of parsed.injectSteps) injectSteps.push(s);
            }
          } catch {}
        }
      }
    }
    if (hasMatchingAgentMessage(payload, null)) {
      const out = runHook('on-stop-agent-messages.ps1', buildAgentMessagesInput(payload, null, raw), 9000);
      if (out) {
        try {
          const parsed = JSON.parse(out);
          if (parsed && parsed.decision === 'block' && parsed.reason) {
            injectSteps.push({
              systemMessage: {
                systemMessage: String(parsed.reason)
              }
            });
          }
        } catch {}
      }
    }
  } catch {}

  if (injectSteps.length > 0) {
    process.stdout.write(JSON.stringify({ injectSteps }) + '\n');
    process.exit(0);
  }
  emptyPreInv();
}

if (mode === 'stop') {
  try {
    if (payload.terminationReason === 'USER_CANCELED') allowStop();
    if (!hasMatchingAgentMessage(payload, null)) allowStop();
    const out = runHook('on-stop-agent-messages.ps1', buildAgentMessagesInput(payload, null, raw), 9000);
    if (out) {
      const parsed = JSON.parse(out);
      if (parsed && parsed.decision === 'block' && parsed.reason) {
        process.stdout.write(JSON.stringify({ decision: 'continue', reason: String(parsed.reason) }) + '\n');
        process.exit(0);
      }
    }
  } catch {}
  allowStop();
}

emptyPreInv();
