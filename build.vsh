#!/usr/bin/env -S v run
// build.vsh — task runner for vcode (make-style, pure V, no other runtime).
//
//   v run build.vsh [task] [args]   or   ./build.vsh [task] [args] (chmod +x)
//
// tasks:
//   build          dev binaries: ./bin/vcode + ./bin/fake_server (default)
//   prod           optimized + stripped binaries (for release)
//   test           run all unit tests (tui, llm, tools)
//   e2e [mode]     offline end-to-end: fake server + `vcode -p` (mode: chat|responses)
//   clean          remove ./bin
//   help           this message
import os
import time

const vbin = 'v'
const e2e_port = '8473'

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
	run('${vbin} -o bin/fake_server ./e2e')
}

fn task_prod() {
	run('mkdir -p bin')
	run('${vbin} -prod -o bin/vcode ./src')
	run('${vbin} -prod -o bin/fake_server ./e2e')
	has_strip := os.exec(['/bin/sh', '-c', 'command -v strip'])
	if has_strip.exit_code == 0 {
		run('strip bin/vcode bin/fake_server')
	} else {
		println('(strip not found, skipping)')
	}
}

fn task_test() {
	run('${vbin} test src/tui/ src/llm/ src/tools/ src/agent/ src/config/')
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

fn task_e2e(mode string) {
	if mode != 'chat' && mode != 'responses' {
		eprintln('e2e mode must be chat or responses (got `${mode}`)')
		exit(1)
	}
	task_build()
	os.exec(['/bin/sh', '-c', 'pkill -x fake_server 2>/dev/null'])
	os.exec(['/bin/sh', '-c', './bin/fake_server ${mode} ${e2e_port} >/tmp/vcode_e2e.log 2>&1 &'])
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
	os.exec(['/bin/sh', '-c', 'pkill -x fake_server 2>/dev/null'])
	want := if mode == 'chat' { 'hello-fake' } else { 'fake-ok confirmed' }
	if res.exit_code != 0 || !res.output.contains(want) {
		eprintln('E2E FAILED (mode=${mode}): expected `${want}` in output')
		exit(1)
	}
	println('E2E PASSED (mode=${mode})')
}

fn task_clean() {
	os.exec(['/bin/sh', '-c', 'rm -rf bin'])
	println('cleaned')
}

fn usage() {
	println('usage: v run build.vsh [build|prod|test|e2e [chat|responses]|clean|help]')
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
