#!/usr/bin/env bash
# Prints the installed and latest stable version of each agent CLI. Installs, updates and asks a model nothing.
set -u

out="$(mktemp "${TMPDIR:-/tmp}/check-versions.XXXXXX")" || exit 1
trap 'rm -f "$out"' EXIT

# Asking for a version must not make a CLI update itself.
export DISABLE_AUTOUPDATER=1 COPILOT_AUTO_UPDATE=false GROK_DISABLE_AUTOUPDATER=1

grok_version='^grok ([0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?)( .*)?$'
notes=''
note() { notes="$notes- $1
"; }

# Output goes through a file, because a child that outlives the time limit would hold a pipe open.
run() {
  perl -e 'alarm shift; exec @ARGV or exit 127' 30 "$@" </dev/null >"$out" 2>/dev/null || return 1
  cat "$out"
}

# -q (which has to come first) skips ~/.curlrc, which could add headers that identify the user.
fetch() {
  curl -q -fsSL --proto '=https' --proto-redir '=https' --max-time 15 "$1" 2>/dev/null
}

first() { sed -nE "s#$1#\\1#p" | head -n 1; }

# The body must be one version and nothing else, so that an error page isn't read as one.
version_file() {
  local body version='^[0-9]+\.[0-9]+\.[0-9]+$'
  body="$(fetch "$1" | tr -d '\r'; exit "${PIPESTATUS[0]}")" || return 1
  [[ $body =~ $version ]] && printf '%s\n' "$body"
}

cursor_latest() {
  local body
  body="$(fetch https://cursor.com/install)" || return 1
  printf '%s\n' "$body" | grep -oE 'downloads\.cursor\.com/lab/[0-9]{4}\.[0-9]{2}\.[0-9]{2}-[0-9a-f]+' |
    head -n 1 | sed 's#.*/##'
}

copilot_latest() {
  local body
  body="$(fetch https://api.github.com/repos/github/copilot-cli/releases/latest)" || return 1
  printf '%s\n' "$body" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"v?[0-9]+\.[0-9]+\.[0-9]+"' |
    head -n 1 | sed -E 's#.*"v?([0-9.]+)"$#\1#'
}

# Succeeds when $1 is older than $2: three numbers, then an optional -N prerelease, which sorts below the release.
older() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    na = split(a, x, /[.-]/); nb = split(b, y, /[.-]/)
    for (i = 1; i <= 3; i++) if (x[i] + 0 != y[i] + 0) exit !(x[i] + 0 < y[i] + 0)
    if (na > 3 && nb > 3) exit !(x[4] + 0 < y[4] + 0)
    exit !(na > 3 && nb <= 3)
  }'
}

# row NAME INSTALLED LATEST [INSTALLED_KEY LATEST_KEY]: INSTALLED is - when missing, and empty when unreadable.
row() {
  local name="$1" installed="$2" latest="$3" mine="${4-$2}" theirs="${5-$3}" status
  [ -n "$latest" ] || note "$name: couldn't fetch or read the latest version."
  if [ "$installed" = - ]; then
    status='not installed'
  elif [ -z "$installed" ]; then
    status=unknown
    note "$name: couldn't read the installed version."
  elif [ -z "$latest" ]; then
    status=unknown
  elif older "$mine" "$theirs"; then
    status=behind
  else
    status=current
    if older "$theirs" "$mine"; then note "$name: newer than the latest stable release."; fi
  fi
  printf '| %s | %s | %s | %s |\n' "$name" "${installed:-?}" "${latest:-?}" "$status"
}

printf '| CLI | Installed | Latest | Status |\n|---|---|---|---|\n'

installed=-
if command -v claude >/dev/null 2>&1; then
  installed="$(run claude --version | first '^([0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?) \(Claude Code\).*')"
fi
row 'Claude Code' "$installed" "$(version_file https://downloads.claude.ai/claude-code-releases/latest)"

installed=- switched=''
if command -v cursor-agent >/dev/null 2>&1; then
  text="$(run cursor-agent --version)"
  # Grok Build prints its name or a 2.x version; Cursor's versions are dates.
  if printf '%s\n' "$text" | grep -qiE '^(grok |2\.[0-9])'; then
    switched="$text"
    note "\`cursor-agent\` has been switched to run Grok Build (\`$(printf '%s\n' "$text" | head -n 1)\`), not the Cursor CLI."
  else
    installed="$(printf '%s\n' "$text" | first '^([0-9]{4}\.[0-9]{2}\.[0-9]{2}(-[0-9a-f]+)?)[[:space:]]*$')"
  fi
fi
latest="$(cursor_latest)"
# Only the date orders Cursor's builds.
row Cursor "$installed" "$latest" "${installed%%-*}" "${latest%%-*}"
if [ "$installed" != - ] && [ -n "$latest" ] && [ "${installed%%-*}" = "${latest%%-*}" ] && [ "$installed" != "$latest" ]; then
  note "Cursor: same date, different build, and builds of one date have no order."
fi

installed=-
if command -v copilot >/dev/null 2>&1; then
  installed="$(run copilot --version | first '^GitHub Copilot CLI ([0-9]+\.[0-9]+\.[0-9]+(-[0-9]+)?)\.?[[:space:]]*$')"
fi
row Copilot "$installed" "$(copilot_latest)"

installed=-
if command -v grok >/dev/null 2>&1; then
  installed="$(run grok --version | first "$grok_version")"
elif [ -n "$switched" ]; then
  installed="$(printf '%s\n' "$switched" | first "$grok_version")"
  note "Grok Build: there is no \`grok\` command, so this is the copy \`cursor-agent\` runs. \`grok update\` may not apply to it."
fi
case $installed in
  1.*) url=https://x.ai/cli/stable ;;
  *) url=https://x.ai/cli/unified/latest ;;
esac
row 'Grok Build' "$installed" "$(version_file "$url")"

if [ -n "$notes" ]; then printf '\n%s' "$notes"; fi
