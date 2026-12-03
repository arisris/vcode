module mcp

import json2
import os
import time

// connect_local spawns a stdio MCP server and runs the
// initialize → notifications/initialized → tools/list handshake.
pub fn (mut h McpHandle) connect_local() {
	cmd := h.conf.command
	if cmd.len == 0 {
		h.ok = false
		h.err = 'local server needs command'
		return
	}
	mut env := os.environ()
	for k, v in h.conf.env {
		env[k] = v
	}
	mut p := os.new_process(cmd[0])
	if cmd.len > 1 {
		p.set_args(cmd[1..])
	}
	p.set_environment(env)
	p.set_redirect_stdio()
	p.run()
	if !p.is_alive() {
		h.ok = false
		h.err = 'failed to spawn `${cmd[0]}`'
		return
	}
	h.proc = p
	h.has_proc = true
	h.buf = ''
	h.next_id = 1
	timeout := if h.conf.timeout_s > 0 { h.conf.timeout_s } else { 30 }
	init_params := '{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"vcode","version":"0.1.0"}}'
	_ = h.rpc('initialize', init_params, timeout) or {
		h.fail('initialize: ${err.msg()}')
		return
	}
	h.notify('notifications/initialized', '{}')
	lres := h.rpc('tools/list', '{}', timeout) or {
		h.fail('tools/list: ${err.msg()}')
		return
	}
	h.store_tools(mcp_tools_of(lres))
	h.ok = true
	h.err = ''
}

// store_tools records discovered tools with wire/display names.
fn (mut h McpHandle) store_tools(raw []RawTool) {
	mut ts := []McpToolInfo{cap: raw.len}
	for t in raw {
		ts << McpToolInfo{
			server:      h.name
			name:        t.name
			display:     display_name(h.name, t.name)
			wire:        wire_name(h.name, t.name)
			description: t.description
			schema:      t.schema
		}
	}
	h.tools = ts
}

fn (mut h McpHandle) fail(msg string) {
	h.ok = false
	h.err = msg
	h.close_proc()
}

// close terminates the child process (if any) and marks the handle down.
pub fn (mut h McpHandle) close() {
	h.mu.lock()
	defer {
		h.mu.unlock()
	}
	h.ok = false
	h.close_proc()
}

// close_proc must be called with h.mu held (or on an unshared handle).
fn (mut h McpHandle) close_proc() {
	if h.has_proc && h.proc != unsafe { nil } {
		h.proc.signal_term()
		h.proc.close()
		h.has_proc = false
	}
}

// rpc sends one JSON-RPC request over stdio and waits for the matching id.
// Server notifications and other ids are skipped; stderr is drained.
fn (mut h McpHandle) rpc(method string, params string, timeout_s int) !json2.Any {
	if !h.has_proc || h.proc == unsafe { nil } {
		return error('server not running')
	}
	id := h.next_id
	h.next_id++
	h.proc.stdin_write(rpc_request(id, method, params))
	deadline := time.ticks() + u64(timeout_s) * 1000
	for {
		_ = h.proc.stderr_read()
		chunk := h.proc.stdout_read()
		if chunk != '' {
			h.buf += chunk
			for {
				idx := h.buf.index('\n') or { break }
				line := h.buf[..idx]
				h.buf = h.buf[idx + 1..]
				t := line.trim_space()
				if t == '' {
					continue
				}
				m := parse_rpc_line(t, id)
				if m.err_text != '' {
					return error(m.err_text)
				}
				if m.matched {
					return m.result
				}
			}
		}
		if time.ticks() >= deadline {
			return error('timeout waiting for ${method}')
		}
		if chunk == '' && !h.proc.is_alive() {
			rest := h.proc.stdout_read() + h.proc.stderr_read()
			if rest == '' {
				return error('server exited during ${method}')
			}
			h.buf += rest
			continue
		}
		time.sleep(10 * time.millisecond)
	}
	return error('unreachable')
}

// notify fires a JSON-RPC notification (no reply expected).
fn (mut h McpHandle) notify(method string, params string) {
	if !h.has_proc || h.proc == unsafe { nil } {
		return
	}
	h.proc.stdin_write(rpc_notification(method, params))
}

// call executes tools/call on a local server. Returns (text, is_error).
pub fn (mut h McpHandle) call(tool string, args_json string) (string, bool) {
	h.mu.lock()
	defer {
		h.mu.unlock()
	}
	if h.conf.transport == 'remote' {
		return h.remote_call(tool, args_json)
	}
	mut args := args_json.trim_space()
	if args == '' {
		args = '{}'
	}
	if !args.starts_with('{') {
		return 'mcp ${h.name}.${tool}: arguments must be a JSON object', true
	}
	params := '{"name":${json2.encode(tool)},"arguments":${args}}'
	timeout := if h.conf.timeout_s > 0 { h.conf.timeout_s } else { 30 }
	res := h.rpc('tools/call', params, timeout) or {
		return 'mcp ${h.display_of_self(tool)}: ${err.msg()}', true
	}
	text, is_err := mcp_call_text_of(res)
	capped := cap_mcp(text)
	if is_err {
		return 'error: ' + capped, true
	}
	return capped, false
}

// display_of_self builds the display name without touching the registry.
fn (h &McpHandle) display_of_self(tool string) string {
	return display_name(h.name, tool)
}
