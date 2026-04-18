# claud-dev Container — Context for Claude Code

You are running inside a Docker container managed by the **claud-dev** session wrapper.

## What this container is

A shared, reproducible development environment that lets you (Claude) and the user work across multiple machines with consistent tooling. The container is kept running between sessions so installed packages persist.

## Session management system

The host machine has a CLI tool called `code` (in `/repo/bin/code`). It manages sessions stored in `/data/sessions.json`. Each session records:
- A friendly name (set by the user when they exit)
- The tool used (`claude` or `codex`)
- The internal session ID used to resume the conversation
- The working directory

When the user exits you, they are asked to name the session. Next time, they can type `code claude <name>` from any machine to resume.

## Key paths inside this container

| Path                       | Purpose |
|----------------------------|---|
| `/home/dev/.claude/`       | Claude Code config, auth token, session history |
| `/home/dev/.codex/`        | Codex CLI config and auth |
| `/home/dev/.npm-global/`   | npm global packages (persisted via volume) |
| `/home/dev/.local/`        | pip user packages (persisted via volume) |
| `/data/sessions.json`      | Session index (shared with host) |
| `/scripts/`                | Container management scripts |
| `/config/settings.yml`     | Wrapper settings: Claude auth mode, Codex sandbox behavior, default args |
| `/repo/.env`               | API keys, API endpoints, and host-specific values |
| `/workspace/` or host path | Current project (host directory mounted at same path) |

## The user's working directory

The host's current directory is mounted at the same absolute path inside the container. So if the user is working in `/home/morphiny/my-project` on the host, that same path is available here.

## What the user expects from you

- Help with software development tasks in the mounted project directory
- You can freely `npm install`, `pip install`, `apt install` — installs persist until `docker-compose down`
- For `apt` installs you have sudo access
- Be aware that `/data/sessions.json` is shared state — don't modify it unless asked
- If the user asks about the session system itself, the source is in `/scripts/`

## Tools available in this container

- `claude` – Claude Code CLI (that's you!)
- `codex` – OpenAI Codex CLI
- `git`, `curl`, `wget`, `jq`, `python3`, `pip3`, `node`, `npm`
- `sudo apt install <package>` for anything else

## Session workflow reminder

```
# On any machine, from any project directory:
code ls                    # see all sessions
code claude                # start a new session here
code claude --useApi       # start Claude with API auth from config/settings.yml
code claude my-feature     # resume by name
code codex my-feature      # resume codex session by name
```
