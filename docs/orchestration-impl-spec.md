# Implementation Spec: Claude→Codex Orchestration System

This document is the implementation brief for Codex. Read it fully before starting.

## What to implement

Three files need their TODO sections filled in. Everything else is already done.

---

## 1. `scripts/run-headless.sh`

Implement `_build_codex_headless_cmd` and `_build_claude_headless_cmd`, then wire up execution.

**First: discover the Codex headless invocation syntax**
Run `codex --help` and `codex resume --help` inside the container.
Two things to discover:
1. How to pass a prompt non-interactively: `codex --input "text"` or `codex "text"`
2. How to resume a session with a new prompt: `codex resume <id> --input "text"` or similar

The prompt text comes from reading the spec file (already in `$PROMPT`).
The session ID (if any) comes from `$CODEX_SESSION_ID` env var.

**`_build_codex_headless_cmd` requirements:**
- Read `disable_sandbox` from `$CONFIG_PATH` using `config_bool`
- Read `common_args` from `$CONFIG_PATH` using `config_list`
- Build a bash array `CMD=(codex ...)` with the appropriate flags
- Add the prompt as the final argument
- Set the array as a global `CMD` (the caller will run `"${CMD[@]}"`)
- Do NOT add `--resume` or session flags

**`_build_claude_headless_cmd` requirements:**
- Claude non-interactive: `claude --print "prompt"` (verify with `claude --help`)
- Read `auth_mode`, `disable_permissions`, `common_args` from `$CONFIG_PATH`
- Apply same auth logic as `_launch_claude` in `run-tool.sh`
- Set global `CMD` array

**Execution (replace the placeholder at the bottom of the file):**
```bash
if [[ "$TOOL" == "codex" ]]; then
  _build_codex_headless_cmd
else
  _build_claude_headless_cmd
fi

EXIT_CODE=0
if [[ -n "$OUTPUT_FILE" ]]; then
  "${CMD[@]}" 2>&1 | tee "$OUTPUT_FILE" || true
  EXIT_CODE="${PIPESTATUS[0]}"
else
  "${CMD[@]}" 2>&1 || EXIT_CODE=$?
fi

echo "run-headless: exit $EXIT_CODE" >&2
exit "$EXIT_CODE"
```

---

## 2. `scripts/task-manager.sh`

Implement all six functions. The dispatch block at the bottom is already done.

**`task_create <name> <spec-file-or-text> [--tool codex|claude] [--workdir /path]`**

Parse args: `name` and `spec` are positional, `--tool` and `--workdir` are flags.

Name validation (same regex as session names): `[a-z0-9][a-z0-9_-]*`
```bash
if [[ ! "$name" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
  echo "Invalid task name '$name': use lowercase letters, digits, hyphens, underscores" >&2
  exit 1
fi
```

Fail if `$TASKS_DIR/$name` already exists.

If `$spec` is a readable file: `cp "$spec" "$(_task_dir "$name")/spec.md"`
Otherwise: `printf '%s\n' "$spec" > "$(_task_dir "$name")/spec.md"`

Write `metadata.json`:
```json
{
  "id": "<gen_uuid>",
  "name": "<name>",
  "status": "pending",
  "tool": "<tool, default codex>",
  "workdir": "<workdir, default $PWD>",
  "created_at": "<now_iso>",
  "updated_at": "<now_iso>",
  "started_at": null,
  "finished_at": null,
  "exit_code": null
}
```

Use `atomic_write_file` for all writes. Print the name to stdout on success.

---

**`task_run <name> [--wait]`**

**Default: ASYNC** — SSH-resilient. Connection drop = task keeps running.
**`--wait`**: block and stream live.

1. `_require_task "$name"`
2. Check status is `pending` or `failed`; reject `running`/`done`
3. `_task_set_status "$name" "running"`
4. Get `tool`, `workdir`, `codex_session_id` from metadata via `_task_get_field`

**Async launch:**
```bash
local log="$(_task_output "$name")"
(
  local ec=0
  CODEX_SESSION_ID="$codex_session_id" \
  /scripts/run-headless.sh "$tool" "$(_task_spec "$name")" \
    --workdir "$workdir" --output-file "$log" || ec=$?
  _task_set_status "$name" "$([ $ec -eq 0 ] && echo done || echo failed)"
  jq --argjson ec $ec '. + {"exit_code": $ec}' "$(_task_meta "$name")" \
    | atomic_write_file "$(_task_meta "$name")"
) </dev/null >>"$log" 2>&1 &
disown
echo "Task '$name' running in background. Check: task_output $name"
```

**Sync (--wait):** same but foreground + tee to stdout.
7. Write `exit_code` to metadata:
   ```bash
   jq --argjson ec "$EXIT_CODE" '. + {"exit_code": $argjson}' \
     "$(_task_meta "$name")" | atomic_write_file "$(_task_meta "$name")"
   ```
   (Use flock via `_task_set_status` pattern)
8. `_task_set_status "$name" "$([ "$EXIT_CODE" -eq 0 ] && echo done || echo failed)"`
9. Print: `"Task $name finished: $(status) (exit $EXIT_CODE)"`
10. `exit "$EXIT_CODE"`

---

**`task_list [--tool codex|claude] [--status pending|running|done|failed]`**

Parse optional `--tool` and `--status` filter flags.

Scan `$TASKS_DIR/*/metadata.json` with glob. For each, read fields with `jq`.
Apply filters. Print table:
```
NAME             TOOL    STATUS    WORKDIR                  CREATED
auth-impl        codex   done      /workspace/my-project    2026-04-22T17:00:00Z
```

Use `printf '%-20s %-8s %-10s %-30s %s\n'` for alignment.
If nothing matches, print `"No tasks found."`.

---

**`task_status <name>`**

```
Task:     auth-impl
Tool:     codex
Status:   done (exit 0)
Workdir:  /workspace/my-project
Created:  2026-04-22T17:00:00Z
Started:  2026-04-22T17:01:00Z
Finished: 2026-04-22T17:08:43Z

Spec (first 5 lines):
  Implement JWT auth in src/auth.ts...

Last output (last 10 lines):
  All tests passed.
```

Use `head -5` and `tail -10` with `sed 's/^/  /'` for indentation.

---

**`task_output <name>`**

- Status `pending`: `echo "Task '$name' has not been run yet. Use: task_run $name"`
- Status `running`: `echo "Task '$name' is still running. Try again later."`
- Status `done`/`failed`: `cat "$(_task_output "$name")"`
- No output file even when done: `echo "No output captured for task '$name'."`

---

**`task_delete <name>`**

1. `_require_task "$name"`
2. Status must not be `running` — exit 1 with message if it is
3. `rm -rf "$(_task_dir "$name")"`
4. `echo "Deleted task: $name"`

---

## 3. `bin/code` — `_cmd_task`

```bash
_cmd_task() {
  local sub="${1:-}"
  shift || true

  case "$sub" in
    create|list|status|output|delete)
      _require_env_file
      _ensure_running
      # For 'create': if $2 looks like a host file path that exists, copy it in first
      if [[ "$sub" == "create" && $# -ge 2 && -f "${2:-}" ]]; then
        local tmp_name; tmp_name="task-spec-$(date +%s).md"
        docker cp "$2" "claud-dev:$CONTAINER_TMP_DIR/$tmp_name"
        set -- "$1" "$CONTAINER_TMP_DIR/$tmp_name" "${@:3}"
      fi
      "${COMPOSE_CMD[@]}" -f "$REPO_DIR/docker-compose.yml" --env-file "$ENV_FILE" \
        exec -T \
        -e TASKS_DIR="$(yq -r '.orchestration.tasks_dir // "/data/tasks"' "$CONFIG_PATH")" \
        dev /scripts/task-manager.sh "$sub" "$@"
      ;;
    run)
      _require_env_file
      _ensure_running
      # -it so the user can watch streaming output from Codex
      "${COMPOSE_CMD[@]}" -f "$REPO_DIR/docker-compose.yml" --env-file "$ENV_FILE" \
        exec -it \
        -e TASKS_DIR="$(yq -r '.orchestration.tasks_dir // "/data/tasks"' "$CONFIG_PATH")" \
        dev /scripts/task-manager.sh run "$@"
      ;;
    "")
      echo "Usage: code task <create|run|list|status|output|delete> [args]" >&2
      exit 1
      ;;
    *)
      echo "Unknown task subcommand: $sub" >&2
      echo "Usage: code task <create|run|list|status|output|delete> [args]" >&2
      exit 1
      ;;
  esac
}
```

Note: `yq` must be available on the host for the TASKS_DIR lookup. If it's not,
fall back to the default: `TASKS_DIR="/data/tasks"`.

---

## Testing

Run after implementation:
```bash
bash tests/run.sh orchestration
```

This runs `tests/inside/test-task-manager.sh` inside the container.
It does NOT test `task_run` end-to-end (that would require a live AI call).
It tests all CRUD operations, state transitions, and error cases.

## Order of implementation

1. `scripts/run-headless.sh` — discover headless flags first, implement build+exec
2. `scripts/task-manager.sh` — implement all six functions
3. `bin/code` `_cmd_task` — wire up host-side dispatch
4. Run `bash tests/run.sh orchestration` and fix failures
