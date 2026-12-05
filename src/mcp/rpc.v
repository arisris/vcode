module mcp

import common
import json2

// RpcMsg is the parse outcome of one JSON-RPC message line: either the
// response for our id (matched + result), an error response (err_text),
// or something else (notification / other id → both empty).
pub struct RpcMsg {
pub:
	matched  bool
	result   json2.Any
	err_text string
}

// RpcRequest is the typed JSON-RPC 2.0 request wire shape.
pub struct RpcRequest {
pub:
	jsonrpc string @[json: 'jsonrpc']
	id      int
	method  string
	params  json2.Any
}

// RpcNotification is the typed JSON-RPC 2.0 notification wire shape.
pub struct RpcNotification {
pub:
	jsonrpc string @[json: 'jsonrpc']
	method  string
	params  json2.Any
}

// ToolCallParams is the typed `tools/call` params object.
pub struct ToolCallParams {
pub:
	name      string
	arguments json2.Any
}

// params_any_of decodes a raw params JSON string into json2.Any.
// Empty string decodes to '{}'; invalid JSON falls back to '{}'
// so callers never splice broken JSON onto the wire.
fn params_any_of(raw string) json2.Any {
	t := raw.trim_space()
	if t == '' {
		return json2.Any(map[string]json2.Any{})
	}
	return json2.decode[json2.Any](t) or { return json2.Any(map[string]json2.Any{}) }
}

// rpc_request_typed encodes a JSON-RPC 2.0 request with a numeric id.
pub fn rpc_request_typed(id int, method string, params json2.Any) string {
	return json2.encode(RpcRequest{
		jsonrpc: '2.0'
		id:      id
		method:  method
		params:  params
	}) + '\n'
}

// rpc_notification_typed encodes a JSON-RPC 2.0 notification.
pub fn rpc_notification_typed(method string, params json2.Any) string {
	return json2.encode(RpcNotification{
		jsonrpc: '2.0'
		method:  method
		params:  params
	}) + '\n'
}

// tool_call_params encodes a `tools/call` params object from typed args.
pub fn tool_call_params(tool string, args json2.Any) string {
	return json2.encode(ToolCallParams{
		name:      tool
		arguments: args
	})
}

// tool_call_params_of is the string-args compat wrapper over tool_call_params.
pub fn tool_call_params_of(tool string, args_raw string) string {
	return tool_call_params(tool, params_any_of(args_raw))
}

// rpc_request encodes a JSON-RPC 2.0 request with a numeric id.
// Compat wrapper: delegates to rpc_request_typed.
pub fn rpc_request(id int, method string, params string) string {
	return rpc_request_typed(id, method, params_any_of(params))
}

// rpc_notification encodes a JSON-RPC 2.0 notification (no id, no reply).
// Compat wrapper: delegates to rpc_notification_typed.
pub fn rpc_notification(method string, params string) string {
	return rpc_notification_typed(method, params_any_of(params))
}

// tolerant navigation: see common.any_map/get_str/id_matches

// parse_rpc_line parses a single JSON-RPC message. Lines for other ids or
// notifications come back unmatched with no error.
pub fn parse_rpc_line(line string, id int) RpcMsg {
	obj := json2.decode[json2.Any](line.trim_space()) or { return RpcMsg{} }
	m := common.any_map(obj)
	if m.len == 0 {
		return RpcMsg{}
	}
	if rid := m['id'] {
		if !common.id_matches(rid, id) {
			return RpcMsg{}
		}
	} else {
		return RpcMsg{}
	}
	if ev := m['error'] {
		em := common.any_map(ev)
		if em.len > 0 {
			msg := common.get_str(em, 'message')
			if msg == '' {
				return RpcMsg{ err_text: 'RPC error' }
			}
			return RpcMsg{ err_text: msg }
		}
	}
	if res := m['result'] {
		return RpcMsg{ matched: true, result: res }
	}
	return RpcMsg{ matched: true, result: json2.Any('null') }
}

// find_rpc_response locates the response for id in an HTTP body that is
// either a plain JSON-RPC response or an SSE stream of data: payloads.
pub fn find_rpc_response(body string, id int) RpcMsg {
	trimmed := body.trim_space()
	if trimmed.starts_with('{') {
		m := parse_rpc_line(trimmed, id)
		if m.matched || m.err_text != '' {
			return m
		}
	}
	mut last := RpcMsg{}
	for line in body.split_into_lines() {
		t := line.trim_space()
		if !t.starts_with('data:') {
			continue
		}
		payload := t[5..].trim_space()
		if payload == '' || payload == '[DONE]' {
			continue
		}
		m := parse_rpc_line(payload, id)
		if m.err_text != '' {
			return m
		}
		if m.matched {
			return m
		}
		last = m
	}
	return last
}

// RawTool is one entry of a tools/list result (schema = raw inputSchema).
pub struct RawTool {
pub:
	name        string
	description string
	schema      string
}

// mcp_tools_of parses a tools/list result into raw tool entries.
pub fn mcp_tools_of(res json2.Any) []RawTool {
	m := common.any_map(res)
	tv := m['tools'] or { return [] }
	mut out := []RawTool{}
	match tv {
		[]json2.Any {
			for item in tv {
				im := common.any_map(item)
				if im.len == 0 {
					continue
				}
				name := common.get_str(im, 'name')
				if name == '' {
					continue
				}
				mut schema := '{}'
				if sv := im['inputSchema'] {
					sm := common.any_map(sv)
					if sm.len > 0 {
						schema = json2.encode(sv)
					}
				}
				out << RawTool{
					name:        name
					description: common.get_str(im, 'description')
					schema:      schema
				}
			}
		}
		else {}
	}
	return out
}

// mcp_call_text_of extracts the text payload of a tools/call result.
// Returns (text, is_error).
pub fn mcp_call_text_of(res json2.Any) (string, bool) {
	m := common.any_map(res)
	mut is_err := false
	if e := m['isError'] {
		is_err = e.bool()
	}
	mut parts := []string{}
	if c := m['content'] {
		match c {
			[]json2.Any {
				for item in c {
					im := common.any_map(item)
					if im.len == 0 {
						continue
					}
					s := common.get_str(im, 'text')
					if s != '' {
						parts << s
					}
				}
			}
			else {}
		}
	}
	if parts.len == 0 {
		if s := m['text'] {
			t := s.str()
			if t != '' {
				return t, is_err
			}
		}
		return '(empty result)', is_err
	}
	return parts.join('\n'), is_err
}

// cap_mcp truncates long MCP outputs (same budget as builtin tools).
pub fn cap_mcp(s string) string {
	if s.len <= 12000 {
		return s
	}
	return s[..12000] + '\n... [truncated ${s.len - 12000} chars]'
}

pub fn short_mcp(s string) string {
	t := s.trim_space()
	if t.len > 200 {
		return t[..200]
	}
	return t
}
