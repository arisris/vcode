module llm

import common
import json2
import net.http
import os
import time

// Message is one turn of conversation history (chat-completions shape;
// converted to responses-API items when that wire is used).
pub struct Message {
pub mut:
	role         string // 'system' | 'user' | 'assistant' | 'tool'
	content      string
	tool_calls   []ToolCall // assistant messages only
	tool_call_id string     // tool messages only
}

pub struct ToolCall {
pub mut:
	id        string
	name      string
	arguments string // JSON object string
}

pub struct ToolDef {
pub:
	name        string
	description string
	parameters  string // raw JSON schema object string
}

// TurnResult is the accumulated outcome of one streamed model turn.
pub struct TurnResult {
pub mut:
	text       string
	tool_calls []ToolCall
}

pub type TextFn = fn (string)
pub type ToolFn = fn (ToolCall)

pub struct Client {
pub mut:
	base_url string
	api_key  string
	model    string
	// 'chat' | 'responses' | 'auto'
	api string
}

// json_raw_or returns raw when it parses as JSON (optionally requiring a
// top-level object), else fallback. Request bodies embed tool arguments and
// schemas raw; a malformed fragment — quirky provider output, a `.str()`
// debug repr, truncated streaming args landing in history — must never
// poison the whole request (the server answers 400 "Invalid JSON body").
fn json_raw_or(raw string, fallback string, require_obj bool) string {
	t := raw.trim_space()
	if t == '' {
		return fallback
	}
	dec := json2.decode[json2.Any](t) or { return fallback }
	if require_obj {
		match dec {
			map[string]json2.Any {
				return t
			}
			else {
				return fallback
			}
		}
	}
	return t
}

// args_or_empty validates tool-call arguments (the API requires an object).
fn args_or_empty(args string) string {
	return json_raw_or(args, '{}', true)
}

// params_or_empty validates a tool schema (any JSON value goes).
fn params_or_empty(params string) string {
	return json_raw_or(params, '{"type":"object","properties":{}}', false)
}

// --- tolerant Any navigation: see common.any_map/any_arr/get_str ---

fn short_body(body string) string {
	t := body.trim_space()
	if t.len > 200 {
		return t[..200]
	}
	return t
}

// --- request encoding (typed structs + RawJson; no manual JSON strings) ---

// WireChatFunc is the `function` object inside a chat tool_call.
struct WireChatFunc {
	name      string
	arguments common.RawJson
}

// WireChatCall is one entry of `tool_calls` on the chat wire.
struct WireChatCall {
	id       string
	kind     string @[json: 'type']
	function WireChatFunc
}

// WireChatMsg is the chat wire shape of Message.
struct WireChatMsg {
	role         string
	content      string
	tool_calls   []WireChatCall @[json: 'tool_calls'; omitempty]
	tool_call_id string         @[json: 'tool_call_id'; omitempty]
}

// WireChatToolFunc holds name/description/schema for a chat tool.
struct WireChatToolFunc {
	name        string
	description string
	parameters  common.RawJson
}

// WireChatTool is one entry of `tools` on the chat wire.
struct WireChatTool {
	kind     string @[json: 'type']
	function WireChatToolFunc
}

// ChatRequest is the full `/chat/completions` request body.
struct ChatRequest {
	model    string
	stream   bool
	messages []WireChatMsg
	tools    []WireChatTool
}

// WireRespTool is one entry of `tools` on the responses wire.
struct WireRespTool {
	kind        string @[json: 'type']
	name        string
	description string
	parameters  common.RawJson
}

// WireRespFuncCall is a `function_call` input item.
struct WireRespFuncCall {
	kind      string @[json: 'type']
	call_id   string @[json: 'call_id']
	name      string
	arguments common.RawJson
}

// WireRespFuncOutput is a `function_call_output` input item.
struct WireRespFuncOutput {
	kind    string @[json: 'type']
	call_id string @[json: 'call_id']
	output  string
}

// WireRespRole is a plain `{role,content}` input item.
struct WireRespRole {
	role    string
	content string
}

// ResponsesRequest is the full `/responses` request body.
struct ResponsesRequest {
	model  string
	stream bool
	input  []common.RawJson
	tools  []WireRespTool
}

// raw_args validates tool-call arguments (the API requires an object).
fn raw_args(args string) common.RawJson {
	return common.new_raw(common.raw_or(args, '{}'))
}

// raw_params validates a tool schema (any JSON value goes).
fn raw_params(params string) common.RawJson {
	return common.new_raw(common.raw_or(params, '{"type":"object","properties":{}}'))
}

fn wire_tool_call(tc ToolCall) WireChatCall {
	return WireChatCall{
		id:       tc.id
		kind:     'function'
		function: WireChatFunc{
			name:      tc.name
			arguments: raw_args(tc.arguments)
		}
	}
}

fn wire_message(m Message) WireChatMsg {
	mut tcs := []WireChatCall{cap: m.tool_calls.len}
	for tc in m.tool_calls {
		tcs << wire_tool_call(tc)
	}
	return WireChatMsg{
		role:         m.role
		content:      m.content
		tool_calls:   tcs
		tool_call_id: m.tool_call_id
	}
}

fn wire_chat_tool(t ToolDef) WireChatTool {
	return WireChatTool{
		kind:     'function'
		function: WireChatToolFunc{
			name:        t.name
			description: t.description
			parameters:  raw_params(t.parameters)
		}
	}
}

fn encode_chat_body(model string, messages []Message, tools []ToolDef) string {
	mut wm := []WireChatMsg{cap: messages.len}
	for m in messages {
		wm << wire_message(m)
	}
	mut wt := []WireChatTool{cap: tools.len}
	for t in tools {
		wt << wire_chat_tool(t)
	}
	return json2.encode(ChatRequest{
		model:    model
		stream:   true
		messages: wm
		tools:    wt
	})
}

// encode_responses_input renders one Message as 0..N input items (comma-joined).
fn encode_responses_input(m Message) string {
	if m.role == 'tool' {
		return json2.encode(WireRespFuncOutput{
			kind:    'function_call_output'
			call_id: m.tool_call_id
			output:  m.content
		})
	}
	if m.role == 'assistant' {
		if m.tool_calls.len > 0 {
			mut parts := []string{}
			if m.content != '' {
				parts << json2.encode(WireRespRole{
					role:    'assistant'
					content: m.content
				})
			}
			for tc in m.tool_calls {
				parts << json2.encode(WireRespFuncCall{
					kind:      'function_call'
					call_id:   tc.id
					name:      tc.name
					arguments: raw_args(tc.arguments)
				})
			}
			return parts.join(',')
		}
		return json2.encode(WireRespRole{
			role:    'assistant'
			content: m.content
		})
	}
	return json2.encode(WireRespRole{
		role:    m.role
		content: m.content
	})
}

fn encode_responses_body(model string, messages []Message, tools []ToolDef) string {
	mut wt := []WireRespTool{cap: tools.len}
	for t in tools {
		wt << WireRespTool{
			kind:        'function'
			name:        t.name
			description: t.description
			parameters:  raw_params(t.parameters)
		}
	}
	// Responses `input` is heterogeneous; encode each item then embed raw
	// so the 1→N assistant expansion stays intact without manual escaping.
	mut items := []common.RawJson{}
	for m in messages {
		if m.role == 'assistant' && m.tool_calls.len > 0 {
			if m.content != '' {
				items << common.new_raw(json2.encode(WireRespRole{
					role:    'assistant'
					content: m.content
				}))
			}
			for tc in m.tool_calls {
				items << common.new_raw(json2.encode(WireRespFuncCall{
					kind:      'function_call'
					call_id:   tc.id
					name:      tc.name
					arguments: raw_args(tc.arguments)
				}))
			}
			continue
		}
		if m.role == 'tool' {
			items << common.new_raw(json2.encode(WireRespFuncOutput{
				kind:    'function_call_output'
				call_id: m.tool_call_id
				output:  m.content
			}))
			continue
		}
		items << common.new_raw(json2.encode(WireRespRole{
			role:    m.role
			content: m.content
		}))
	}
	return json2.encode(ResponsesRequest{
		model:  model
		stream: true
		input:  items
		tools:  wt
	})
}

// --- streaming accumulator ---

struct CallAcc {
mut:
	id        string
	name      string
	arguments string
	fired     bool // on_tool already emitted
}

struct Acc {
mut:
	buf          string
	text         string
	calls        map[string]&CallAcc
	order        []string
	on_text      ?TextFn
	on_tool      ?ToolFn
	is_responses bool
	done         bool
	err_msg      string
}

fn (mut a Acc) emit_text(s string) {
	if s == '' {
		return
	}
	a.text += s
	if f := a.on_text {
		f(s)
	}
}

fn (mut a Acc) call_for(key string) &CallAcc {
	c := a.calls[key] or {
		nc := &CallAcc{}
		a.calls[key] = nc
		a.order << key
		nc
	}
	return c
}

fn (mut a Acc) maybe_fire(key string) {
	mut c := a.calls[key] or { return }
	// Never announce with an empty id: the TUI matches rows by call_id, so
	// an empty-id announce creates an orphan `Reading file…` row that later
	// tool_args/tool_result (with the real id) can never match. Wait for the
	// id chunk; the per-chunk call sites re-invoke this once it arrives.
	if !c.fired && c.name != '' && c.id != '' {
		c.fired = true
		if f := a.on_tool {
			f(ToolCall{ id: c.id, name: c.name, arguments: '' })
		}
	}
}

fn (mut a Acc) add_full_call(id string, name string, args string) {
	if name == '' && args == '' {
		return
	}
	key := 'full-${a.order.len}'
	// Keep announce + result ids identical even when the provider omits the
	// wire id: an empty announce id is unmatchable in the TUI (see above).
	cid := if id != '' { id } else { key }
	a.calls[key] = &CallAcc{
		id:        cid
		name:      name
		arguments: args
	}
	a.order << key
	if f := a.on_tool {
		f(ToolCall{ id: cid, name: name, arguments: '' })
	}
}

fn (mut a Acc) handle_chat_data(obj map[string]json2.Any) {
	choices_v := obj['choices'] or { return }
	arr := common.any_arr(choices_v)
	if arr.len == 0 {
		return
	}
	first := common.any_map(arr[0])
	// non-streaming shape has 'message', streaming has 'delta'
	if msg_v := first['message'] {
		mm := common.any_map(msg_v)
		if mm.len > 0 {
			a.emit_text(common.get_str(mm, 'content'))
			if tcs_v := mm['tool_calls'] {
				for tc in common.any_arr(tcs_v) {
					tm := common.any_map(tc)
					if tm.len == 0 {
						continue
					}
					fnv := tm['function'] or { continue }
					fm := common.any_map(fnv)
					a.add_full_call(common.get_str(tm, 'id'), common.get_str(fm, 'name'), common.get_str(fm,
						'arguments'))
				}
			}
			return
		}
	}
	delta_v := first['delta'] or { return }
	dm := common.any_map(delta_v)
	if dm.len == 0 {
		return
	}
	a.emit_text(common.get_str(dm, 'content'))
	if tcs_v := dm['tool_calls'] {
		for tc in common.any_arr(tcs_v) {
			tm := common.any_map(tc)
			if tm.len == 0 {
				continue
			}
			idx := common.get_str(tm, 'index')
			key := 'chat-${idx}'
			mut c := a.call_for(key)
			if nid := tm['id'] {
				if c.id == '' {
					c.id = nid.str()
				}
			}
			if fnv := tm['function'] {
				fm := common.any_map(fnv)
				if n := fm['name'] {
					s := n.str()
					if s != '' && c.name == '' {
						c.name = s
					}
				}
				if argv := fm['arguments'] {
					c.arguments += argv.str()
				}
			}
			a.maybe_fire(key)
		}
	}
}

fn (mut a Acc) handle_responses_data(obj map[string]json2.Any) {
	typ := common.get_str(obj, 'type')
	match typ {
		'response.output_text.delta' {
			a.emit_text(common.get_str(obj, 'delta'))
		}
		'response.output_item.added' {
			if item := obj['item'] {
				im := common.any_map(item)
				if common.get_str(im, 'type') == 'function_call' {
					iid := common.get_str(im, 'id')
					if iid == '' {
						return
					}
					mut c := a.call_for('rsp-${iid}')
					c.id = common.get_str(im, 'call_id')
					if c.id == '' {
						c.id = iid
					}
					c.name = common.get_str(im, 'name')
					a.maybe_fire('rsp-${iid}')
				}
			}
		}
		'response.function_call_arguments.delta' {
			iid := common.get_str(obj, 'item_id')
			if iid == '' {
				return
			}
			mut c := a.call_for('rsp-${iid}')
			c.arguments += common.get_str(obj, 'delta')
			a.maybe_fire('rsp-${iid}')
		}
		'response.output_item.done' {
			if item := obj['item'] {
				im := common.any_map(item)
				if common.get_str(im, 'type') == 'function_call' {
					iid := common.get_str(im, 'id')
					key := if iid != '' { 'rsp-${iid}' } else { 'rsp-done-${a.order.len}' }
					mut c := a.call_for(key)
					if c.id == '' {
						c.id = common.get_str(im, 'call_id')
					}
					if c.name == '' {
						c.name = common.get_str(im, 'name')
					}
					if full := im['arguments'] {
						s := full.str()
						if s != '' {
							c.arguments = s
						}
					}
					a.maybe_fire(key)
				} else if common.get_str(im, 'type') == 'message' {
					if content := im['content'] {
						for part in common.any_arr(content) {
							a.emit_text(common.get_str(common.any_map(part), 'text'))
						}
					}
				}
			}
		}
		'response.completed' {
			if resp := obj['response'] {
				rm := common.any_map(resp)
				if out := rm['output'] {
					for item in common.any_arr(out) {
						im := common.any_map(item)
						if common.get_str(im, 'type') == 'function_call' {
							iid := common.get_str(im, 'id')
							key := if iid != '' { 'rsp-${iid}' } else { 'rsp-c-${a.order.len}' }
							mut c := a.call_for(key)
							if c.id == '' {
								c.id = common.get_str(im, 'call_id')
							}
							if c.name == '' {
								c.name = common.get_str(im, 'name')
							}
							if full := im['arguments'] {
								s := full.str()
								if s != '' {
									c.arguments = s
								}
							}
							a.maybe_fire(key)
						}
					}
				}
			}
			a.done = true
		}
		'response.failed', 'error' {
			a.err_msg = common.get_str(obj, 'message')
			if a.err_msg == '' {
				a.err_msg = common.get_str(obj, 'error')
			}
			if a.err_msg == '' {
				a.err_msg = 'model request failed (${typ})'
			}
			a.done = true
		}
		else {}
	}
}

fn (mut a Acc) feed(chunk_str string) {
	a.buf += chunk_str
	for {
		idx := a.buf.index('\n\n') or { break }
		event := a.buf[..idx]
		a.buf = a.buf[idx + 2..]
		mut data_lines := []string{}
		for line in event.split_into_lines() {
			if line.starts_with('data:') {
				data_lines << line[5..].trim_space()
			}
		}
		if data_lines.len == 0 {
			continue
		}
		payload := data_lines.join('\n')
		if payload == '[DONE]' {
			a.done = true
			continue
		}
		if payload == '' {
			continue
		}
		obj := json2.decode[json2.Any](payload) or { continue }
		om := common.any_map(obj)
		if om.len == 0 {
			continue
		}
		if a.is_responses {
			a.handle_responses_data(om)
		} else {
			a.handle_chat_data(om)
		}
		if a.err_msg != '' {
			break
		}
	}
}

// finalize_non_stream handles providers that ignore stream:true and return a
// complete JSON body.
fn (mut a Acc) finalize_non_stream(body string) {
	if a.text != '' || a.order.len > 0 || a.err_msg != '' {
		return
	}
	trimmed := body.trim_space()
	if trimmed == '' || !trimmed.starts_with('{') {
		return
	}
	obj := json2.decode[json2.Any](trimmed) or { return }
	om := common.any_map(obj)
	if om.len == 0 {
		return
	}
	if a.is_responses {
		if out := om['output'] {
			for item in common.any_arr(out) {
				im := common.any_map(item)
				match common.get_str(im, 'type') {
					'message' {
						if content := im['content'] {
							for part in common.any_arr(content) {
								a.emit_text(common.get_str(common.any_map(part), 'text'))
							}
						}
					}
					'function_call' {
						a.add_full_call(common.get_str(im, 'call_id'), common.get_str(im, 'name'), common.get_str(im,
							'arguments'))
					}
					else {}
				}
			}
		}
	} else {
		a.handle_chat_data(om)
	}
}

fn (mut a Acc) result() !TurnResult {
	if a.err_msg != '' {
		return error(a.err_msg)
	}
	mut calls := []ToolCall{cap: a.order.len}
	for key in a.order {
		mut c := a.calls[key] or { continue }
		if c.name == '' && c.arguments == '' {
			continue
		}
		args := args_or_empty(c.arguments)
		// An id that never arrived (provider omitted it and maybe_fire
		// correctly withheld the announce) still needs a stable non-empty
		// id so tool_args/tool_result match each other in the TUI. The
		// accumulator key is unique per call, so reuse it as fallback.
		cid := if c.id != '' { c.id } else { key }
		calls << ToolCall{ id: cid, name: c.name, arguments: args }
	}
	return TurnResult{ text: a.text, tool_calls: calls }
}

// dump_req writes the outgoing request body to /tmp when VCODE_DUMP_REQ=1,
// for diagnosing provider 400s (which body exactly did the server reject).
// Headers are never logged, so the API key can't leak.
fn dump_req(url string, body string) {
	if os.getenv('VCODE_DUMP_REQ') != '1' {
		return
	}
	path := '/tmp/vcode_req_${time.now().unix_nano()}.json'
	os.write_file(path, '// POST ' + url + '\n' + body) or { return }
	eprintln('(request dumped to ' + path + ')')
}

fn do_stream(url string, api_key string, body string, timeout_s int, mut acc Acc) !http.Response {
	dump_req(url, body)
	mut h := http.new_header(
		key:   .content_type
		value: 'application/json'
	)
	if api_key != '' {
		h.add(.authorization, 'Bearer ' + api_key)
	}
	return http.fetch(
		url:              url
		method:           .post
		header:           h
		data:             body
		read_timeout:     i64(timeout_s) * time.second
		write_timeout:    i64(60) * time.second
		on_progress_body: fn [mut acc] (req &http.Request, chunk []u8, body_read_so_far u64, body_expected_size u64, status_code int) ! {
			if chunk.len > 0 {
				acc.feed(chunk.bytestr())
			}
		}
	)
}

// stream_turn sends messages+tools and streams the reply. Text deltas go to
// on_text as they arrive; tool calls are announced via on_tool (arguments may
// still be streaming) and returned complete in TurnResult.
pub fn (c Client) stream_turn(messages []Message, tools []ToolDef, on_text TextFn, on_tool ToolFn) !TurnResult {
	if c.api == 'responses' || c.api == 'auto' {
		body := encode_responses_body(c.model, messages, tools)
		mut acc := Acc{
			on_text:      on_text
			on_tool:      on_tool
			is_responses: true
		}
		resp := do_stream(c.base_url.trim_string_right('/') + '/responses', c.api_key,
			body, 600, mut acc) or {
			if c.api == 'auto' {
				return c.stream_chat(messages, tools, on_text, on_tool)
			}
			return err
		}
		if c.api == 'auto' && (resp.status_code == 404 || resp.status_code == 405) {
			return c.stream_chat(messages, tools, on_text, on_tool)
		}
		if resp.status_code < 200 || resp.status_code >= 300 {
			if c.api == 'auto' {
				return c.stream_chat(messages, tools, on_text, on_tool)
			}
			return error('responses API HTTP ${resp.status_code}: ${short_body(resp.body)}')
		}
		acc.finalize_non_stream(resp.body)
		return acc.result()
	}
	return c.stream_chat(messages, tools, on_text, on_tool)
}

fn (c Client) stream_chat(messages []Message, tools []ToolDef, on_text TextFn, on_tool ToolFn) !TurnResult {
	body := encode_chat_body(c.model, messages, tools)
	mut acc := Acc{
		on_text: on_text
		on_tool: on_tool
	}
	resp := do_stream(c.base_url.trim_string_right('/') + '/chat/completions', c.api_key,
		body, 600, mut acc)!
	if resp.status_code < 200 || resp.status_code >= 300 {
		return error('chat API HTTP ${resp.status_code}: ${short_body(resp.body)}')
	}
	acc.finalize_non_stream(resp.body)
	return acc.result()
}

// complete_once is a single non-streaming chat call returning the assistant
// text. Used for small background jobs (/compact summarization) where the
// streaming callbacks add nothing. Tool calls are ignored by design: pass
// no tools for pure-text jobs.
pub fn (c Client) complete_once(messages []Message, timeout_s int) !string {
	mut wm := []WireChatMsg{cap: messages.len}
	for m in messages {
		wm << wire_message(m)
	}
	body := json2.encode(ChatRequest{
		model:    c.model
		stream:   false
		messages: wm
		tools:    []WireChatTool{}
	})
	dump_req(c.base_url.trim_string_right('/') + '/chat/completions', body)
	mut h := http.new_header(
		key:   .content_type
		value: 'application/json'
	)
	if c.api_key != '' {
		h.add(.authorization, 'Bearer ' + c.api_key)
	}
	to := if timeout_s <= 0 { 60 } else { timeout_s }
	resp := http.fetch(
		url:           c.base_url.trim_string_right('/') + '/chat/completions'
		method:        .post
		header:        h
		data:          body
		read_timeout:  i64(to) * time.second
		write_timeout: i64(60) * time.second
	)!
	if resp.status_code < 200 || resp.status_code >= 300 {
		return error('chat API HTTP ${resp.status_code}: ${short_body(resp.body)}')
	}
	mut acc := Acc{
		on_text: fn (_ string) {}
		on_tool: fn (_ ToolCall) {}
	}
	acc.finalize_non_stream(resp.body)
	res := acc.result()!
	return res.text
}
