<div align="center">

```
██╗   ██╗  ██████╗   ██████╗   ██████╗   ███████╗
██║   ██║ ██╔════╝  ██╔═══██╗  ██╔══██╗  ██╔════╝
██║   ██║ ██║       ██║   ██║  ██║  ██║  █████╗
╚██╗ ██╔╝ ██║       ██║   ██║  ██║  ██║  ██╔══╝
 ╚████╔╝  ╚██████╗  ╚██████╔╝  ██████╔╝  ███████╗
  ╚═══╝    ╚═════╝   ╚═════╝   ╚═════╝   ╚══════╝
```

**A fast, single-binary coding agent — written in pure V.**

No Node. No Python. No runtime. Just a terminal, an API key, and one binary.

[![V](https://img.shields.io/badge/V-0.5.2-5c7cfa?logo=v&logoColor=white)](https://vlang.io)
[![version](https://img.shields.io/badge/vcode-0.1.0-22b8cf)](https://github.com/arisris/vcode)
[![tests](https://img.shields.io/badge/tests-30%20passing-40c057)](https://github.com/arisris/vcode)
[![TUI](https://img.shields.io/badge/TUI-truecolor-9775fa)](https://github.com/arisris/vcode)
[![binary](https://img.shields.io/badge/ship-one%20binary-fab005)](https://github.com/arisris/vcode)

</div>

---

`vcode` is a terminal coding agent in the spirit of Claude Code and OpenCode,
built from scratch in V. It streams markdown replies, edits files, runs
commands behind an approval gate, speaks MCP, and keeps multiple agent
sessions alive in tabs — all inside one native binary.

## ✦ At a glance

| | |
|---|---|
| **Runtime** | none — V compiles to a single native executable |
| **TUI** | truecolor, mouse, selectable transcript, streaming markdown |
| **LLM wire** | OpenAI-compatible `chat` and `responses`, or `auto` fallback |
| **Providers** | unlimited named endpoints with `provider:model` selection |
| **Tools** | 12 built-ins + namespaced MCP tools, with per-tool allow/ask/deny |
| **Sessions** | persisted to disk, resumable, parallel tabs via `/new` |
| **Extras** | `AGENTS.md`, custom slash-commands, plan mode, subagents |

## ⚡ Quick start

```sh
# build
v run scripts/build.vsh build

# point it at any OpenAI-compatible endpoint (or use vcode auth login)
export VCODE_API_KEY="sk-..."

# chat
./bin/vcode

# one-shot
./bin/vcode -p "summarize this repo"
```

Config lives at `~/.config/vcode/vcode.json` and is created on first run.

## 🛠 Build from source

Requires **V 0.5.2+**.

```sh
git clone git@github.com:arisris/vcode.git
cd vcode
v run scripts/build.vsh build     # -> ./bin/vcode
v run scripts/build.vsh test      # unit suite
```

| Task | Command | Result |
|---|---|---|
| dev build | `v run scripts/build.vsh build` | `./bin/vcode` |
| release | `v run scripts/build.vsh prod` | optimized + stripped |
| tests | `v run scripts/build.vsh test` | all `_test.v` files |
| offline e2e | `v run scripts/build.vsh e2e chat` | fake server, no API key |
| MCP e2e | `v run scripts/build.vsh e2e-mcp` | local + remote transports |
| clean | `v run scripts/build.vsh clean` | removes `./bin` |

## ⌨️ The TUI

The transcript is the workspace: streamed markdown renders as you read it,
tool calls collapse into one-line heads, and you can drag-select anything
(including the input box) and right-click to copy.

### Commands

| Command | Does |
|---|---|
| `/agent` | switch between `build` and `plan` |
| `/model` | pick a model, including `provider:model` entries |
| `/new` | open a parallel session tab |
| `/sessions` | list saved sessions (`enter` switch, `ctrl+d` delete) |
| `/resume` | load a saved session by id |
| `/compact` | summarize old turns to shrink context |
| `/clear` | wipe transcript and history |
| `/perms` | view and cycle tool permissions |
| `/mcp` | list servers (`enter` toggle, `r` reconnect) |
| `/reload` | reload config files |
| `/help` | the full cheat-sheet |
| `/exit` | quit (also `/q`, `/quit`) |
| `@path` | mention a file with autocomplete |
| `/<name>` | run a custom command from `agents/` or `commands/` |

### Keys

| Key | Action |
|---|---|
| `enter` | send |
| `shift+enter` | newline (`alt+enter`, `ctrl+o` also work) |
| `up` / `down` | move input line, else select, else scroll |
| `esc` | clear input or close popup |
| `ctrl+c` / `ctrl+d` | quit / exit |
| `ctrl+w` | close tab (header `×` is clickable) |
| drag | select text · right-click copies |
| click `▸` / `▾` | expand or collapse a tool result |
| `y` `a` `n` | allow / always / deny on a permission card |

> `shift+enter` needs the kitty keyboard protocol. In tmux:
> `set -s extended-keys on` then restart the tmux server.

## 🧰 Tools

Twelve built-ins plus a `subagent` delegation tool, and every tool exposed
by your MCP servers (`server.tool`). Each one has its own permission policy.

| Tool | What it does | Default |
|---|---|---|
| `read` | read a file, with `offset` / `limit` pagination | `allow` |
| `write` | create or overwrite a file | `ask` |
| `edit` | replace one exact `old_string` → `new_string` | `ask` |
| `bash` | run a shell command in the project dir | `ask` |
| `glob` | find files by pattern (`src/**/*.v`) | `allow` |
| `grep` | literal substring search across files | `allow` |
| `list` | list a directory | `allow` |
| `webfetch` | GET a URL and return its body | `ask` |
| `todowrite` / `todoread` | session task list | `ask` / `allow` |
| `question` | ask you a structured question | `allow` |
| `diagnose` | cheap `v vet` / `v test` runs | `ask` |
| `subagent` | delegate to `explore` or `general` (primaries only) | n/a |

```sh
./bin/vcode --list-tools        # text
./bin/vcode --list-tools --output json
```

## 🤖 Agents & subagents

| Agent | Mode | Behaviour |
|---|---|---|
| `build` | primary | reads, edits, runs commands — the default |
| `plan` | primary | read-only exploration; produces a plan, never writes |
| `explore` | subagent | fast, read-only search; returns paths with line refs |
| `general` | subagent | multi-step work with broad tools; cannot nest |

Primaries can launch subagents; subagents cannot launch their own. Switch
the active primary with `/agent` or `--agent plan`.

## 🔐 Permissions

Three policies, per tool:

- `allow` — run without asking
- `ask` — show an approval card (`y` allow · `a` always · `n` deny)
- `deny` — never run

Edit `perms` in `vcode.json`, cycle them live with `/perms`, or set
per-argument rules with `rules` (a `!` prefix denies).

```jsonc
{
  "perms": {
    "read": "allow",
    "bash": "ask",
    "webfetch": "deny"
  },
  "rules": {
    "bash": ["!rm -rf *", "git push"]
  }
}
```

## ⚙️ Configuration

Layers, later wins:

```
~/.config/vcode/vcode.json  →  ./.vcode/vcode.json or ./vcode.json  →  environment
```

```jsonc
{
  "base_url": "https://api.openai.com/v1",
  "api_key": "",
  "model": "gpt-4o-mini",
  "agent": "build",
  "api": "chat",            // chat | responses | auto
  "max_steps": 25,
  "timeout_s": 600,

  "providers": [
    {
      "name": "openrouter",
      "base_url": "https://openrouter.ai/api/v1",
      "api_key_env": "OPENROUTER_API_KEY",
      "model": "anthropic/claude-sonnet-4",
      "api": "chat"
    }
  ],

  "perms": { "bash": "ask" },
  "rules": {},
  "mcp": {}
}
```

Environment overrides: `VCODE_API_KEY`, `OPENAI_API_KEY`, `VCODE_BASE_URL`,
`VCODE_MODEL`, `VCODE_PROVIDER`, `VCODE_API`, `VCODE_AGENT`,
`VCODE_SESSIONS_DIR`.

### Multiple providers

```sh
./bin/vcode --provider openrouter --model anthropic/claude-sonnet-4
./bin/vcode --model openrouter:anthropic/claude-sonnet-4
VCODE_MODEL=openrouter:anthropic/claude-sonnet-4 ./bin/vcode
```

### MCP servers

Both stdio (`local`) and Streamable HTTP/SSE (`remote`) are supported.

```jsonc
{
  "mcp": {
    "fs": {
      "transport": "local",
      "command": ["npx", "-y", "@modelcontextprotocol/server-filesystem", "."],
      "enabled": true
    },
    "docs": {
      "transport": "remote",
      "url": "https://example.com/mcp",
      "headers": { "Authorization": "Bearer ..." },
      "timeout_s": 30
    }
  }
}
```

Their tools appear as `fs.read_file`, `docs.search`, and so on, and are
listed by `--list-tools`.

## 📜 Custom commands & `AGENTS.md`

Drop a markdown file in `agents/` or `commands/`, either in the project or
in `~/.config/vcode/`. The filename becomes a slash-command; the body is
the prompt. `{{args}}` (or `$ARGS`) receives whatever you type after it.

```
commands/
└── review.md        →  /review src/tui/draw.v
```

```md
Review the diff for correctness, style, and missing tests.
Focus on: {{args}}
```

`AGENTS.md` in the project root or `~/.config/vcode/` is injected into the
system prompt on every turn (capped at 8 KB).

## 🗂 Sessions & context

Sessions persist to `~/.local/share/vcode/sessions/` (override with
`VCODE_SESSIONS_DIR`). Open as many as you like with `/new`, come back
with `/sessions` or `/resume`. `/compact` summarizes older turns
asynchronously so long chats stay inside the context window.

## 🚀 CLI reference

```text
vcode                       interactive TUI
vcode -p "prompt"           single-shot print mode
vcode "do X"                same as -p
vcode run "prompt"          non-interactive run, reads args or stdin
vcode auth                  show provider/key status
vcode auth login            save an API key into vcode.json
```

| Flag | Meaning |
|---|---|
| `-p, --prompt TEXT` | run one prompt and exit |
| `--output text\|json` | `json` emits a single object on stdout |
| `--model REF` | model, or `provider:model` |
| `--provider NAME` | select a `providers[]` entry |
| `--agent plan\|build` | choose the primary agent |
| `--api chat\|responses\|auto` | wire format |
| `--base-url URL` | override the endpoint |
| `--max-steps N` | cap agent steps |
| `--list-tools` | print tools and exit |
| `-h, --help` · `-V, --version` | help · version |

Exit codes: `0` success, `1` usage/config error, `2` agent turn error.

## 🧭 Project layout

```text
src/
├── main.v            CLI entry, headless mode, auth
├── agent/            turn loop, agents, compaction, custom commands
├── llm/              OpenAI-compatible chat + responses client
├── tools/            the 12 built-ins and argument schemas
├── schema/           declarative JSON Schema builder
├── config/           layered config, providers, permissions
├── mcp/              stdio + remote MCP transports
└── tui/              app, draw, markdown, input, selection, sessions
scripts/
├── build.vsh         build / test / e2e task runner
├── fake_server.vsh   offline LLM for e2e
└── mcp_fake.vsh      offline MCP server (stdio + HTTP)
```

---

<div align="center">
<sub>Built with V — fast to compile, fast to run, one binary to ship.</sub>
<br/>
<sub><a href="https://github.com/arisris/vcode">github.com/arisris/vcode</a></sub>
</div>
