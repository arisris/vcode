module mcp

import json2

fn test_rpc_request_typed_shape() {
	req := rpc_request_typed(3, 'tools/list', json2.Any(map[string]json2.Any{}))
	assert req.contains('"id":3')
	assert req.contains('"method":"tools/list"')
	assert req.contains('"jsonrpc":"2.0"')
	assert req.ends_with('\n')
}

fn test_rpc_notification_typed_shape() {
	notif := rpc_notification_typed('notifications/initialized', json2.Any(map[string]json2.Any{}))
	assert !notif.contains('"id"')
	assert notif.contains('"method":"notifications/initialized"')
	assert notif.ends_with('\n')
}

fn test_rpc_compat_wrappers_delegate() {
	empty := json2.Any(map[string]json2.Any{})
	assert rpc_request(3, 'tools/list', '') == rpc_request_typed(3, 'tools/list', empty)
	assert rpc_notification('notifications/initialized', '') == rpc_notification_typed('notifications/initialized',
		empty)
	// invalid params JSON falls back to '{}' instead of splicing broken JSON
	bad := rpc_request(1, 'tools/call', 'not json')
	assert bad.contains('"params":{}')
	assert bad.ends_with('\n')
	badn := rpc_notification('m', '{oops')
	assert badn.contains('"params":{}')
}

fn test_rpc_typed_round_trip() {
	req := rpc_request_typed(3, 'tools/list', json2.Any(map[string]json2.Any{}))
	m := parse_rpc_line(req, 3)
	// a request line carries our id but no result: matched with null result
	assert m.matched == true
	assert m.err_text == ''
	notif := rpc_notification_typed('notifications/initialized', json2.Any(map[string]json2.Any{}))
	nm := parse_rpc_line(notif, 3)
	assert nm.matched == false
	assert nm.err_text == ''
}

fn test_rpc_typed_sse_still_passes() {
	j := find_rpc_response('{"jsonrpc":"2.0","id":2,"result":{"ok":true}}', 2)
	assert j.matched == true
	sse := 'event: message\ndata: {"jsonrpc":"2.0","id":5,"result":{"tools":[]}}\n\ndata: [DONE]\n\n'
	s := find_rpc_response(sse, 5)
	assert s.matched == true
	miss := find_rpc_response(sse, 6)
	assert miss.matched == false
}

fn test_tool_call_params_of_shape() {
	p := tool_call_params_of('echo_text', '{"text":"hi"}')
	assert p.contains('"name":"echo_text"')
	assert p.contains('"text":"hi"')
	// invalid args fall back to '{}'
	pbad := tool_call_params_of('echo_text', 'oops')
	assert pbad.contains('"arguments":{}')
}
