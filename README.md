# t3-sbx

One command to run [T3 Code](https://github.com/pingdotgg/t3code) agents inside a [Docker Sandbox](https://docs.docker.com/ai/sandboxes/) (`sbx`).

T3 Code has no built-in Docker Sandboxes support yet, but it can connect to a sandbox over SSH. This script does the setup for you:

- signs you in to Docker if your sign-in expired
- creates a sandbox for the current folder, with the T3 Code kit included (asks first; reuses an existing sandbox with the same name)
- gives it allow-all network access, so agents never wait on firewall approvals (the sandbox itself is what protects your machine)
- starts it detached, so it doesn't auto-stop when T3's SSH connection drops
- turns on SSH access to it
- checks that the T3 server can start inside, and installs build tools if it can't
- offers to set up a [shared queue](#shared-queue-for-heavy-commands), so parallel agents don't all build at once
- prints exactly what to type into T3 Code

## Requirements

- Docker Sandboxes CLI **0.37.0+** (the script runs `sbx login` for you if you're signed out)
  - macOS: `brew install docker/tap/sbx`
  - Windows: `winget install Docker.sbx` (run the script from Git Bash or WSL)
- `ssh` and `bash`
- T3 Code desktop app

## Usage

From your project folder:

```bash
curl -fsSL https://raw.githubusercontent.com/lepreem/t3-sbx/main/t3-sbx.sh | bash
```

To give the sandbox a custom name:

```bash
curl -fsSL https://raw.githubusercontent.com/lepreem/t3-sbx/main/t3-sbx.sh | bash -s -- my-sandbox
```

The script lowercases folder names and custom names for new sandboxes and SSH hosts. For example, `MyApp` becomes `myapp` at `myapp.sbx`. It preserves the project path and reuses existing sandboxes even if their names differ in capitalization.

Always run it with `curl` like this, so you get the latest version. A copy saved in a project folder can drift out of date.

Optional environment variables:

| Variable | Default  | What it does                                      |
|----------|----------|---------------------------------------------------|
| `AGENT`  | `claude` | Agent template the sandbox is based on            |
| `KIT`    | (auto)   | Use a specific T3 kit instead of the known names  |
| `HEAVY`  | (asks)   | `1` sets up the shared queue, `0` skips it        |

Put them before `bash`, not before `curl`: `curl -fsSL ... | HEAVY=1 bash`.

## Then, in T3 Code

1. **Settings → Connections → add environment → SSH**
2. Host: `<name>.sbx`, User: `agent`
3. Connect. The first connection can take a minute.
4. Add a project, pick the sandbox environment, and type the folder path the script printed. It's the **same path as on your Mac** (e.g. `/Users/you/projects/my-app`). Don't pick `~/workspace`: it exists in the sandbox but is empty.

## Shared queue for heavy commands

Several agents building at the same time can run a small sandbox out of memory. If you answer yes when the script asks, it:

- installs `heavy` in the sandbox: `heavy <command>` runs one command at a time, and the others wait their turn. After 60 seconds of waiting (change it with `HEAVY_WAIT`), it gives up with exit code 75.
- adds a "Shared sandbox" section to `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md` in the sandbox, telling agents to use `heavy` for full builds, full test suites and installs. Anything already in those files is kept.

Agents follow this because their instructions say so; nothing blocks a build run without `heavy`. Threads that are already open need a restart to pick it up. To add it to an existing sandbox, rerun the script.

## Cleanup

```bash
sbx rm <name>
```

Also remove the environment in T3 Code; it doesn't delete the sandbox for you.

## Troubleshooting

- **"mount policy denied … no applicable policies"** or **"global network policy has not been initialized"**: sbx's policies were reset. Rerun the script, or run `sbx policy init allow-all`.
- **T3 Code keeps saying "reconnecting"**: the sandbox probably stopped (check `sbx ls`). Sandboxes started by `sbx create` or an attached `sbx run` auto-stop ~30s after their last session disconnects. Restart it detached with `sbx run -d --name <name>`, or just rerun the script. You also need this after a reboot or `sbx stop`.
- **"Remote T3 server did not become ready"**: usually missing build tools or a full disk. Rerun the script; it checks both.
- **SSH test fails**: run `ssh <name>.sbx` yourself to see the error, and make sure `sbx setup ssh` succeeded.

Not affiliated with T3 or Docker.
