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
| `$HOME/.claude/`           | Claude Code config, auth token, session history |
| `$HOME/.codex/`            | Codex CLI config and auth |
| `$HOME/.npm-global/`       | npm global packages (persisted via volume) |
| `$HOME/.local/`            | pip user packages (persisted via volume) |
| `/data/sessions.json`      | Session index (shared with host) |
| `/data/tasks/`             | Orchestration tasks (specs, outputs, status) |
| `/scripts/`                | Container management scripts |
| `/config/settings.yml`     | Wrapper settings: Claude auth mode, Codex sandbox behavior, default args |
| `/repo/.env`               | API keys, API endpoints, and host-specific values |
| `/workspace/` or host path | Current project (host directory mounted at same path) |

## The user's working directory

The host's current directory is mounted at the same absolute path inside the container. So if the user is working in `$HOST_HOME/my-project` on the host, that same path is available here.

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

## Orchestration: delegating work to Codex

You can spawn a headless Codex instance to implement tasks while you plan and review.
This is the preferred workflow for implementation-heavy work.

**How it works:**
1. You write a task spec (what Codex should implement, with full context)
2. `task_create` saves it; `task_run` launches Codex non-interactively
3. Codex implements, output is captured in `/data/tasks/<name>/output.md`
4. You read the output, review with `git diff`, and iterate if needed

**From inside this container (via Bash tool):**
```bash
# Source the task manager
source /scripts/task-manager.sh

# Create a task (inline spec or path to a spec file)
task_create "auth-impl" "Implement JWT auth in src/auth.ts using jsonwebtoken.
Context: Express app, users stored in PostgreSQL via prisma.
Requirements:
- POST /auth/login returns signed JWT
- Middleware validateJwt for protected routes
- Tests in src/auth.test.ts" \
  --tool codex --workdir "$HOST_HOME/my-project"

# Run it (blocks until Codex finishes, streams output)
task_run "auth-impl"

# Check output
task_output "auth-impl"

# List all tasks
task_list
```

**Writing good specs for Codex:**
- Include the full file paths to touch
- Mention existing patterns to follow (e.g. "same style as src/users.ts")
- List explicit requirements, not just "implement X"
- If fixing a test failure: paste the exact error message into the spec
- Keep specs focused — one logical unit per task

**Iterating:**
```bash
# If Codex output shows errors or tests fail, create a follow-up task:
task_create "auth-impl-fix" "The previous auth implementation failed:
<paste relevant error here>
Fix: <specific thing to fix>" --tool codex --workdir "$HOST_HOME/my-project"
task_run "auth-impl-fix"
```

**From the host (user-facing):**
```
code task list
code task status auth-impl
code task output auth-impl
```
