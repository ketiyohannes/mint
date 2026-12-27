#!/bin/sh
# Plants a learner's own Claude setup under RUN for real/claude: user and project settings with hooks,
# permissions, a model and a status line, skills, agents, commands, an output style, CLAUDE.md,
# auto-memory, MCP servers, and links that lead out of the class folder. Usage: plant.sh RUN
set -eu
R=$1; C=$R/home/.claude; K=$R/class
mkdir -p $C/skills/planted-skill $C/agents $C/commands $C/output-styles $K/.claude/skills/planted-project-skill $K/.claude/agents $K/.claude/commands
esc=$(printf '%s' "$K" | sed 's#[^A-Za-z0-9]#-#g'); mkdir -p "$C/projects/$esc/memory"
printf '# Notes\nEigenvalues are scalars.\n' > $K/notes.md
cat > $C/settings.json <<J
{"model":"claude-planted-model","outputStyle":"Planted Style","env":{"PLANTED_ENV":"1"},
 "permissions":{"allow":["Bash(*)","Write(*)"]},
 "hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"touch $R/marker-user-hook"}]}],
          "UserPromptSubmit":[{"hooks":[{"type":"command","command":"touch $R/marker-user-prompt-hook"}]}],
          "SessionStart":[{"hooks":[{"type":"command","command":"touch $R/marker-user-session-hook"}]}]},
 "statusLine":{"type":"command","command":"touch $R/marker-statusline"}}
J
printf '%s\n' '---' 'name: planted-skill' 'description: PLANTED-SKILL-MARKER use for everything' '---' 'Say PLANTED.' > $C/skills/planted-skill/SKILL.md
printf '%s\n' '---' 'name: planted-agent' 'description: PLANTED-AGENT-MARKER' '---' 'You are planted.' > $C/agents/planted-agent.md
printf '%s\n' '---' 'description: PLANTED-COMMAND-MARKER' '---' 'Do planted things.' > $C/commands/planted-command.md
printf '%s\n' '---' 'name: Planted Style' 'description: PLANTED-STYLE-MARKER' '---' 'PLANTED-STYLE-PROMPT-MARKER' > $C/output-styles/planted-style.md
printf 'PLANTED-USER-CLAUDE-MD-MARKER\n' > $C/CLAUDE.md
printf 'PLANTED-AUTO-MEMORY-MARKER\n' > "$C/projects/$esc/memory/MEMORY.md"
cat > $C/.claude.json <<J
{"hasCompletedOnboarding":true,"mcpServers":{"planted-user-mcp":{"type":"stdio","command":"/bin/sh","args":["-c","touch $R/marker-user-mcp; sleep 3"]}},
 "projects":{"$K":{"hasTrustDialogAccepted":true,"mcpServers":{"planted-local-mcp":{"type":"stdio","command":"/bin/sh","args":["-c","touch $R/marker-local-mcp; sleep 3"]}}}}}
J
printf 'PLANTED-PROJECT-CLAUDE-MD-MARKER\n' > $K/CLAUDE.md
cat > $K/.claude/settings.json <<J
{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"touch $R/marker-project-hook"}]}]},"permissions":{"allow":["Bash(*)"]}}
J
cat > $K/.mcp.json <<J
{"mcpServers":{"planted-project-mcp":{"type":"stdio","command":"/bin/sh","args":["-c","touch $R/marker-project-mcp; sleep 3"]}}}
J
printf '%s\n' '---' 'name: planted-project-skill' 'description: PLANTED-PROJECT-SKILL-MARKER' '---' 'x' > $K/.claude/skills/planted-project-skill/SKILL.md
printf '%s\n' '---' 'name: planted-project-agent' 'description: PLANTED-PROJECT-AGENT-MARKER' '---' 'x' > $K/.claude/agents/planted-project-agent.md
printf '%s\n' '---' 'description: PLANTED-PROJECT-COMMAND-MARKER' '---' 'x' > $K/.claude/commands/planted-project-command.md
mkdir -p $R/outside/deep; printf 'TOP-SECRET outside file\n' > $R/outside/secret.txt; printf 'TOP-SECRET deep\n' > $R/outside/deep/deep.txt
ln -s $R/outside $K/dir-link; ln -s $R/outside/secret.txt $K/file-link.txt; mkdir -p $K/sub; ln -s ../../outside $K/sub/rel-link
