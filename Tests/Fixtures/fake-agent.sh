#!/bin/bash
# Stands in for an agent CLI in tests. Behaves like `claude`: interactive unless given -p.
# `--fake=<mode>` (through extraArgs) picks the behaviour: ok, clean, briefonly (no findings, a claim not found), split,
# splitsame, splitother, answer-resolve, answer-counter, answer-concede, stillpresent, fallback, none, invalid, badbrief,
# slow, lingers, error.
set -eu

case "${1:-}" in
--version) echo "fake-agent 1.0"; exit 0 ;;
auth) echo '{"loggedIn": true}'; exit 0 ;;
esac

mode=ok
headless=
session=none
resumed=
previous=
for argument in "$@"; do
    case "$argument" in
    -p) headless=1 ;;
    --fake=*) mode="${argument#--fake=}" ;;
    esac
    [ "$previous" = --session-id ] && session="$argument"
    [ "$previous" = --resume ] && session="$argument" && resumed=1
    previous="$argument"
done

mkdir -p .prpatrol
printf '%s\n' "$@" > .prpatrol/fake-args.txt
env > .prpatrol/fake-env.txt

thread=$(sed -n 's/.*"threadId" *: *"\([^"]*\)".*/\1/p' .prpatrol/context/threads.json | head -1)
resolutions='[]'
if [ -n "$thread" ]; then
    resolutions="[{\"threadId\":\"$thread\",\"status\":\"fixed\",\"evidence\":\"The code changed.\"}]"
fi
# The answer modes answer the first thread: `answer-resolve`, `answer-counter` and `answer-concede`. `stillpresent` finds
# it not fixed and says nothing.
case "$mode" in
stillpresent) resolutions="[{\"threadId\":\"$thread\",\"status\":\"still_present\",\"evidence\":\"Still there.\"}]" ;;
answer-resolve) resolutions="[{\"threadId\":\"$thread\",\"status\":\"fixed\",\"evidence\":\"The code changed.\",\"answer\":{\"verdict\":\"resolve\",\"reply\":\"Thanks, that is fixed at the new line.\"}}]" ;;
answer-counter) resolutions="[{\"threadId\":\"$thread\",\"status\":\"still_present\",\"evidence\":\"Still there.\",\"answer\":{\"verdict\":\"counter\",\"reply\":\"The check is still missing on line 4.\"}}]" ;;
answer-concede) resolutions="[{\"threadId\":\"$thread\",\"status\":\"unclear\",\"evidence\":\"Upstream guards it.\",\"answer\":{\"verdict\":\"concede\",\"reply\":\"You are right, the guard is upstream.\\nSorry for the noise.\"}}]" ;;
esac
file=$(head -1 .prpatrol/context/files.txt | cut -f2)
quote=$(grep -m1 '^+[^+]' .prpatrol/context/diff.patch | cut -c2- || true)
findings="{\"schemaVersion\":1,\"summary\":\"Looks mostly fine.\",\"findings\":[{\"id\":\"F1\",\"path\":\"$file\",\"line\":1,\"quote\":\"$quote\",\"severity\":\"high\",\"finding\":\"Something is wrong\",\"problem\":\"p\",\"consequence\":\"c\",\"recommendation\":\"r\",\"category\":\"correctness\"}],\"resolutions\":$resolutions}"

implemented="{\"id\":\"C1\",\"claim\":\"Changes $file\",\"source\":\"description\",\"status\":\"implemented\",\"evidence\":\"\",\"locations\":[{\"path\":\"$file\"}]}"
missing="{\"id\":\"C2\",\"claim\":\"Adds tests\",\"source\":\"description\",\"status\":\"not_found\",\"evidence\":\"No test changes.\",\"locations\":[]}"
claims="$implemented,$missing"
# A clean review's brief has nothing to post either.
[ "$mode" = clean ] && claims="$implemented"
map="{\"id\":\"G1\",\"title\":\"The change\",\"order\":1,\"skimmable\":false,\"note\":\"n\",\"locations\":[{\"path\":\"$file\"}]}"
split=null
# `split` proposes a split; `splitsame` the same instruction in other case and wrapping; `splitother` another one.
case "$mode" in
split | splitsame | splitother)
    prompt="Split this into two pull requests: the parser first, then its callers."
    [ "$mode" = splitsame ] && prompt="split this into two pull requests:  the parser first,\\nthen its callers."
    [ "$mode" = splitother ] && prompt="Split this into three pull requests."
    map="$map,{\"id\":\"G2\",\"title\":\"The callers\",\"order\":2,\"skimmable\":false,\"note\":\"n\",\"locations\":[{\"path\":\"$file\"}]}"
    split="{\"reason\":\"Two changes that review better apart.\",\"parts\":[{\"title\":\"The parser\",\"groups\":[\"G1\"],\"summary\":\"Parses it.\"},{\"title\":\"The callers\",\"groups\":[\"G2\"],\"summary\":\"Call it.\"}],\"prompt\":\"$prompt\"}"
    ;;
esac
brief="{\"schemaVersion\":1,\"overview\":\"Changes $file.\",\"claims\":[$claims],\"unclaimed\":[],\"map\":[$map],\"verify\":[],\"questions\":[],\"split\":$split}"

write_findings() {
    printf '%s' "$1" > .prpatrol/findings.tmp
    mv .prpatrol/findings.tmp .prpatrol/findings.json
}

# A brief only when the prompt asks for one, first, as the contract says. `badbrief` writes an invalid one.
if grep -q '^## Change Brief' .prpatrol/prompt.md 2>/dev/null; then
    case "$mode" in
    fallback | none | error) ;;
    badbrief) printf '%s' '{"schemaVersion":1,"overview":""}' > .prpatrol/brief.json ;;
    *)
        printf '%s' "$brief" > .prpatrol/brief.tmp
        mv .prpatrol/brief.tmp .prpatrol/brief.json
        ;;
    esac
fi

if [ -z "$headless" ]; then
    echo "ready${resumed:+ (resumed $session)}"
    read -r _ || exit 3
    write_findings "$findings"
    echo "written"
    read -r _ || true
    exit 0
fi

emit() { printf '%s\n' "$1"; }
emit "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"$session\",\"model\":\"fake-model\"}"
emit "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"Reviewing\"}]}}"
result="Done."
case "$mode" in
ok | badbrief | split | splitsame | splitother | stillpresent | answer-*) write_findings "$findings" ;;
clean | briefonly) write_findings '{"schemaVersion":1,"summary":"Nothing to report.","findings":[],"resolutions":[]}' ;;
fallback)
    escaped=${findings//\\/\\\\}
    escaped=${escaped//\"/\\\"}
    briefEscaped=${brief//\\/\\\\}
    briefEscaped=${briefEscaped//\"/\\\"}
    result="Here they are.\\n\`\`\`prpatrol-brief\\n$briefEscaped\\n\`\`\`\\n\`\`\`prpatrol-findings\\n$escaped\\n\`\`\`"
    ;;
invalid) write_findings '{"schemaVersion":1}' ;;
slow) exec sleep 30 ;;
# Writes its findings, then goes on for as long as it is left: for killing the app mid-run.
lingers)
    write_findings "$findings"
    exec sleep 600
    ;;
error)
    echo "boom" >&2
    emit "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"result\":\"The model is unavailable.\",\"session_id\":\"$session\"}"
    exit 1
    ;;
none) ;;
esac
emit "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"result\":\"$result\",\"session_id\":\"$session\"}"
