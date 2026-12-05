#!/usr/bin/env -S v run

// build.vsh — task runner for vcode (make-style, pure V, no other runtime).
//
//   v run scripts/build.vsh [task] [args]   or   ./scripts/build.vsh [task] [args] (chmod +x)
//
// tasks:
//   build          dev binary: ./bin/vcode (default; fake servers need no
//                  build — they run directly as scripts/*.vsh scripts)
//   prod           optimized + stripped binary (for release)
//   test           run all unit tests (tui, llm, tools, agent, config, mcp)
//   e2e [mode]     offline end-to-end: fake server + `vcode -p` (mode: chat|responses)
//   e2e-mcp        offline MCP end-to-end: local + remote fake servers + --list-tools
//   clean          remove ./bin
//   help           this message
import os
import time

const vbin = 'v'
const e2e_port = '8473'
const e2e_mcp_port = '8475'
const fake_server_vsh = 'scripts/fake_server.vsh'
const mcp_fake_vsh = 'scripts/mcp_fake.vsh'

// run executes cmd via /bin/sh -c (needed for pipes, redirects, `&`).
fn run(cmd string) string {
	println('+ ${cmd}')
	res := os.exec(['/bin/sh', '-c', cmd])
	if res.output != '' {
		println(res.output)
	}
	if res.exit_code != 0 {
		eprintln('task failed (exit ${res.exit_code}): ${cmd}')
		exit(res.exit_code)
	}
	return res.output
}

fn task_build() {
	run('mkdir -p bin')
	run('${vbin} -o bin/vcode ./src')
	// stale pre-vsh fake binaries (if any) only confuse: scripts/*.vsh run via
	// `v run` and never land in bin/
	os.exec(['/bin/sh', '-c', 'rm -f bin/fake_server bin/mcp_fake'])
}

fn task_prod() {
	run('mkdir -p bin')
	run('${vbin} -prod -o bin/vcode ./src')
	os.exec(['/bin/sh', '-c', 'rm -f bin/fake_server bin/mcp_fake'])
	has_strip := os.exec(['/bin/sh', '-c', 'command -v strip'])
	if has_strip.exit_code == 0 {
		run('strip bin/vcode')
	} else {
		println('(strip not found, skipping)')
	}
}

fn task_test() {
	run('${vbin} test src/common/ src/schema/ src/tui/ src/llm/ src/tools/ src/agent/ src/config/ src/mcp/')
}

fn wait_for_port(port string) bool {
	for _ in 0 .. 100 {
		probe := os.exec(['/bin/sh', '-c', 'curl -s -o /dev/null http://127.0.0.1:${port}/'])
		if probe.exit_code == 0 {
			return true
		}
		time.sleep(100 * time.millisecond)
	}
	return false
}

// start_bg runs cmd in the background, records its pid in pidfile, and
// returns immediately. Pidfiles avoid `pkill` (which can self-match and
// nuke the wrong process) — cleanup kills exactly what was started.
fn start_bg(cmd string, pidfile string) {
	os.exec(['/bin/sh', '-c', '${cmd} >/tmp/${pidfile}.log 2>&1 & echo $! > /tmp/${pidfile}.pid'])
}

fn kill_bg(pidfile string) {
	os.exec(['/bin/sh', '-c', 'kill $(cat /tmp/${pidfile}.pid 2>/dev/null) 2>/dev/null'])
}

fn task_e2e(mode string) {
	if mode != 'chat' && mode != 'responses' {
		eprintln('e2e mode must be chat or responses (got `${mode}`)')
		exit(1)
	}
	task_build()
	kill_bg('vcode_e2e')
	start_bg('${vbin} run ${fake_server_vsh} ${mode} ${e2e_port}', 'vcode_e2e')
	if !wait_for_port(e2e_port) {
		eprintln('fake server did not start; log:')
		eprintln(os.read_file('/tmp/vcode_e2e.log') or { '(no log)' })
		exit(1)
	}
	// pipe approvals: the fake flow triggers one tool call (one `y`)
	cmd := 'printf \'y\\n\' | VCODE_BASE_URL=http://127.0.0.1:${e2e_port} VCODE_API_KEY=fake ./bin/vcode -p "hi" --api ${mode} 2>&1'
	println('+ ${cmd}')
	res := os.exec(['/bin/sh', '-c', cmd])
	println(res.output)
	kill_bg('vcode_e2e')
	want := if mode == 'chat' { 'hello-fake' } else { 'fake-ok confirmed' }
	if res.exit_code != 0 || !res.output.contains(want) {
		eprintln('E2E FAILED (mode=${mode}): expected `${want}` in output')
		exit(1)
	}
	println('E2E PASSED (mode=${mode})')
}

// task_e2e_mcp verifies both MCP transports end to end: the fake server is
// started in stdio (local) and HTTP (remote) form, then `vcode --list-tools`
// runs with an isolated HOME whose vcode.json points at both. Both display
// names (fake-local.echo_text, fake-remote.echo_text) must be listed.
fn task_e2e_mcp() {
	task_build()
	kill_bg('vcode_mcp_remote')
	// local stdio transport spawns `v run <abs path>`; remote runs the same
	// script as a background HTTP server
	abs_vsh := os.join_path(os.getwd(), mcp_fake_vsh)
	start_bg('${vbin} run ${mcp_fake_vsh} --remote ${e2e_mcp_port}', 'vcode_mcp_remote')
	if !wait_for_port(e2e_mcp_port) {
		eprintln('mcp fake remote server did not start; log:')
		eprintln(os.read_file('/tmp/vcode_mcp_remote.log') or { '(no log)' })
		exit(1)
	}
	tmp := os.join_path(os.vtmp_dir(), 'vcode_mcp_e2e')
	os.exec(['/bin/sh', '-c', 'rm -rf ${tmp}'])
	os.mkdir_all(os.join_path(tmp, '.config/vcode')) or {
		eprintln('cannot create ${tmp}: ${err.msg()}')
		exit(1)
	}
	conf := '{"mcp":{"fake-local":{"transport":"local","command":["${vbin}","run","${abs_vsh}"],"enabled":true},"fake-remote":{"transport":"remote","url":"http://127.0.0.1:${e2e_mcp_port}/mcp","enabled":true}}}'
	os.write_file(os.join_path(tmp, '.config/vcode/vcode.json'), conf) or {
		eprintln('cannot write test config: ${err.msg()}')
		exit(1)
	}
	cmd := 'HOME=${tmp} ./bin/vcode --list-tools 2>&1'
	println('+ ${cmd}')
	res := os.exec(['/bin/sh', '-c', cmd])
	println(res.output)
	if res.exit_code != 0 || !res.output.contains('fake-local.echo_text')
		|| !res.output.contains('fake-remote.echo_text') {
		kill_bg('vcode_mcp_remote')
		eprintln('E2E-MCP FAILED: expected both fake tools in --list-tools output')
		exit(1)
	}
	// live tools/call round-trip through both transports
	live_cmd := 'VCODE_MCP_FAKE_BIN=${abs_vsh} VCODE_MCP_REMOTE_URL=http://127.0.0.1:${e2e_mcp_port}/mcp ${vbin} test src/mcp/ 2>&1'
	println('+ ${live_cmd}')
	live := os.exec(['/bin/sh', '-c', live_cmd])
	println(live.output)
	kill_bg('vcode_mcp_remote')
	if live.exit_code != 0 {
		eprintln('E2E-MCP FAILED: live tools/call round-trip failed')
		exit(1)
	}
	println('E2E-MCP PASSED (local + remote)')
}

fn task_clean() {
	os.exec(['/bin/sh', '-c', 'rm -rf bin'])
	println('cleaned')
}

fn usage() {
	println('usage: v run scripts/build.vsh [build|prod|test|e2e [chat|responses]|e2e-mcp|clean|help]')
}

task := if os.args.len > 1 { os.args[1] } else { 'build' }
match task {
	'build' {
		task_build()
	}
	'prod' {
		task_prod()
	}
	'test' {
		task_test()
	}
	'e2e' {
		mode := if os.args.len > 2 { os.args[2] } else { 'chat' }
		task_e2e(mode)
	}
	'e2e-mcp' {
		task_e2e_mcp()
	}
	'clean' {
		task_clean()
	}
	'help', '-h', '--help' {
		usage()
	}
	else {
		eprintln('unknown task `${task}`')
		usage()
		exit(1)
	}
}
