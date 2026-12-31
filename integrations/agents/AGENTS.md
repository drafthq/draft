# Draft

This project uses Draft, a set of skills for planning, building, and reviewing
code. The skills live in `~/.agents/skills/draft/`. If they are missing, run
`npx @drafthq/draft install codex` or `npx @drafthq/draft install opencode`.

## Which skill to use

Read the skill's `SKILL.md` before you start, and follow it.

| Task | Skill |
|---|---|
| Review a diff, a branch, or a track | `draft-review` |
| Plan a feature, a fix, or a refactor | `draft-new-track` |
| Build the tasks in a plan | `draft-implement` |
| Learn a codebase and write its context files | `draft-init` |
| Find the cause of a failure | `draft-debug` |
| Look for bugs | `draft-bughunt` |
| Anything else | `draft`, which lists every command |

## How to read a Draft skill

- `/draft:<name>` means the `draft-<name>` skill. `/draft:review` is `draft-review`.
- `@architect`, `@debugger`, `@planner`, `@rca`, `@reviewer`, `@ops`, and
  `@writer` are roles. Each is described in `~/.agents/skills/draft/core/agents/`.
- Links such as `../../core/shared/graph-query.md` start from the skill's own folder.

## Project context

If this project has a `draft/` folder, read `draft/.ai-context.md` before you
change code. `draft/tracks.md` lists the work in progress.
