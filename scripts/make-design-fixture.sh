#!/bin/bash
# Builds scratch data that looks like the interface mock-up: Personal (main) and Work, optionally Client,
# with conversations waiting to come in. Used to run and screenshot the app without touching real data.
#
# Usage: scripts/make-design-fixture.sh <empty-or-new-folder> [three]
#
# Prints the environment to run the debug app with. Refuses a folder that is not empty.
set -euo pipefail

root="${1:?usage: make-design-fixture.sh <folder> [three]}"
three="${2:-}"
mkdir -p "$root"
if [ -n "$(ls -A "$root")" ]; then
  echo "refused: $root is not empty" >&2
  exit 1
fi
root="$(cd "$root" && pwd -P)"
home="$root/home"
main_cli="$home/.claude"
work_cli="$home/.claude-account2"
client_cli="$home/.claude-account3"
now=$(date +%s)

mkdir -p "$root/support" "$root/trash" "$home/Applications" "$main_cli/projects/work" "$main_cli/agents" "$main_cli/skills" "$work_cli/skills"
mkdir -p "$root/Personal/claude-code-sessions/acc-p/org-p" "$root/Work/claude-code-sessions/acc-w/org-w"
for p in shop-app product-site parser toolkit Harbor cursor Atlas widgets metrics shelf weather beacon sketch edge; do
  mkdir -p "$root/work/$p"
done
echo "1 /usr/sbin/cfprefsd" > "$root/ps.txt"

printf '# Rules\n\nShared rules for every account.\n' > "$main_cli/CLAUDE.md"
for a in reviewer planner; do printf 'name: %s\n' "$a" > "$main_cli/agents/$a.md"; done
skills="commit-helper release-notes design-review ship-check write-style db-migrate verify-ui form-filler mac-release seo-audit pdf-tools news-digest client-report invoice"
for s in $skills; do
  mkdir -p "$main_cli/skills/$s"
  printf 'name: %s\n' "$s" > "$main_cli/skills/$s/SKILL.md"
done

# Work: transcripts, CLAUDE.md and agents linked to the main folder, most skills linked, two kept as its own copy.
ln -s ../.claude/agents "$work_cli/agents"
ln -s ../.claude/projects "$work_cli/projects"
ln -s ../.claude/CLAUDE.md "$work_cli/CLAUDE.md"
for s in $skills; do
  case "$s" in
    client-report|invoice) mkdir -p "$work_cli/skills/$s"; printf 'name: %s (own)\n' "$s" > "$work_cli/skills/$s/SKILL.md" ;;
    *) ln -s "../../.claude/skills/$s" "$work_cli/skills/$s" ;;
  esac
done

record() { # dir file sessionId cliId project title minutesAgo
  local ms=$(( (now - $7 * 60) * 1000 ))
  cat > "$1/$2" <<JSON
{"sessionId":"$3","cliSessionId":"$4","cwd":"$root/work/$5","title":"$6","isArchived":false,"lastActivityAt":$ms}
JSON
  printf '{}\n' > "$main_cli/projects/work/$4.jsonl"
}
p="$root/Personal/claude-code-sessions/acc-p/org-p"
w="$root/Work/claude-code-sessions/acc-w/org-w"
# Conversations both accounts have.
for n in 1 2 3 4 5; do
  record "$p" "local_c$n.json" "local_c$n" "cli-c$n" Atlas "Atlas task $n" $((3000 + n))
  cp "$p/local_c$n.json" "$w/local_c$n.json"
done
# Continued in Personal after Work got it: Work has an older cliSessionId.
record "$p" local_k1.json local_k1 cli-k1b parser "Investigate slow cold start" 130
record "$w" local_k1.json local_k1 cli-k1a parser "Investigate slow cold start" 3000
record "$p" local_k2.json local_k2 cli-k2b toolkit "Polish the onboarding copy" 4000
record "$w" local_k2.json local_k2 cli-k2a toolkit "Polish the onboarding copy" 6000
record "$p" local_k3.json local_k3 cli-k3b widgets "Release notes for 1.2" 900
record "$w" local_k3.json local_k3 cli-k3a widgets "Release notes for 1.2" 5000
# New in Personal only.
record "$p" local_n1.json local_n1 cli-n1 shop-app "Fix the launcher lock race" 25
record "$p" local_n2.json local_n2 cli-n2 product-site "Draft the pricing page copy" 62
record "$p" local_n3.json local_n3 cli-n3 cursor "Add French strings to settings" 150
record "$p" local_n4.json local_n4 cli-n4 Harbor "Review the billing webhook" 190
record "$p" local_n5.json local_n5 cli-n5 metrics "Plan the onboarding flow" 1500
record "$p" local_n6.json local_n6 cli-n6 shelf "Audit the shelf animations" 1700
record "$p" local_n7.json local_n7 cli-n7 weather "Write the Sparkle appcast" 2000
record "$p" local_n8.json local_n8 cli-n8 beacon "Triage the crash reports" 2200
record "$p" local_n9.json local_n9 cli-n9 sketch "Sketch the sync protocol" 2500

cat > "$root/Personal/claude_desktop_config.json" <<JSON
{"preferences":{"epitaxyPrefs":{
  "dframe-code-sections":{"acc-p/org-p":{"sections":[
    {"id":"m-work","name":"Clients","kind":"manual","order":1,"color":"blue"},
    {"id":"m-exp","name":"Experiments","kind":"manual","order":2,"color":"green"}]}},
  "dframe-group-scopes":{"acc-p/org-p":{
    "groups":[{"id":"m-work","name":"Clients","mode":"code"},{"id":"m-exp","name":"Experiments","mode":"code"}],
    "assignments":{"code:local_n1":"m-work","code:local_n2":"m-work","code:local_n3":"m-work","code:local_n5":"m-exp"},
    "order":{}}},
  "dframe-local-slice":{"pinnedOrder":["code:local_n1"]},
  "code-projects-order.acc-p":[]}}}
JSON
cat > "$root/Work/claude_desktop_config.json" <<JSON
{"preferences":{"epitaxyPrefs":{
  "dframe-code-sections":{"acc-w/org-w":{"sections":[]}},
  "dframe-group-scopes":{"acc-w/org-w":{"groups":[],"assignments":{},"order":{}}},
  "dframe-local-slice":{"pinnedOrder":[]},
  "code-projects-order.acc-w":[]}}}
JSON

extra=""
if [ "$three" = "three" ]; then
  mkdir -p "$root/Client" "$client_cli/skills"
  printf '{"preferences":{"epitaxyPrefs":{}}}\n' > "$root/Client/claude_desktop_config.json"
  ln -s ../.claude/projects "$client_cli/projects"
  ln -s ../.claude/agents "$client_cli/agents"
  printf '# Client only\n' > "$client_cli/CLAUDE.md"
  extra=",
  {\"id\":\"client\",\"label\":\"Client\",\"badge\":\"CL\",\"isDefault\":false,\"dataDir\":\"$root/Client\",\"cliConfigDir\":\"$client_cli\",\"layoutFrom\":\"personal\",\"layoutAuto\":false}"
fi

cat > "$root/support/config.json" <<JSON
{"accounts":[
  {"id":"personal","label":"Personal","badge":"P","isDefault":true,"dataDir":"$root/Personal","cliConfigDir":"$main_cli","layoutAuto":false},
  {"id":"work","label":"Work","badge":"W","isDefault":false,"dataDir":"$root/Work","cliConfigDir":"$work_cli","layoutFrom":"personal","layoutAuto":true}$extra
]}
JSON

cat <<ENV
Design fixture ready at $root. Run the debug app with:
  CLAUDE_ACCOUNTS_HOME="$root/support" \\
  CLAUDE_ACCOUNTS_HOME_OVERRIDE="$home" \\
  CLAUDE_ACCOUNTS_TRASH_DIR="$root/trash" \\
  CLAUDE_ACCOUNTS_FAKE_PS_FILE="$root/ps.txt" \\
  .build/debug/ClaudeAccountsApp
ENV
