module mcp

import config

fn test_sanitize_and_wire_names() {
	assert sanitize('v-mcp') == 'v_mcp'
	assert sanitize('a.b c!') == 'a_b_c_'
	assert wire_name('v-mcp', 'symbol_at') == 'mcp_v_mcp_symbol_at'
	assert display_name('v-mcp', 'symbol_at') == 'v-mcp.symbol_at'
	assert is_wire(wire_name('srv', 't'))
	// long names stay within the 64-char API limit
	long_s := 'averyveryverylongservernamethatexceedslimits'
	long_t := 'averyveryverylongtoolnamethatexceedslimits'
	assert wire_name(long_s, long_t).len <= 64
}

fn is_wire(s string) bool {
	return s.starts_with('mcp_')
}

fn test_rpc_request_shape() {
	req := rpc_request(3, 'tools/list', '')
	assert req.contains('"id":3')
	assert req.contains('"method":"tools/list"')
	assert req.ends_with('\n')
	notif := rpc_notification('notifications/initialized', '')
	assert !notif.contains('"id"')
	assert notif.contains('"method":"notifications/initialized"')
}

fn test_parse_rpc_line_match_and_error() {
	m := parse_rpc_line('{"jsonrpc":"2.0","id":7,"result":{"tools":[]}}', 7)
	assert m.matched == true
	assert m.err_text == ''
	other := parse_rpc_line('{"jsonrpc":"2.0","id":8,"result":{}}', 7)
	assert other.matched == false
	errm := parse_rpc_line('{"jsonrpc":"2.0","id":7,"error":{"code":-32601,"message":"nope"}}',
		7)
	assert errm.err_text == 'nope'
	assert errm.matched == false
	notif := parse_rpc_line('{"jsonrpc":"2.0","method":"ping"}', 7)
	assert notif.matched == false
	bad := parse_rpc_line('not json', 7)
	assert bad.matched == false
}

fn test_find_rpc_response_json_and_sse() {
	j := find_rpc_response('{"jsonrpc":"2.0","id":2,"result":{"ok":true}}', 2)
	assert j.matched == true
	sse := 'event: message\ndata: {"jsonrpc":"2.0","id":5,"result":{"tools":[]}}\n\ndata: [DONE]\n\n'
	s := find_rpc_response(sse, 5)
	assert s.matched == true
	miss := find_rpc_response(sse, 6)
	assert miss.matched == false
}

fn test_mcp_tools_of_and_call_text() {
	res := find_rpc_response('{"jsonrpc":"2.0","id":1,"result":{"tools":[{"name":"echo_text","description":"Echo back","inputSchema":{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}}]}}',
		1)
	assert res.matched == true
	ts := mcp_tools_of(res.result)
	assert ts.len == 1
	assert ts[0].name == 'echo_text'
	assert ts[0].schema.contains('"text"')
	c := find_rpc_response('{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"hi"}],"isError":false}}',
		1)
	assert c.matched == true
	text, is_err := mcp_call_text_of(c.result)
	assert text == 'hi'
	assert is_err == false
	c2 := find_rpc_response('{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"boom"}],"isError":true}}',
		1)
	text2, is_err2 := mcp_call_text_of(c2.result)
	assert text2 == 'boom'
	assert is_err2 == true
}

fn test_registry_empty() {
	mut r := new_registry()
	assert r.tool_snapshot().len == 0
	assert r.is_mcp_tool('mcp_x_y') == false
	assert r.server_names().len == 0
	// never zero rows: an empty registry shows a placeholder instead,
	// because modal up/down nav divides by lines.len
	assert r.status_lines() == ['(no MCP servers configured — add "mcp" to vcode.json)']
	w, ok := r.resolve('nope.nope')
	assert ok == false
	assert w == ''
}

fn test_registry_status_rows_for_bad_and_disabled() {
	cfg := config.Config{
		mcp: {
			'bad': config.McpConf{
				transport: 'local'
				command:   []
				enabled:   true
			}
			'off': config.McpConf{
				transport: 'local'
				command:   ['/bin/true']
				enabled:   false
			}
		}
	}
	mut r := new_registry()
	r.start_all(cfg)
	assert r.is_mcp_tool('mcp_bad_x') == false
	assert r.tool_snapshot().len == 0
	lines := r.status_lines()
	assert lines.len == 2
	// sorted: bad before off
	assert lines[0].starts_with('✖ bad')
	assert lines[1].starts_with('○ off')
	assert r.server_names() == ['bad', 'off']
	r.stop_all()
}
