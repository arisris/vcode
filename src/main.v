module main

import agent
import config
import json2
import mcp
import os
import tools
import tui

const version = '0.1.0'

// exit codes for headless mode: 0 success, 1 usage/config error,
// 2 agent turn error.
const exit_usage = 1
const exit_turn_error = 2

fn usage() {
	println('vcode ${version} — fast coding agent in pure V\n' +
		'\n' +
		'usage:\n' +
		'  vcode                       interactive TUI\n' +
		'  vcode -p "prompt"           single-shot print mode\n' +
		'  vcode "do X"                same as -p\n' +
		'  vcode run "prompt"          non-interactive run (concise streaming)\n' +
		'  vcode auth                  show provider/key status\n' +
		'  vcode auth login            save an API key into vcode.json\n' +
		'\n' +
		'options:\n' +
		'  -p, --prompt TEXT   run one prompt and exit\n' +
		'  run                 run subcommand (same as -p, reads prompt from args/stdin)\n' +
		'  --output FORMAT     text (default) | json (single JSON object on stdout)\n' +
		'  --model REF         model, or provider:model (e.g. openrouter:anthropic/claude)\n' +
		'  --provider NAME     select a providers[] entry from vcode.json\n' +
		'  --agent NAME        plan | build (default build)\n' +
		'  --api WIRE          chat | responses | auto\n' +
		'  --base-url URL      override base URL\n' +
		'  --max-steps N       cap agent steps\n' +
		'  --list-tools        print tool list and exit\n' +
		'  -h, --help          this help\n' +
		'  -V, --version       version\n' +
		'\n' +
		'config layers (later wins): ~/.config/vcode/vcode.json <-\n' +
		'  ./.vcode/vcode.json or ./vcode.json <- env VCODE_API_KEY /\n' +
		'  OPENAI_API_KEY, VCODE_BASE_URL, VCODE_MODEL, VCODE_API, VCODE_PROVIDER\n' +
		'multi-provider: add providers[] entries (name, base_url, api_key_env,\n' +
		'  model) to vcode.json, then --model NAME:model or VCODE_MODEL=NAME:model.\n' +
		'  Legacy base_url/api_key/model still work and stay the fallback.\n' +
		'custom commands: agents/*.md + commands/*.md in cwd or\n' +
		'  ~/.config/vcode/ become /<name> slash-commands ({{args}} = your text);\n' +
		'  AGENTS.md (same dirs) is injected into the system prompt.\n' +
		'sessions persist to ~/.local/share/vcode/sessions/ (VCODE_SESSIONS_DIR\n' +
		'  overrides); /resume loads one, /compact shrinks context.\n' +
		'permissions (allow | ask | deny) live in vcode.json perms.* —\n' +
		'  safe tools (read/glob/grep/list) default allow, or run /perms or /reload in the TUI')
}

// run_auth implements `vcode auth` (status) and `vcode auth login` (save a
// key). Login is minimal on purpose: pick an endpoint, paste the key,
// it lands in vcode.json (providers[] entry or the legacy api_key).
fn run_auth(rest []string, mut cfg config.Config) {
	if rest.len > 0 && rest[0] == 'login' {
		auth_login(mut cfg)
		return
	}
	for line in cfg.auth_lines() {
		println(line)
	}
	issues := cfg.auth_issues()
	if issues.len == 0 {
		println('auth ok')
		return
	}
	for msg in issues {
		eprintln(msg)
	}
	exit(exit_usage)
}

fn auth_login(mut cfg config.Config) {
	println('vcode auth login — saves the key into ~/.config/vcode/vcode.json')
	mut names := []string{}
	for p in cfg.providers {
		names << p.name
	}
	mut target := ''
	if names.len > 0 {
		println('endpoints: default, ${names.join(', ')}')
		target = os.input('provider (empty = default): ').trim_space()
		if target != '' && target != 'default' && target !in names {
			eprintln('unknown provider `${target}`')
			exit(exit_usage)
		}
		if target == 'default' {
			target = ''
		}
	}
	secret := os.input('api key: ').trim_space()
	if secret == '' {
		eprintln('empty key, nothing saved')
		exit(exit_usage)
	}
	if target == '' {
		cfg.api_key = secret
	} else {
		for mut p in cfg.providers {
			if p.name == target {
				p.api_key = secret
				p.api_key_env = ''
			}
		}
		cfg.provider = target
	}
	cfg.save()
	if target == '' {
		println('saved default api_key to vcode.json')
	} else {
		println('saved api_key for provider `${target}` to vcode.json')
	}
}

fn worker(ag agent.Agent, prompt string) {
	mut m := ag
	m.run_turn(prompt)
}

fn main() {
	mut cfg := config.load_layered()
	mut prompt := ''
	mut print_mode := false
	mut run_sub := false
	mut output := 'text'
	args := os.args[1..]
	// `vcode auth [login]`: provider/key status or minimal interactive login.
	if args.len > 0 && args[0] == 'auth' {
		run_auth(args[1..], mut cfg)
		return
	}
	// --provider without --model adopts the provider default model; an
	// explicit --model (before or after) always wins.
	base_model := cfg.model
	mut i := 0
	for i < args.len {
		a := args[i]
		match a {
			'-h', '--help' {
				usage()
				return
			}
			'-V', '--version' {
				println('vcode ${version}')
				return
			}
			'--list-tools' {
				list_tools(cfg, output)
				return
			}
			'run' {
				// `vcode run ...`: explicit non-interactive run. Only the
				// first arg is treated as the subcommand; anything else
				// named 'run' is prompt text (backward compat).
				if i == 0 && !print_mode && prompt == '' {
					print_mode = true
					run_sub = true
				} else if prompt == '' {
					prompt = a
					print_mode = true
				} else {
					prompt += ' ' + a
				}
			}
			'--output' {
				i++
				if i < args.len {
					output = args[i].to_lower()
					if output != 'text' && output != 'json' {
						eprintln('unknown --output `${args[i]}` (text|json)')
						exit(exit_usage)
					}
				}
			}
			'-p', '--prompt' {
				i++
				if i < args.len {
					prompt = args[i]
					print_mode = true
				}
			}
			'--model' {
				i++
				if i < args.len {
					cfg.apply_model_ref(args[i])
				}
			}
			'--provider' {
				i++
				if i < args.len {
					if !cfg.select_provider(args[i], cfg.model == base_model) {
						eprintln('unknown provider `${args[i]}` (see `vcode auth`)')
						exit(exit_usage)
					}
				}
			}
			'--agent' {
				i++
				if i < args.len {
					a2 := args[i].to_lower()
					if a2 == 'plan' || a2 == 'build' {
						cfg.agent = a2
					} else {
						eprintln('unknown agent `${args[i]}` (plan|build)')
						exit(1)
					}
				}
			}
			'--api' {
				i++
				if i < args.len {
					cfg.api = args[i].to_lower()
				}
			}
			'--base-url' {
				i++
				if i < args.len {
					cfg.base_url = args[i]
				}
			}
			'--max-steps' {
				i++
				if i < args.len {
					cfg.max_steps = args[i].int()
				}
			}
			else {
				if prompt == '' {
					prompt = a
				} else {
					prompt += ' ' + a
				}
				print_mode = true
			}
		}
		i++
	}
	if !print_mode {
		if cfg.effective_api_key() == '' {
			for msg in cfg.auth_issues() {
				eprintln(msg)
			}
			eprintln('(see `vcode auth` / `vcode auth login`)')
			exit(exit_usage)
		}
		tui.run(cfg) or {
			eprintln('tui: ${err.msg()}')
			exit(exit_usage)
		}
		return
	}
	// `vcode run` with no prompt args reads the prompt from piped stdin
	// (never from a tty — that would block waiting for typing).
	if prompt == '' && run_sub && os.is_atty(0) == 0 {
		prompt = os.get_raw_lines_joined().trim_space()
	}
	if prompt == '' {
		eprintln('empty prompt')
		exit(exit_usage)
	}
	if cfg.effective_api_key() == '' {
		for msg in cfg.auth_issues() {
			eprintln(msg)
		}
		eprintln('(see `vcode auth` / `vcode auth login`)')
		exit(exit_usage)
	}
	run_print(mut cfg, prompt, output)
}

// ToolInfo is one --list-tools row (text and --output json share it).
struct ToolInfo {
	name        string
	description string
}

fn list_tools(cfg config.Config, output string) {
	mut items := []ToolInfo{}
	for t in tools.definitions() {
		items << ToolInfo{ name: t.name, description: t.description }
	}
	mut reg := mcp.new_registry()
	mut cfg2 := cfg
	reg.start_all(cfg2)
	for t in reg.tool_snapshot() {
		items << ToolInfo{ name: reg.display_of(t.name), description: t.description }
	}
	reg.stop_all()
	if output == 'json' {
		println(json2.encode(items))
		return
	}
	for it in items {
		println('${it.name}: ${it.description}')
	}
}

// RunToolCall is one tool invocation inside a headless run.
struct RunToolCall {
mut:
	tool   string
	args   string
	ok     bool
	result string
}

// RunResult is the --output json document for -p/run.
struct RunResult {
	model  string
	agent  string
	output string
	tools  []RunToolCall
}

fn run_print(mut cfg config.Config, prompt string, output string) {
	json_mode := output == 'json'
	evch := chan agent.UiEvent{cap: 512}
	replych := chan string{cap: 8}
	mut reg := mcp.new_registry()
	reg.start_all(cfg)
	mut ag := agent.new_agent_for(cfg, evch, replych, cfg.agent, '', 0)
	ag.bind_mcp(reg)
	spawn worker(ag, prompt)
	mut full := ''
	mut calls := []RunToolCall{}
	for {
		ev := <-evch
		match ev.kind {
			'text_delta' {
				full += ev.text
				if !json_mode {
					print(ev.text)
					flush_stdout()
				}
			}
			'tool_announce' {
				calls << RunToolCall{ tool: ev.tool }
				if !json_mode {
					print('\n⏺ ${ev.tool}…')
					flush_stdout()
				}
			}
			'tool_args' {
				if calls.len > 0 {
					calls[calls.len - 1].args = ev.text
				}
				if !json_mode {
					println(' ${ev.text}')
				}
			}
			'tool_result' {
				if calls.len > 0 {
					calls[calls.len - 1].ok = ev.detail != 'failed' && ev.detail != 'denied'
					calls[calls.len - 1].result = ev.text
				}
				if !json_mode {
					println('  └ ${ev.detail}: ${ev.text}')
				}
			}
			'status' {}
			'approval_request' {
				// stdout stays pure for --output json: prompt on stderr.
				eprintln('\nAllow `${ev.tool}`? ${ev.detail}')
				eprint('[y]es / [a]lways / [n]o: ')
				ans := os.get_line().trim_space().to_lower()
				match ans {
					'y', 'yes' {
						replych <- 'allow'
					}
					'a', 'always' {
						replych <- 'allow-always'
					}
					else {
						replych <- 'deny'
					}
				}
			}
			'question_request' {
				qs := tools.parse_questions(ev.text) or {
					eprintln('\nquestion error: ${err.msg()}')
					replych <- 'cancel'
					continue
				}
				mut answers := [][]string{cap: qs.len}
				for q in qs {
					eprintln('\n${q.header}: ${q.question}')
					for oi, o in q.options {
						extra := if o.description == '' { '' } else { ' — ${o.description}' }
						eprintln('  ${oi + 1}. ${o.label}${extra}')
					}
					if q.multiple {
						eprint('Pick numbers comma-separated, or type your own (empty = skip): ')
					} else {
						eprint('Pick a number, or type your own (empty = skip): ')
					}
					line := os.get_line().trim_space()
					mut ans := []string{}
					if line != '' {
						mut parsed := false
						if q.options.len > 0 {
							parts := line.split(',')
							mut ok_all := true
							mut tmp := []string{}
							for p in parts {
								n := p.trim_space().int()
								if n < 1 || n > q.options.len {
									ok_all = false
									break
								}
								tmp << q.options[n - 1].label
								if !q.multiple && tmp.len > 1 {
									ok_all = false
									break
								}
							}
							if ok_all {
								ans = tmp.clone()
								parsed = true
							}
						}
						if !parsed {
							ans = [line]
						}
					}
					answers << ans
				}
				replych <- json2.encode(answers)
			}
			'turn_done' {
				if json_mode {
					println(json2.encode(RunResult{
						model:  cfg.model
						agent:  cfg.agent
						output: full
						tools:  calls
					}))
				} else {
					println('')
				}
				break
			}
			'turn_error' {
				if json_mode {
					eprintln(json2.encode(RunResult{
						model:  cfg.model
						agent:  cfg.agent
						output: full
						tools:  calls
					}))
				}
				eprintln('\nerror: ${ev.text}')
				reg.stop_all()
				exit(exit_turn_error)
			}
			else {}
		}
	}
	reg.stop_all()
}
