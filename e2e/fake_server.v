// Fake OpenAI-compatible server for vcode end-to-end tests (no network needed).
//
// Usage: fake_server [chat|responses] [port]
// Defaults: mode=chat, port=8471.
//
// Behavior mirrors the old e2e_fake_server.py: request 1 answers with a tool
// call (arguments split across two SSE chunks to exercise incremental parsing),
// request 2 asserts the tool result came back and answers with final text.
// Any later request gets a trivial "done" chunk.
module main

import net.http
import os
import sync

struct FakeHandler {
	mode string
mut:
	mu   sync.Mutex
	seen int
}

// --- canned SSE payloads (byte-identical in shape to the old python server) ---

const chat_tool_chunks = [
	'{"choices": [{"delta": {"content": "Checking the file now. "}}]}',
	'{"choices": [{"delta": {"tool_calls": [{"index": 0, "id": "call_1", "function": {"name": "read", "arguments": "{\\"path\\":"}}]}}]}',
	'{"choices": [{"delta": {"tool_calls": [{"index": 0, "function": {"arguments": "\\"FAKE_TARGET.txt\\"}"}}]}}]}',
]

const chat_final_chunks = [
	'{"choices": [{"delta": {"content": "The file says hello-fake."}}]}',
]

const chat_done_chunks = [
	'{"choices": [{"delta": {"content": "done"}}]}',
]

const responses_tool_chunks = [
	'{"type": "response.output_text.delta", "delta": "Checking. "}',
	'{"type": "response.output_item.added", "item": {"id": "it_1", "type": "function_call", "name": "bash", "call_id": "call_9"}}',
	'{"type": "response.function_call_arguments.delta", "item_id": "it_1", "delta": "{\\"command\\":"}',
	'{"type": "response.function_call_arguments.delta", "item_id": "it_1", "delta": "\\"echo fake-ok\\"}"}',
	'{"type": "response.completed", "response": {"output": []}}',
]

const responses_final_chunks = [
	'{"type": "response.output_text.delta", "delta": "fake-ok confirmed."}',
	'{"type": "response.completed", "response": {"output": []}}',
]

// sse wraps JSON chunks as an SSE stream terminated by [DONE].
fn sse(chunks []string) string {
	mut out := ''
	for c in chunks {
		out += 'data: ${c}\n\n'
	}
	return out + 'data: [DONE]\n\n'
}

fn sse_ok(payload string) http.Response {
	mut h := http.new_header()
	h.set(.content_type, 'text/event-stream')
	return http.Response{
		status_code: 200
		header:      h
		body:        payload
	}
}

fn bad_request(msg string) http.Response {
	return http.Response{
		status_code: 400
		body:        msg
	}
}

fn (mut fh FakeHandler) chat(n int, flat string) http.Response {
	if n == 1 {
		return sse_ok(sse(chat_tool_chunks))
	}
	if n == 2 {
		// the second turn must carry the tool result message
		if !flat.contains('"role":"tool"') {
			return bad_request('chat turn 2: no tool message in request')
		}
		return sse_ok(sse(chat_final_chunks))
	}
	return sse_ok(sse(chat_done_chunks))
}

fn (mut fh FakeHandler) responses(n int) http.Response {
	if n == 1 {
		return sse_ok(sse(responses_tool_chunks))
	}
	return sse_ok(sse(responses_final_chunks))
}

fn (mut fh FakeHandler) handle(req http.Request) http.Response {
	if req.method != .post {
		return http.Response{
			status_code: 405
			body:        'method not allowed'
		}
	}
	if !req.data.replace(' ', '').contains('"stream":true') {
		return bad_request('expected stream:true')
	}
	fh.mu.lock()
	fh.seen++
	n := fh.seen
	fh.mu.unlock()
	if fh.mode == 'responses' {
		return fh.responses(n)
	}
	return fh.chat(n, req.data.replace(' ', ''))
}

fn main() {
	mode := if os.args.len > 1 { os.args[1] } else { 'chat' }
	port := if os.args.len > 2 { os.args[2].int() } else { 8471 }
	if mode != 'chat' && mode != 'responses' {
		eprintln('usage: fake_server [chat|responses] [port]')
		exit(1)
	}
	if port <= 0 || port > 65535 {
		eprintln('invalid port: ${os.args[2]}')
		exit(1)
	}
	mut s := &http.Server{
		addr:                 '127.0.0.1:${port}'
		handler:              &FakeHandler{
			mode: mode
		}
		show_startup_message: false
	}
	s.listen_and_serve()
}
