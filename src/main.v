module main

import agent
import config
import mcp
import os
import tools
import tui

const version = '0.1.0'

fn usage() {
	println('vcode ${version} — fast coding agent in pure V\n' +
		'\n' +
		'usage:\n' +
		'  vcode                 interactive TUI\n' +
		'  vcode -p "prompt"     single-shot print mode\n' +
		'  vcode "do X"          same as -p\n' +
		'\n' +
		'options:\n' +
		'  -p, --prompt TEXT   run one prompt and exit\n' +
		'  --model NAME        override model\n' +
		'  --agent NAME        plan | build (default build)\n' +
		'  --api WIRE          chat | responses | auto\n' +
		'  --base-url URL      override base URL\n' +
		'  --max-steps N       cap agent steps\n' +
		'  --list-tools        print tool list and exit\n' +
		'  -h, --help          this help\n' +
		'  -V, --version       version\n' +
		'\n' +
		'config: ~/.config/vcode/vcode.json, env VCODE_API_KEY / OPENAI_API_KEY,\n' +
		'  VCODE_BASE_URL, VCODE_MODEL, VCODE_API\n' +
		'permissions (allow | ask | deny) live in vcode.json perms.* —\n' +
		'  safe tools (read/glob/grep/list) default allow, or run /perms in the TUI')
}

fn worker(ag agent.Agent, prompt string) {
	mut m := ag
	m.run_turn(prompt)
}

fn main() {
	mut cfg := config.load()
	mut prompt := ''
	mut print_mode := false
	args := os.args[1..]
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
				for t in tools.definitions() {
					println('${t.name}: ${t.description}')
				}
				mut reg := mcp.new_registry()
				reg.start_all(cfg)
				for t in reg.tool_snapshot() {
					println('${reg.display_of(t.name)}: ${t.description}')
				}
				reg.stop_all()
				return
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
					cfg.model = args[i]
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
		if cfg.api_key == '' {
			eprintln('missing API key: set VCODE_API_KEY or OPENAI_API_KEY (or add api_key to ~/.config/vcode/vcode.json)')
			exit(1)
		}
		tui.run(cfg) or {
			eprintln('tui: ${err.msg()}')
			exit(1)
		}
		return
	}
	if prompt == '' {
		eprintln('empty prompt')
		exit(1)
	}
	if cfg.api_key == '' {
		eprintln('missing API key: set VCODE_API_KEY or OPENAI_API_KEY')
		exit(1)
	}
	run_print(mut cfg, prompt)
}

fn run_print(mut cfg config.Config, prompt string) {
	evch := chan agent.UiEvent{cap: 512}
	replych := chan string{cap: 8}
	mut reg := mcp.new_registry()
	reg.start_all(cfg)
	mut ag := agent.new_agent_for(cfg, evch, replych, cfg.agent, '', 0)
	ag.bind_mcp(reg)
	spawn worker(ag, prompt)
	for {
		ev := <-evch
		match ev.kind {
			'text_delta' {
				print(ev.text)
				flush_stdout()
			}
			'tool_announce' {
				print('\n⏺ ${ev.tool}…')
				flush_stdout()
			}
			'tool_args' {
				println(' ${ev.text}')
			}
			'tool_result' {
				println('  └ ${ev.detail}: ${ev.text}')
			}
			'status' {}
			'approval_request' {
				println('\nAllow `${ev.tool}`? ${ev.detail}')
				ans := os.input('[y]es / [a]lways / [n]o: ').trim_space().to_lower()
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
			'turn_done' {
				println('')
				break
			}
			'turn_error' {
				eprintln('\nerror: ${ev.text}')
				exit(1)
			}
			else {}
		}
	}
	reg.stop_all()
}
