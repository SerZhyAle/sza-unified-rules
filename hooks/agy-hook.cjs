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
const hooksOff = ['1', 'true', 'TRUE'].includes(process.env.SZA_HOOKS_OFF || '');

function allowPreTool() {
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
const hostGuiPattern = /selftest|--self-test|PresentationFramework|PresentationCore|System\.Windows\.Forms|ShowDialog|Application\]::Run|MessageBox\]::Show|temp[\\/].*\.ps1/i;

// Runs a chain of guards sharing one 9 s deadline inside the 10 s hook timeout.
// First deny wins; otherwise the first allow verdict that carries a reason survives.
function runGuardChain(scripts, input) {
  const deadline = Date.now() + 9000;
  let allowed = '';
  for (const script of scripts) {
    const left = deadline - Date.now();
    if (left < 500) break;
    const out = runHook(script, input, left);
    let verdict = null;
    try { verdict = JSON.parse(out); } catch { continue; }
    if (verdict.decision === 'deny') {
      process.stdout.write(out + '\n');
      process.exit(0);
    }
    if (verdict.reason && !allowed) allowed = out;
  }
  if (allowed) {
    process.stdout.write(allowed + '\n');
    process.exit(0);
  }
  allowPreTool();
}

// Runs the guards a command needs; the first deny wins. All of them share one deadline inside the 10 s
// hook timeout.
function guardCommand(payload, args, rawInput) {
  const cmd = args.CommandLine ? String(args.CommandLine) : '';
  const scripts = [];
  if (args.IsDaemon === true) scripts.push('guard-fire-and-forget.ps1');
  if (!ownProgramsGuardOff() && mayBeGuarded(cmd)) scripts.push('nudge-own-programs.ps1');
  if (hostGuiPattern.test(cmd)) scripts.push('guard-host-gui.ps1');
  if (scripts.length === 0) allowPreTool();

  const input = !payload.cwd && args.Cwd ? JSON.stringify({ ...payload, cwd: args.Cwd }) : rawInput;
  runGuardChain(scripts, input);
}

function guardFileEdit(args, rawInput) {
  const p = args.Path ? String(args.Path) : '';
  const base = path.basename(p);
  const scripts = [];
  if (String(process.env.SZA_PASS_ALLOWED_DOMAINS || '').trim()) {
    scripts.push('guard-domain-scope.ps1');
  }
  if (['CLAUDE.md', 'AGENTS.md', 'GEMINI.md', 'MEMORY.md'].includes(base)) {
    scripts.push('guard-rules-budget.ps1');
  }
  if (scripts.length === 0) allowPreTool();
  runGuardChain(scripts, rawInput);
}

const filedoMutatingHostFields = {
  write_text: ['host'],
  replace_text: ['host'],
  delete: ['host'],
  undo: ['host'],
  android_packages: ['host'],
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

let raw = '';
try {
  raw = fs.readFileSync(0, 'utf8');
} catch {
  if (mode === 'pretool') allowPreTool();
  emptyPreInv();
}

if (hooksOff || !raw.trim()) {
  if (mode === 'pretool') allowPreTool();
  emptyPreInv();
}

let payload = null;
try {
  payload = JSON.parse(raw);
} catch {
  if (mode === 'pretool') allowPreTool();
  emptyPreInv();
}

if (mode === 'pretool') {
  const tc = payload && payload.toolCall;
  const name = tc && tc.name ? String(tc.name) : '';
  const args = (tc && tc.args) || {};
  const artifactDir = payload.artifactDirectoryPath || '';

  if (name === 'read_file' || name === 'edit_file' || name === 'write_file') {
    queueMatchingAreaRules(args.Path, artifactDir);
  }

  if (name === 'run_command') {
    guardCommand(payload, args, raw);
  }

  if (name === 'edit_file' || name === 'write_file') {
    guardFileEdit(args, raw);
  }

  if (name === 'call_mcp_tool') {
    if (!hasRemoteFileDoMutation(args)) allowPreTool();
    delegatePwsh('guard-filedo-mcp-lease.ps1', raw, '{"decision":"allow"}');
  }

  if (name === 'read_file') {
    if (args.StartLine != null || args.EndLine != null || args.ByteOffset != null) {
      allowPreTool();
    }
    const p = args.Path ? String(args.Path) : '';
    if (!p) allowPreTool();
    const ext = path.extname(p).toLowerCase();
    if (['.pdf', '.ipynb', '.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp', '.svg'].includes(ext)) {
      allowPreTool();
    }
    if (!countLinesExceeded(p, 500)) {
      allowPreTool();
    }
    delegatePwsh('guard-uncapped-read.ps1', raw, '{"decision":"allow"}');
  }

  allowPreTool();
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
  } catch {}

  if (injectSteps.length > 0) {
    process.stdout.write(JSON.stringify({ injectSteps }) + '\n');
    process.exit(0);
  }
  emptyPreInv();
}

emptyPreInv();
