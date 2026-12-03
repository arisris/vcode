module mcp

import json2
import net.http
import time

// connect_remote runs the MCP handshake over Streamable HTTP and lists tools.
pub fn (mut h McpHandle) connect_remote() {
	if h.conf.url == '' {
		h.ok = false
		h.err = 'remote server needs url'
		return
	}
	h.next_id = 1
	h.session = ''
	timeout := if h.conf.timeout_s > 0 { h.conf.timeout_s } else { 30 }
	init_params := '{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"vcode","version":"0.1.0"}}'
	_ = h.remote_rpc('initialize', init_params, timeout) or {
		h.ok = false
		h.err = 'initialize: ${err.msg()}'
		return
	}
	h.remote_notify('notifications/initialized', '{}')
	lres := h.remote_rpc('tools/list', '{}', timeout) or {
		h.ok = false
		h.err = 'tools/list: ${err.msg()}'
		return
	}
	h.store_tools(mcp_tools_of(lres))
	h.ok = true
	h.err = ''
}

// remote_rpc sends one JSON-RPC request via HTTP POST and extracts the
// matching response. Handles both plain-JSON and SSE-wrapped replies and
// remembers the Mcp-Session-Id header when the server assigns one.
fn (mut h McpHandle) remote_rpc(method string, params string, timeout_s int) !json2.Any {
	id := h.next_id
	h.next_id++
	body := '{"jsonrpc":"2.0","id":${id},"method":${json2.encode(method)},"params":${params}}'
	mut hdr := http.new_header()
	hdr.add(.content_type, 'application/json')
	hdr.add_custom('Accept', 'application/json, text/event-stream') or {}
	for k, v in h.conf.headers {
		hdr.add_custom(k, v) or {}
	}
	if h.session != '' {
		hdr.add_custom('Mcp-Session-Id', h.session) or {}
	}
	resp := http.fetch(
		url:           h.conf.url
		method:        .post
		header:        hdr
		data:          body
		read_timeout:  i64(timeout_s) * time.second
		write_timeout: 60 * time.second
	)!
	if resp.status_code < 200 || resp.status_code >= 300 {
		return error('HTTP ${resp.status_code}: ${short_mcp(resp.body)}')
	}
	if sid := resp.header.get_custom('Mcp-Session-Id', http.HeaderQueryConfig{}) {
		h.session = sid
	}
	m := find_rpc_response(resp.body, id)
	if m.err_text != '' {
		return error(m.err_text)
	}
	if m.matched {
		return m.result
	}
	return error('no result for ${method}')
}

// remote_notify fires a best-effort notification (servers answer 202/empty).
fn (mut h McpHandle) remote_notify(method string, params string) {
	id := h.next_id
	h.next_id++
	body := '{"jsonrpc":"2.0","method":${json2.encode(method)},"params":${params}}'
	_ = id
	mut hdr := http.new_header()
	hdr.add(.content_type, 'application/json')
	hdr.add_custom('Accept', 'application/json, text/event-stream') or {}
	for k, v in h.conf.headers {
		hdr.add_custom(k, v) or {}
	}
	if h.session != '' {
		hdr.add_custom('Mcp-Session-Id', h.session) or {}
	}
	resp := http.fetch(
		url:           h.conf.url
		method:        .post
		header:        hdr
		data:          body
		read_timeout:  15 * time.second
		write_timeout: 15 * time.second
	) or { return }
	if sid := resp.header.get_custom('Mcp-Session-Id', http.HeaderQueryConfig{}) {
		h.session = sid
	}
}

// remote_call executes tools/call on a remote server. h.mu is held.
fn (mut h McpHandle) remote_call(tool string, args_json string) (string, bool) {
	mut args := args_json.trim_space()
	if args == '' {
		args = '{}'
	}
	if !args.starts_with('{') {
		return 'mcp ${display_name(h.name, tool)}: arguments must be a JSON object', true
	}
	params := '{"name":${json2.encode(tool)},"arguments":${args}}'
	timeout := if h.conf.timeout_s > 0 { h.conf.timeout_s } else { 30 }
	res := h.remote_rpc('tools/call', params, timeout) or {
		return 'mcp ${display_name(h.name, tool)}: ${err.msg()}', true
	}
	text, is_err := mcp_call_text_of(res)
	capped := cap_mcp(text)
	if is_err {
		return 'error: ' + capped, true
	}
	return capped, false
}
