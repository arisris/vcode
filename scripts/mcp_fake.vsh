#!/usr/bin/env -S v run

// Fake MCP server for vcode offline tests (no network needed).
//
// stdio mode (default): speaks JSON-RPC 2.0 over stdin/stdout, one message
// per line: initialize / notifications/* / tools/list / tools/call.
// remote mode: `v run scripts/mcp_fake.vsh --remote PORT` serves the same methods
// as plain JSON-RPC over HTTP POST /mcp (Streamable-HTTP-compatible subset).
import json2
import net.http
import os

const fake_tools = '[{"name":"echo_text","description":"Echo back text (fake MCP server).","inputSchema":{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}}]'

fn rpc_ok(id string, result string) string {
	return '{"jsonrpc":"2.0","id":${id},"result":${result}}\n'
}

fn rpc_err(id string, msg string) string {
	return '{"jsonrpc":"2.0","id":${id},"error":{"code":-32602,"message":${json2.encode(msg)}}}\n'
}

// dispatch handles one tools/* or lifecycle method; empty means no reply
// (notifications).
fn dispatch(method string, id string, raw map[string]json2.Any) string {
	match method {
		'initialize' {
			return rpc_ok(id, '{"protocolVersion":"2024-11-05","capabilities":{},"serverInfo":{"name":"mcp-fake","version":"0.1.0"}}')
		}
		'tools/list' {
			return rpc_ok(id, '{"tools":${fake_tools}}')
		}
		'tools/call' {
			params := if p := raw['params'] {
				match p {
					map[string]json2.Any { p }
					else { map[string]json2.Any{} }
				}
			} else {
				map[string]json2.Any{}
			}
			name := if n := params['name'] { n.str() } else { '' }
			if name != 'echo_text' {
				return rpc_err(id, 'unknown tool: ${name}')
			}
			text := if a := params['arguments'] {
				match a {
					map[string]json2.Any {
						if t := a['text'] { t.str() } else { '' }
					}
					else { '' }
				}
			} else {
				''
			}
			return rpc_ok(id, '{"content":[{"type":"text","text":"fake-echo: ${text}"}],"isError":false}')
		}
		'ping' {
			return rpc_ok(id, '{}')
		}
		else {
			if id == '' {
				return ''
			}
			return rpc_err(id, 'unknown method: ${method}')
		}
	}
}

fn raw_id(raw map[string]json2.Any) string {
	if v := raw['id'] {
		return v.str()
	}
	return ''
}

fn raw_method(raw map[string]json2.Any) string {
	if v := raw['method'] {
		return v.str()
	}
	return ''
}

fn run_stdio() {
	for {
		line := os.input_opt('') or { break }
		t := line.trim_space()
		if t == '' {
			continue
		}
		obj := json2.decode[json2.Any](t) or { continue }
		match obj {
			map[string]json2.Any {
				reply := dispatch(raw_method(obj), raw_id(obj), obj)
				if reply != '' {
					print(reply)
					os.flush()
				}
			}
			else {}
		}
	}
}

struct McpFakeHandler {}

fn (mut h McpFakeHandler) handle(req http.Request) http.Response {
	if req.method != .post {
		return http.Response{
			status_code: 405
			body:        'method not allowed'
		}
	}
	obj := json2.decode[json2.Any](req.data) or {
		return http.Response{
			status_code: 400
			body:        'bad json'
		}
	}
	match obj {
		map[string]json2.Any {
			reply := dispatch(raw_method(obj), raw_id(obj), obj)
			if reply == '' {
				return http.Response{
					status_code: 202
					body:        ''
				}
			}
			return http.Response{
				status_code: 200
				body:        reply
			}
		}
		else {
			return http.Response{
				status_code: 400
				body:        'bad rpc'
			}
		}
	}
}

fn run_remote(port int) {
	mut s := &http.Server{
		addr:                 '127.0.0.1:${port}'
		handler:              &McpFakeHandler{}
		show_startup_message: false
	}
	s.listen_and_serve()
}

if os.args.len > 1 && os.args[1] == '--remote' {
	port := if os.args.len > 2 { os.args[2].int() } else { 8475 }
	if port <= 0 || port > 65535 {
		eprintln('invalid port')
		exit(1)
	}
	run_remote(port)
} else {
	run_stdio()
}
