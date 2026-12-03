module mcp

import config
import os

// Live round-trip tests against scripts/mcp_fake.vsh. They only run when the
// e2e task provides VCODE_MCP_FAKE_BIN (path to the fake script — a `.vsh`
// path runs via `v run`, anything else spawns directly as a binary);
// plain `v test` skips them so unit runs stay offline and fast.
// The remote case expects the task's fake server on VCODE_MCP_REMOTE_URL.
fn live_bin() string {
	return os.getenv('VCODE_MCP_FAKE_BIN')
}

// live_cmd maps the env path to a spawn command: `.vsh` scripts run through
// `v run`, compiled binaries execute directly.
fn live_cmd(bin string) []string {
	if bin.ends_with('.vsh') {
		return ['v', 'run', bin]
	}
	return [bin]
}

fn live_url() string {
	return os.getenv('VCODE_MCP_REMOTE_URL')
}

fn test_live_local_call_round_trip() {
	bin := live_bin()
	if bin == '' || !os.is_file(bin) {
		return
	}
	cfg := config.Config{
		mcp: {
			'fake-local': config.McpConf{
				transport: 'local'
				command:   live_cmd(bin)
				enabled:   true
				timeout_s: 15
			}
		}
	}
	mut r := new_registry()
	r.start_all(cfg)
	assert r.is_mcp_tool('mcp_fake_local_echo_text') == true
	assert r.is_mcp_tool('fake-local.echo_text') == true
	out, is_err := r.call_tool('fake-local.echo_text', '{"text":"hello"}')
	assert is_err == false
	assert out.contains('fake-echo: hello')
	// wire form works too
	out2, is_err2 := r.call_tool('mcp_fake_local_echo_text', '{"text":"hi"}')
	assert is_err2 == false
	assert out2.contains('fake-echo: hi')
	r.stop_all()
}

fn test_live_remote_call_round_trip() {
	url := live_url()
	if url == '' || live_bin() == '' {
		return
	}
	cfg := config.Config{
		mcp: {
			'fake-remote': config.McpConf{
				transport: 'remote'
				url:       url
				enabled:   true
				timeout_s: 15
			}
		}
	}
	mut r := new_registry()
	r.start_all(cfg)
	assert r.is_mcp_tool('fake-remote.echo_text') == true
	out, is_err := r.call_tool('fake-remote.echo_text', '{"text":"over-http"}')
	assert is_err == false
	assert out.contains('fake-echo: over-http')
	r.stop_all()
}
