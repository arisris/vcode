module mcp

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

// rpc_request encodes a JSON-RPC 2.0 request with a numeric id.
pub fn rpc_request(id int, method string, params string) string {
	p := if params == '' { '{}' } else { params }
	return '{"jsonrpc":"2.0","id":${id},"method":${json2.encode(method)},"params":${p}}\n'
}

// rpc_notification encodes a JSON-RPC 2.0 notification (no id, no reply).
pub fn rpc_notification(method string, params string) string {
	p := if params == '' { '{}' } else { params }
	return '{"jsonrpc":"2.0","method":${json2.encode(method)},"params":${p}}\n'
}

fn to_map(v json2.Any) map[string]json2.Any {
	match v {
		map[string]json2.Any {
			return v
		}
		else {
			return {}
		}
	}
}

fn get_str(m map[string]json2.Any, k string) string {
	v := m[k] or { return '' }
	return v.str()
}

// id_matches reports whether a decoded JSON-RPC id equals our numeric id.
// Decoders may surface the number as int/i64/f64 (or string).
fn id_matches(v json2.Any, id int) bool {
	match v {
		int {
			return v == id
		}
		i64 {
			return v == i64(id)
		}
		f64 {
			return int(v) == id
		}
		string {
			return v == id.str()
		}
		else {
			return false
		}
	}
}

// parse_rpc_line parses a single JSON-RPC message. Lines for other ids or
// notifications come back unmatched with no error.
pub fn parse_rpc_line(line string, id int) RpcMsg {
	obj := json2.decode[json2.Any](line.trim_space()) or { return RpcMsg{} }
	m := to_map(obj)
	if m.len == 0 {
		return RpcMsg{}
	}
	if rid := m['id'] {
		if !id_matches(rid, id) {
			return RpcMsg{}
		}
	} else {
		return RpcMsg{}
	}
	if ev := m['error'] {
		em := to_map(ev)
		if em.len > 0 {
			msg := get_str(em, 'message')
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
	m := to_map(res)
	tv := m['tools'] or { return [] }
	mut out := []RawTool{}
	match tv {
		[]json2.Any {
			for item in tv {
				im := to_map(item)
				if im.len == 0 {
					continue
				}
				name := get_str(im, 'name')
				if name == '' {
					continue
				}
				mut schema := '{}'
				if sv := im['inputSchema'] {
					sm := to_map(sv)
					if sm.len > 0 {
						schema = json2.encode(sv)
					}
				}
				out << RawTool{
					name:        name
					description: get_str(im, 'description')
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
	m := to_map(res)
	mut is_err := false
	if e := m['isError'] {
		is_err = e.bool()
	}
	mut parts := []string{}
	if c := m['content'] {
		match c {
			[]json2.Any {
				for item in c {
					im := to_map(item)
					if im.len == 0 {
						continue
					}
					s := get_str(im, 'text')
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
