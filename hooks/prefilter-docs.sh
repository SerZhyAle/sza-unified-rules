#!/usr/bin/env bash
# Starts guard-docs.ps1 only when the payload mentions an entry of the project's publishedDocs block
# (AI_USAGE.md section 3): no PowerShell process for anything else. A wildcard entry is matched by its literal head.
input=$(cat)
case "${SZA_HOOKS_OFF:-}" in 1|true|TRUE) exit 0 ;; esac
hay=${input//\\\\//}

root=""
fp=$(printf '%s' "$hay" | sed -n 's/.*"file_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
d=${fp:-${CLAUDE_PROJECT_DIR:-$PWD}}
d=${d//\\//}
while [ -n "$d" ]; do
  if [ -f "$d/.sza-profile.json" ]; then root=$d; break; fi
  case "$d" in */*) d=${d%/*} ;; *) break ;; esac
done
[ -n "$root" ] || exit 0

block=$(tr -d '\r\n' < "$root/.sza-profile.json" | grep -o '"publishedDocs"[[:space:]]*:[[:space:]]*{[^}]*}') || exit 0
shopt -s nocasematch
while IFS= read -r e; do
  e=${e#\"}; e=${e%\"}
  case "$e" in ''|publishedDocs|paths|scripts) continue ;; esac
  lit=${e%%[*?]*}
  lit=${lit#./}
  if [[ -z $lit || $hay == *"$lit"* ]]; then
    if [ -n "${SZA_DOCS_PWSH:-}" ]; then printf '%s' "$input" | $SZA_DOCS_PWSH
    else printf '%s' "$input" | pwsh -NoProfile -File "${BASH_SOURCE[0]%/*}/guard-docs.ps1"; fi
    exit $?
  fi
done < <(printf '%s\n' "$block" | grep -o '"[^"]*"')
exit 0
