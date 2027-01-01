#!/usr/bin/env bash
# Starts guard-host-gui.ps1 for a .ps1 call only when a script the command names, or a library it dot-sources from
# its own folder, holds a word of window work (owner order 2026-12-31). The guard judges; this file only saves the
# PowerShell start of ordinary script calls. Bash builtins only: a fork costs tens of milliseconds on Windows.
input=$(cat)
shopt -s nocasematch
words='CopyFromScreen|PrintWindow|SendInput|SetCursorPos|mouse_event|keybd_event|SetForegroundWindow|gdigrab|SendKeys|PresentationFramework|System\.Windows\.Forms|UiForm'
judge() { printf '%s' "$input" | pwsh -NoProfile -File "${BASH_SOURCE[0]%/*}/guard-host-gui.ps1"; exit $?; }
has_words() { body=''; [ -f "$1" ] || return 1; IFS= read -r -d '' body < "$1"; [[ $body =~ $words ]]; }

# The JSON text as plain text: \\ is a path separator, \n \r \t end a word, \" is a quote.
text=${input//\\\\//}
text=${text//\\[nrt]/ }
text=${text//\\\"/\"}
[[ $text =~ UiForm ]] && judge
cwd=''
cwd_re='"cwd": ?"([^"]+)"'
[[ $text =~ $cwd_re ]] && cwd=${BASH_REMATCH[1]}
# After a directory change a relative path cannot be read from here: the guard follows it.
cd_re='(^|[^a-z-])(cd|pushd|sl|set-location|push-location) '
[[ $text =~ $cd_re ]] && judge

rest=$text
name_re="[^][:space:]\"',;()]+\.ps1"
lib_re=$'(^|\n)[ \t]*\\.[ \t][^\n]*[^a-z0-9_./\\-]([a-z0-9_./\\-]+\\.ps1)'
while [[ $rest =~ $name_re ]]; do
  found=${BASH_REMATCH[0]}
  rest=${rest#*"$found"}
  case "$found" in [a-z]:/*|/*) file=$found ;; *) file=$cwd/$found ;; esac
  has_words "$file" && judge
  lines=$body
  while [[ $lines =~ $lib_re ]]; do
    found=${BASH_REMATCH[0]}
    lib=${BASH_REMATCH[2]//\\//}
    lines=${lines#*"$found"}
    has_words "${file%/*}/${lib#/}" && judge
  done
done
exit 0
