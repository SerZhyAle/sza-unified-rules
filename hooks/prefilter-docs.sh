#!/usr/bin/env bash
# Starts guard-docs.ps1 only when the payload mentions an entry of the project's publishedDocs block
# (AI_USAGE.md section 3): no PowerShell process for anything else. A wildcard entry is matched by its literal head.
# The profile is the one above each target (file_path, path, paths[], writes[].path), else above the project folder.
input=$(cat)
case "${SZA_HOOKS_OFF:-}" in 1|true|TRUE) exit 0 ;; esac
hay=${input//\\\\//}

# One pass of grep: a payload holds whole files, and cutting it up in bash costs the square of its length.
targets=()
base=${CLAUDE_PROJECT_DIR:-$PWD}
keys='"(file_path|path|cwd)"[[:space:]]*:[[:space:]]*"[^"]*"|"paths"[[:space:]]*:[[:space:]]*\[([[:space:]]*"[^"]*"[[:space:]]*,?)*'
item='"([^"]*)"'
while IFS= read -r line; do
  rest=${line#*:}
  while [[ $rest =~ $item ]]; do
    if [[ $line == '"cwd"'* ]]; then base=${BASH_REMATCH[1]:-$base}; else targets+=("${BASH_REMATCH[1]}"); fi
    rest=${rest#*"${BASH_REMATCH[0]}"}
  done
done < <(printf '%s' "$hay" | LC_ALL=C grep -aoE "$keys")
[ ${#targets[@]} -gt 0 ] || targets=("${CLAUDE_PROJECT_DIR:-$PWD}")

# A relative path or a wildcard may name an entry without spelling it: look in the full paths too, and let the guard
# expand every wildcard.
wild=""
roots='|'
for d in "${targets[@]}"; do
  d=${d//\\//}
  case "$d" in /*|[A-Za-z]:*) ;; *) d=${base//\\//}/$d; hay+="|$d" ;; esac
  case "$d" in *[*?]*) wild=1 ;; esac
  while [ -n "$d" ]; do
    if [ -f "$d/.sza-profile.json" ]; then
      case "$roots" in *"|$d|"*) ;; *) roots+="$d|" ;; esac
      break
    fi
    case "$d" in */*) d=${d%/*} ;; *) break ;; esac
  done
done

shopt -s nocasematch
while IFS= read -r -d '|' root; do
  [ -n "$root" ] || continue
  block=$(tr -d '\r\n' < "$root/.sza-profile.json" | grep -o '"publishedDocs"[[:space:]]*:[[:space:]]*{[^}]*}') || continue
  while IFS= read -r e; do
    e=${e#\"}; e=${e%\"}
    case "$e" in ''|publishedDocs|paths|scripts) continue ;; esac
    lit=${e%%[*?]*}
    lit=${lit#./}
    if [[ -z $lit || -n $wild || $hay == *"$lit"* ]]; then
      if [ -n "${SZA_DOCS_PWSH:-}" ]; then printf '%s' "$input" | $SZA_DOCS_PWSH
      else printf '%s' "$input" | pwsh -NoProfile -File "${BASH_SOURCE[0]%/*}/guard-docs.ps1"; fi
      exit $?
    fi
  done < <(printf '%s\n' "$block" | grep -o '"[^"]*"')
done < <(printf '%s' "$roots")
exit 0
