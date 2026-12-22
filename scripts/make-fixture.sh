#!/bin/bash
# Builds a scratch set of Claude accounts for running the app without touching real data.
#
# Usage: scripts/make-fixture.sh <empty-or-new-folder>
#
# Creates, under the folder:
#   support/config.json      Main (default) and Second, Second's layout follows Main
#   home/.claude/            main CLI folder: projects/ with transcripts, CLAUDE.md, agents/, skills/{alpha,beta,gamma}
#   home/.claude-second/     Second's CLI folder: own CLAUDE.md, agents linked, skills/alpha linked
#   Main/, Second/           desktop data folders with session records and sidebar layouts
#   work/                    the working folder the sessions point at
#   trash/                   where removals go (CLAUDE_ACCOUNTS_TRASH_DIR)
#   ps.txt                   an idle process list (CLAUDE_ACCOUNTS_FAKE_PS_FILE)
#
# Then prints the environment to run the app with. Refuses a folder that is not empty.
set -euo pipefail

root="${1:?usage: make-fixture.sh <folder>}"
mkdir -p "$root"
if [ -n "$(ls -A "$root")" ]; then
  echo "refused: $root is not empty" >&2
  exit 1
fi
root="$(cd "$root" && pwd -P)"
home="$root/home"
main_cli="$home/.claude"
second_cli="$home/.claude-second"
main_sessions="$root/Main/claude-code-sessions/acc-main/org-main"
second_sessions="$root/Second/claude-code-sessions/acc-second/org-second"

mkdir -p "$root/support" "$root/work/atlas" "$root/work/site" "$root/trash" \
  "$main_cli/projects/work" "$main_cli/agents" "$main_cli/skills" \
  "$second_cli/skills" "$main_sessions" "$second_sessions"

echo "1 /usr/sbin/cfprefsd" > "$root/ps.txt"

# Main CLI folder.
printf '# Rules\n\nShared rules for every account.\n' > "$main_cli/CLAUDE.md"
printf 'name: reviewer\n' > "$main_cli/agents/reviewer.md"
printf 'name: planner\n' > "$main_cli/agents/planner.md"
for skill in alpha beta gamma; do
  mkdir -p "$main_cli/skills/$skill"
  printf 'name: %s\n' "$skill" > "$main_cli/skills/$skill/SKILL.md"
done

# Second's CLI folder.
printf '# Second only\n' > "$second_cli/CLAUDE.md"
ln -s ../.claude/agents "$second_cli/agents"
ln -s ../../.claude/skills/alpha "$second_cli/skills/alpha"

# Session records: four in Main, one of them also in Second.
record() { # file sessionId cliId cwd title activity
  cat > "$1" <<JSON
{"sessionId":"$2","cliSessionId":"$3","cwd":"$4","title":"$5","isArchived":false,"lastActivityAt":$6}
JSON
  printf '{}\n' > "$main_cli/projects/work/$3.jsonl"
}
record "$main_sessions/local_s1.json" local_s1 cli-s1 "$root/work/atlas" "Atlas invoices" 1765400000000
record "$main_sessions/local_s2.json" local_s2 cli-s2 "$root/work/atlas" "Atlas import" 1765410000000
record "$main_sessions/local_s3.json" local_s3 cli-s3 "$root/work/site" "Site copy" 1765420000000
record "$main_sessions/local_s4.json" local_s4 cli-s4 "$root/work/site" "Site deploy" 1765430000000
record "$second_sessions/local_s3.json" local_s3 cli-s3 "$root/work/site" "Site copy" 1765420000000

# Sidebar layouts: Main has Work and Atlas; Second only has Work.
cat > "$root/Main/claude_desktop_config.json" <<JSON
{"preferences":{"epitaxyPrefs":{
  "dframe-code-sections":{"acc-main/org-main":{"sections":[
    {"id":"m-work","name":"Work","kind":"manual","order":1,"color":"blue"},
    {"id":"m-fin","name":"Atlas","kind":"manual","order":2,"color":"green"}]}},
  "dframe-group-scopes":{"acc-main/org-main":{
    "groups":[{"id":"m-work","name":"Work","mode":"code"},{"id":"m-fin","name":"Atlas","mode":"code"}],
    "assignments":{"code:local_s1":"m-fin","code:local_s2":"m-fin","code:local_s3":"m-work","code:local_s4":"m-work"},
    "order":{}}},
  "dframe-local-slice":{"pinnedOrder":["code:local_s4"]},
  "code-projects-order.acc-main":["$root/work/site","$root/work/atlas"]}}}
JSON
cat > "$root/Second/claude_desktop_config.json" <<JSON
{"preferences":{"epitaxyPrefs":{
  "dframe-code-sections":{"acc-second/org-second":{"sections":[
    {"id":"s-work","name":"Work","kind":"manual","order":1,"color":"blue"}]}},
  "dframe-group-scopes":{"acc-second/org-second":{
    "groups":[{"id":"s-work","name":"Work","mode":"code"}],"assignments":{},"order":{}}},
  "dframe-local-slice":{"pinnedOrder":[]},
  "code-projects-order.acc-second":[]}}}
JSON

cat > "$root/support/config.json" <<JSON
{"accounts":[
  {"id":"main","label":"Main","badge":"M","isDefault":true,"dataDir":"$root/Main","cliConfigDir":"$main_cli","layoutAuto":false},
  {"id":"second","label":"Second","badge":"2","isDefault":false,"dataDir":"$root/Second","cliConfigDir":"$second_cli","layoutFrom":"main","layoutAuto":true}
]}
JSON

cat <<ENV
Fixture ready at $root. Run the app with:
  CLAUDE_ACCOUNTS_HOME="$root/support" \\
  CLAUDE_ACCOUNTS_HOME_OVERRIDE="$home" \\
  CLAUDE_ACCOUNTS_TRASH_DIR="$root/trash" \\
  CLAUDE_ACCOUNTS_FAKE_PS_FILE="$root/ps.txt" \\
  .build/debug/ClaudeAccountsApp
ENV
