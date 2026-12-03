module tools

import net.http
import os
import time

// Live webfetch tests against scripts/webfetch_fake.vsh (deterministic
// loopback server, no public internet). They only run when the task provides
// VCODE_WEBFETCH_LIVE (any value); plain `v test` skips them so unit runs
// stay offline and fast. Optional VCODE_WEBFETCH_PORT overrides the base
// port (default 8476).
fn webfetch_fake_script() string {
	here := os.dir(@FILE)
	c1 := os.join_path(here, '../../scripts/webfetch_fake.vsh')
	if os.is_file(c1) {
		return c1
	}
	c2 := os.join_path(os.getwd(), 'scripts/webfetch_fake.vsh')
	if os.is_file(c2) {
		return c2
	}
	return ''
}

// webfetch_spawn starts the fake server on port in the background and waits
// (up to ~15s for the first `v run` compile) for /hello to answer.
// Returns base_url, pid; '', '' when the port never became ready.
fn webfetch_spawn(port int, script string) (string, string) {
	log := '/tmp/vcode_webfetch_${port}.log'
	r := os.exec(['/bin/sh', '-c',
		'v run ${sh_quote(script)} ${port} >${sh_quote(log)} 2>&1 & echo $!'])
	pid := r.output.trim_space().split_into_lines().last().trim_space()
	if pid == '' {
		return '', ''
	}
	base := 'http://127.0.0.1:${port}'
	for _ in 0 .. 150 {
		resp := http.fetch(
			url:          '${base}/hello'
			method:       .get
			read_timeout: 2 * time.second
		) or {
			time.sleep(100 * time.millisecond)
			continue
		}
		if resp.status_code == 200 && resp.body.contains('hello-webfetch') {
			return base, pid
		}
		time.sleep(100 * time.millisecond)
	}
	os.exec(['/bin/sh', '-c', 'kill ${pid} 2>/dev/null'])
	return '', ''
}

fn webfetch_live_base() (string, string) {
	script := webfetch_fake_script()
	if script == '' {
		return '', ''
	}
	base_port := os.getenv('VCODE_WEBFETCH_PORT').int()
	start := if base_port > 0 { base_port } else { 8476 }
	for p in start .. start + 10 {
		base, pid := webfetch_spawn(p, script)
		if base != '' {
			return base, pid
		}
	}
	return '', ''
}

fn test_live_webfetch_local() {
	if os.getenv('VCODE_WEBFETCH_LIVE') == '' {
		return
	}
	base, pid := webfetch_live_base()
	if base == '' {
		assert false, 'webfetch live server did not start (scripts/webfetch_fake.vsh)'
		return
	}
	defer {
		os.exec(['/bin/sh', '-c', 'kill ${pid} 2>/dev/null'])
	}
	// body content + status line
	r1 := execute('webfetch', '{"url":"${base}/hello"}')
	assert !r1.is_error
	assert r1.output.contains('HTTP 200')
	assert r1.output.contains('hello-webfetch ok')
	// per-call cap via max_chars truncates the big body
	r2 := execute('webfetch', '{"url":"${base}/big","max_chars":1000}')
	assert !r2.is_error
	assert r2.output.contains('BIG-START')
	assert !r2.output.contains('BIG-END')
	assert r2.output.contains('[truncated')
	// default cap still bounds a 30k body
	r3 := execute('webfetch', '{"url":"${base}/big"}')
	assert !r3.is_error
	assert r3.output.contains('[truncated')
	assert r3.output.len <= 15000
	// non-2xx is an error carrying the status
	r4 := execute('webfetch', '{"url":"${base}/missing"}')
	assert r4.is_error
	assert r4.output.contains('HTTP 404')
	// timeout: fast route passes with a short budget...
	r5 := execute('webfetch', '{"url":"${base}/hello","timeout_s":2}')
	assert !r5.is_error
	assert r5.output.contains('hello-webfetch ok')
	// ...while the slow route (server sleeps ~3s) exceeds timeout_s=1
	r6 := execute('webfetch', '{"url":"${base}/slow","timeout_s":1}')
	assert r6.is_error
	assert r6.output.contains('webfetch:')
}
