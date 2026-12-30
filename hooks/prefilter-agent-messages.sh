#!/usr/bin/env bash
# Pure-bash prefilter for AGENT-MESSAGES 0.1 Claude Code PreToolUse and Stop hooks.
# Keeps hooks/hooks.json commands short and avoids spawning pwsh on empty/non-matching stores.
# Always fails open (exit 0), propagating only exit 2 (refuse) in pretool mode.

shopt -s extglob nullglob

mode="${1:-pretool}"

trim() {
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  REPLY="$v"
}

is_truthy() {
  trim "${1:-}"
  case "${REPLY,,}" in
    1|true|on|yes) return 0 ;;
    *) return 1 ;;
  esac
}

if is_truthy "${SZA_HOOKS_OFF:-}" || is_truthy "${SZA_NO_AGENT_MESSAGES_HOOK:-}"; then
  exit 0
fi

norm_key() {
  trim "${1:-}"
  if [ -z "$REPLY" ]; then
    REPLY=""
    return 0
  fi
  local v="$REPLY"
  v="${v//[^A-Za-z0-9-]/-}"
  v="${v//+(-)/-}"
  v="${v##+(-)}"
  v="${v%%+(-)}"
  if [ -z "$v" ]; then
    REPLY="unknown"
    return 0
  fi
  REPLY="${v,,}"
}

unescape_json_path() {
  local v="$1"
  local dbs='\\'
  local sbs='\'
  v="${v//"$dbs"//}"
  v="${v//"$sbs"//}"
  REPLY="$v"
}

extract_json_string() {
  local blob="$1" key="$2"
  local re="\"${key}\"[[:space:]]*:[[:space:]]*\"(([^\"\\\\]|\\\\.)*)\""
  REPLY=""
  if [[ $blob =~ $re ]]; then
    REPLY="${BASH_REMATCH[1]}"
  fi
}

load_env_names_field() {
  local blob="$1" key="$2" out_name="$3"
  local rx_arr="\"${key}\"[[:space:]]*:[[:space:]]*\[([^]]*)\]"
  local rx_str="\"${key}\"[[:space:]]*:[[:space:]]*\"([^\"]+)\""
  local -n out_arr="$out_name"
  out_arr=()
  if [[ $blob =~ $rx_arr ]]; then
    local inner="${BASH_REMATCH[1]}"
    while [[ $inner =~ \"([^\"]+)\" ]]; do
      out_arr+=("${BASH_REMATCH[1]}")
      inner="${inner#*"${BASH_REMATCH[0]}"}"
    done
  elif [[ $blob =~ $rx_str ]]; then
    out_arr+=("${BASH_REMATCH[1]}")
  fi
}

first_env_val() {
  local name val
  REPLY=""
  for name in "$@"; do
    [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    val="${!name:-}"
    trim "$val"
    if [ -n "$REPLY" ]; then
      return 0
    fi
  done
  REPLY=""
}

cfg_loaded=0
cfg_messages_dir=""
cfg_id_env=()
cfg_project_env=()
cfg_ticket_env=()
cfg_registry_path=""

# The text of the object that opens right before $1, nested objects included: `activityRegistry` is an object, and
# a cut at the first closing brace lost every setting after it (CANONR-1505).
balanced_object() {
  local rest="$1" acc="" seg ch depth=1
  while [ -n "$rest" ]; do
    seg="${rest%%[\{\}]*}"
    acc+="$seg"
    ch="${rest:${#seg}:1}"
    [ -n "$ch" ] || break
    rest="${rest:$(( ${#seg} + 1 ))}"
    if [ "$ch" = "{" ]; then
      depth=$(( depth + 1 ))
    else
      depth=$(( depth - 1 ))
      [ "$depth" -gt 0 ] || break
    fi
    acc+="$ch"
  done
  REPLY="$acc"
}

# The registry key of the repository root $1 (the project name `filedo agents list` prints), or empty.
registry_key_for() {
  REPLY=""
  [ -n "$cfg_registry_path" ] && [ -f "$cfg_registry_path" ] && [ -n "$1" ] || return 0
  local raw="" root="${1%/}" head tail
  IFS= read -r -d '' raw < "$cfg_registry_path" 2>/dev/null || true
  unescape_json_path "${raw,,}"
  raw="$REPLY"
  REPLY=""
  [[ $raw == *"\"${root,,}\""* ]] || return 0
  head="${raw%%"\"${root,,}\""*}"
  tail="${head##*\{}"
  extract_json_string "{$tail" "key"
}

load_cli_settings() {
  [ "$cfg_loaded" -eq 0 ] || return 0
  cfg_loaded=1
  local settings_path=""
  trim "${FILEDO_STATE_DIR:-}"
  if [ -n "$REPLY" ]; then
    unescape_json_path "$REPLY"
    settings_path="${REPLY%/}/cli-settings.json"
  else
    trim "${LOCALAPPDATA:-}"
    if [ -n "$REPLY" ]; then
      unescape_json_path "$REPLY"
      settings_path="${REPLY%/}/FileDO/state/cli-settings.json"
    fi
  fi
  [ -n "$settings_path" ] && [ -f "$settings_path" ] || return 0

  local cfg_raw=""
  IFS= read -r -d '' cfg_raw < "$settings_path" 2>/dev/null || true
  [ -n "$cfg_raw" ] || return 0
  cfg_raw="${cfg_raw#$'\xef\xbb\xbf'}"
  local cfg_flat="${cfg_raw//$'\r'/}"
  cfg_flat="${cfg_flat//$'\n'/ }"

  local agents_blob=""
  if [[ $cfg_flat =~ \"agents\"[[:space:]]*:[[:space:]]*\{ ]]; then
    balanced_object "${cfg_flat#*"${BASH_REMATCH[0]}"}"
    agents_blob="$REPLY"
  fi
  [ -n "$agents_blob" ] || return 0

  extract_json_string "$agents_blob" "messagesDir"
  if [ -n "$REPLY" ]; then
    unescape_json_path "$REPLY"
    cfg_messages_dir="$REPLY"
  fi
  load_env_names_field "$agents_blob" "idEnv" cfg_id_env
  load_env_names_field "$agents_blob" "projectEnv" cfg_project_env
  load_env_names_field "$agents_blob" "ticketEnv" cfg_ticket_env
  if [[ $agents_blob =~ \"activityRegistry\"[[:space:]]*:[[:space:]]*\{([^\{\}]*)\} ]]; then
    extract_json_string "${BASH_REMATCH[1]}" "path"
    if [ -n "$REPLY" ]; then
      unescape_json_path "$REPLY"
      cfg_registry_path="$REPLY"
    fi
  fi
}

# 1. Resolve <messagesDir> (SZA_AGENT_MESSAGES_DIR first, else FileDO cli-settings.json).
msg_dir=""
trim "${SZA_AGENT_MESSAGES_DIR:-}"
if [ -n "$REPLY" ]; then
  unescape_json_path "$REPLY"
  msg_dir="$REPLY"
else
  load_cli_settings
  msg_dir="$cfg_messages_dir"
fi

while [[ $msg_dir == */ && ! $msg_dir =~ ^[A-Za-z]:/$ && $msg_dir != "/" ]]; do
  msg_dir="${msg_dir%/}"
done
[ -n "$msg_dir" ] || exit 0

if [[ $msg_dir == */ ]]; then
  msg_sub="${msg_dir}messages"
else
  msg_sub="${msg_dir}/messages"
fi
[ -d "$msg_sub" ] || exit 0

files=("$msg_sub"/*.json)
[ ${#files[@]} -gt 0 ] || exit 0

# 2. Fast filename prefilter before reading stdin or any message JSON body.
msg_rx='^[0-9]{8}T[0-9]{9}Z_(stop|pause|attention|info)_(agent|project|ticket)_([A-Za-z0-9-]+)_([A-Za-z0-9-]+)\.json$'
cand_types=()
cand_keys=()
for fp in "${files[@]}"; do
  leaf="${fp##*/}"
  [[ $leaf == *.tmp-* ]] && continue
  if [[ $leaf =~ $msg_rx ]]; then
    ttype="${BASH_REMATCH[2]}"
    tkey="${BASH_REMATCH[3]}"
    norm_key "$tkey"
    cand_types+=("$ttype")
    cand_keys+=("$REPLY")
  fi
done
[ ${#cand_types[@]} -gt 0 ] || exit 0

# 3. Read stdin and load cli-settings env overrides (if not loaded yet).
input=""
IFS= read -r -d '' input || true
input_flat="${input//$'\r'/}"
input_flat="${input_flat//$'\n'/ }"

load_cli_settings

# 4. Resolve base directory and nearest .sza-profile.json / repo root.
base_dir=""
extract_json_string "$input_flat" "cwd"
if [ -n "$REPLY" ]; then
  unescape_json_path "$REPLY"
  if [ -d "$REPLY" ]; then
    base_dir="$REPLY"
  fi
fi

if [ -z "$base_dir" ]; then
  for pk in file_path path Path; do
    extract_json_string "$input_flat" "$pk"
    if [ -n "$REPLY" ]; then
      unescape_json_path "$REPLY"
      if [[ $REPLY == */* ]]; then
        base_dir="${REPLY%/*}"
        break
      fi
    fi
  done
fi

if [ -z "$base_dir" ]; then
  first_env_val SZA_PROJECT_ROOT CLAUDE_PROJECT_DIR
  base_dir="$REPLY"
fi
if [ -z "$base_dir" ]; then
  base_dir="$PWD"
fi
unescape_json_path "$base_dir"
base_dir="$REPLY"
while [[ $base_dir == */ && ! $base_dir =~ ^[A-Za-z]:/$ && $base_dir != "/" ]]; do
  base_dir="${base_dir%/}"
done

repo_root=""
profile_project=""
env_prefix="SZA"

d="$base_dir"
while [ -n "$d" ]; do
  if [ -f "$d/.sza-profile.json" ]; then
    repo_root="$d"
    prof_raw=""
    IFS= read -r -d '' prof_raw < "$d/.sza-profile.json" 2>/dev/null || true
    if [ -n "$prof_raw" ]; then
      prof_raw="${prof_raw#$'\xef\xbb\xbf'}"
      prof_flat="${prof_raw//$'\r'/}"
      prof_flat="${prof_flat//$'\n'/ }"
      extract_json_string "$prof_flat" "projectName"
      trim "$REPLY"
      profile_project="$REPLY"
      extract_json_string "$prof_flat" "envPrefix"
      trim "$REPLY"
      if [ -n "$REPLY" ]; then
        env_prefix="$REPLY"
      fi
    fi
    break
  fi
  if [[ $d =~ ^[A-Za-z]:/?$ || $d == "/" || $d != */* ]]; then
    break
  fi
  d="${d%/*}"
  if [[ $d =~ ^[A-Za-z]:$ ]]; then
    d="${d}/"
  fi
done

if [ -z "$repo_root" ]; then
  d="$base_dir"
  while [ -n "$d" ]; do
    if [ -f "$d/.sza-canon.json" ] || [ -e "$d/.git" ]; then
      repo_root="$d"
      break
    fi
    if [[ $d =~ ^[A-Za-z]:/?$ || $d == "/" || $d != */* ]]; then
      break
    fi
    d="${d%/*}"
    if [[ $d =~ ^[A-Za-z]:$ ]]; then
      d="${d}/"
    fi
  done
fi

# 5. Resolve caller agentId, project, and ticket.
id_cands=("${cfg_id_env[@]}" "SZA_AGENT_ID")
if [ -n "$env_prefix" ] && [ "${env_prefix,,}" != "sza" ]; then
  id_cands+=("${env_prefix}_AGENT_ID")
fi
id_cands+=("CLAUDE_CODE_SESSION_ID")
first_env_val "${id_cands[@]}"
raw_agent="$REPLY"
if [ -z "$raw_agent" ]; then
  extract_json_string "$input_flat" "session_id"
  trim "$REPLY"
  raw_agent="$REPLY"
fi
if [ -z "$raw_agent" ]; then
  extract_json_string "$input_flat" "conversation_id"
  trim "$REPLY"
  raw_agent="$REPLY"
fi
norm_key "$raw_agent"
caller_agent="$REPLY"

proj_cands=("${cfg_project_env[@]}" "SZA_PROJECT_KEY" "SZA_PROJECT_NAME")
if [ -n "$env_prefix" ] && [ "${env_prefix,,}" != "sza" ]; then
  proj_cands+=("${env_prefix}_PROJECT_KEY" "${env_prefix}_PROJECT_NAME")
fi
first_env_val "${proj_cands[@]}"
raw_proj="$REPLY"
if [ -z "$raw_proj" ] && [[ " ${cand_types[*]} " == *" project "* ]]; then
  registry_key_for "$repo_root"
  raw_proj="$REPLY"
fi
if [ -z "$raw_proj" ] && [ -n "$profile_project" ]; then
  raw_proj="$profile_project"
fi
if [ -z "$raw_proj" ] && [ -n "$repo_root" ]; then
  rr="${repo_root%/}"
  raw_proj="${rr##*/}"
fi
norm_key "$raw_proj"
caller_project="$REPLY"

tick_cands=("${cfg_ticket_env[@]}" "SZA_PASS_TICKET" "SZA_TICKET_ID")
if [ -n "$env_prefix" ] && [ "${env_prefix,,}" != "sza" ]; then
  tick_cands+=("${env_prefix}_PASS_TICKET" "${env_prefix}_TICKET_ID")
fi
first_env_val "${tick_cands[@]}"
norm_key "$REPLY"
caller_ticket="$REPLY"

# 6. Match candidates; fail safe to pwsh when agent message exists and caller agent id is unknown.
matched=0
for (( i = 0; i < ${#cand_types[@]}; i++ )); do
  fttype="${cand_types[$i]}"
  ftkey="${cand_keys[$i]}"
  case "$fttype" in
    agent)
      if [ -z "$caller_agent" ] || [ "$ftkey" = "$caller_agent" ]; then
        matched=1
        break
      fi
      ;;
    project)
      if [ -n "$caller_project" ] && [ "$ftkey" = "$caller_project" ]; then
        matched=1
        break
      fi
      ;;
    ticket)
      if [ -n "$caller_ticket" ] && [ "$ftkey" = "$caller_ticket" ]; then
        matched=1
        break
      fi
      ;;
  esac
done

[ "$matched" -eq 1 ] || exit 0

# 7. Dispatch matching payload to the authoritative PowerShell hook.
self_path="${BASH_SOURCE[0]}"
unescape_json_path "$self_path"
self_path="$REPLY"
if [[ $self_path == */* ]]; then
  script_dir="${self_path%/*}"
else
  script_dir="."
fi

if [ "$mode" = "stop" ]; then
  target_script="${script_dir}/on-stop-agent-messages.ps1"
else
  target_script="${script_dir}/guard-agent-messages.ps1"
fi

rc=0
if [ -n "${SZA_AGENT_MESSAGES_PWSH:-}" ]; then
  printf '%s' "$input" | $SZA_AGENT_MESSAGES_PWSH "$mode"
  rc=$?
else
  [ -f "$target_script" ] || exit 0
  printf '%s' "$input" | pwsh -NoProfile -File "$target_script"
  rc=$?
fi

if [ "$mode" = "stop" ]; then
  exit 0
fi
if [ "$rc" -eq 2 ]; then
  exit 2
fi
exit 0
