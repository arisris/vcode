module llm

import json2
import net.http
import strings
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

fn esc(s string) string {
	return json2.encode(s)
}

// --- tolerant Any navigation (as_map/as_array coerce, so check presence first) ---

fn any_map(v json2.Any) map[string]json2.Any {
	match v {
		map[string]json2.Any {
			return v
		}
		else {
			return {}
		}
	}
}

fn any_arr(v json2.Any) []json2.Any {
	match v {
		[]json2.Any {
			return v
		}
		else {
			return []
		}
	}
}

fn get_str(m map[string]json2.Any, k string) string {
	v := m[k] or { return '' }
	return v.str()
}

fn short_body(body string) string {
	t := body.trim_space()
	if t.len > 200 {
		return t[..200]
	}
	return t
}

// --- request encoding (manual builders; parameters embedded raw) ---

fn encode_tool_call(tc ToolCall) string {
	args := if tc.arguments == '' { '{}' } else { tc.arguments }
	return '{"id":${esc(tc.id)},"type":"function","function":{"name":${esc(tc.name)},"arguments":${args}}}'
}

fn encode_message(m Message) string {
	return match m.role {
		'tool' {
			'{"role":"tool","tool_call_id":${esc(m.tool_call_id)},"content":${esc(m.content)}}'
		}
		'assistant' {
			if m.tool_calls.len > 0 {
				mut tcs := []string{cap: m.tool_calls.len}
				for tc in m.tool_calls {
					tcs << encode_tool_call(tc)
				}
				'{"role":"assistant","content":${esc(m.content)},"tool_calls":[${tcs.join(',')}]}'
			} else {
				'{"role":"assistant","content":${esc(m.content)}}'
			}
		}
		else {
			'{"role":${esc(m.role)},"content":${esc(m.content)}}'
		}
	}
}

fn encode_chat_tool(t ToolDef) string {
	params := if t.parameters == '' { '{"type":"object","properties":{}}' } else { t.parameters }
	return '{"type":"function","function":{"name":${esc(t.name)},"description":${esc(t.description)},"parameters":${params}}}'
}

fn encode_chat_body(model string, messages []Message, tools []ToolDef) string {
	mut sb := strings.new_builder(4096)
	sb.write_string('{"model":')
	sb.write_string(esc(model))
	sb.write_string(',"stream":true,"messages":[')
	for i, m in messages {
		if i > 0 {
			sb.write_string(',')
		}
		sb.write_string(encode_message(m))
	}
	sb.write_string('],"tools":[')
	for i, t in tools {
		if i > 0 {
			sb.write_string(',')
		}
		sb.write_string(encode_chat_tool(t))
	}
	sb.write_string(']}')
	return sb.str()
}

fn encode_responses_tool(t ToolDef) string {
	params := if t.parameters == '' { '{"type":"object","properties":{}}' } else { t.parameters }
	return '{"type":"function","name":${esc(t.name)},"description":${esc(t.description)},"parameters":${params}}'
}

fn encode_responses_input(m Message) string {
	if m.role == 'tool' {
		return '{"type":"function_call_output","call_id":${esc(m.tool_call_id)},"output":${esc(m.content)}}'
	}
	if m.role == 'assistant' {
		if m.tool_calls.len > 0 {
			mut parts := []string{}
			if m.content != '' {
				parts << '{"role":"assistant","content":${esc(m.content)}}'
			}
			for tc in m.tool_calls {
				args := if tc.arguments == '' { '{}' } else { tc.arguments }
				parts << '{"type":"function_call","call_id":${esc(tc.id)},"name":${esc(tc.name)},"arguments":${args}}'
			}
			return parts.join(',')
		}
		return '{"role":"assistant","content":${esc(m.content)}}'
	}
	return '{"role":${esc(m.role)},"content":${esc(m.content)}}'
}

fn encode_responses_body(model string, messages []Message, tools []ToolDef) string {
	mut sb := strings.new_builder(4096)
	sb.write_string('{"model":')
	sb.write_string(esc(model))
	sb.write_string(',"stream":true,"input":[')
	mut first := true
	for m in messages {
		if !first {
			sb.write_string(',')
		}
		sb.write_string(encode_responses_input(m))
		first = false
	}
	sb.write_string('],"tools":[')
	for i, t in tools {
		if i > 0 {
			sb.write_string(',')
		}
		sb.write_string(encode_responses_tool(t))
	}
	sb.write_string(']}')
	return sb.str()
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
	if !c.fired && c.name != '' {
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
	a.calls[key] = &CallAcc{
		id:        id
		name:      name
		arguments: args
	}
	a.order << key
	if f := a.on_tool {
		f(ToolCall{ id: id, name: name, arguments: '' })
	}
}

fn (mut a Acc) handle_chat_data(obj map[string]json2.Any) {
	choices_v := obj['choices'] or { return }
	arr := any_arr(choices_v)
	if arr.len == 0 {
		return
	}
	first := any_map(arr[0])
	// non-streaming shape has 'message', streaming has 'delta'
	if msg_v := first['message'] {
		mm := any_map(msg_v)
		if mm.len > 0 {
			a.emit_text(get_str(mm, 'content'))
			if tcs_v := mm['tool_calls'] {
				for tc in any_arr(tcs_v) {
					tm := any_map(tc)
					if tm.len == 0 {
						continue
					}
					fnv := tm['function'] or { continue }
					fm := any_map(fnv)
					a.add_full_call(get_str(tm, 'id'), get_str(fm, 'name'), get_str(fm,
						'arguments'))
				}
			}
			return
		}
	}
	delta_v := first['delta'] or { return }
	dm := any_map(delta_v)
	if dm.len == 0 {
		return
	}
	a.emit_text(get_str(dm, 'content'))
	if tcs_v := dm['tool_calls'] {
		for tc in any_arr(tcs_v) {
			tm := any_map(tc)
			if tm.len == 0 {
				continue
			}
			idx := get_str(tm, 'index')
			key := 'chat-${idx}'
			mut c := a.call_for(key)
			if nid := tm['id'] {
				if c.id == '' {
					c.id = nid.str()
				}
			}
			if fnv := tm['function'] {
				fm := any_map(fnv)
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
	typ := get_str(obj, 'type')
	match typ {
		'response.output_text.delta' {
			a.emit_text(get_str(obj, 'delta'))
		}
		'response.output_item.added' {
			if item := obj['item'] {
				im := any_map(item)
				if get_str(im, 'type') == 'function_call' {
					iid := get_str(im, 'id')
					if iid == '' {
						return
					}
					mut c := a.call_for('rsp-${iid}')
					c.id = get_str(im, 'call_id')
					if c.id == '' {
						c.id = iid
					}
					c.name = get_str(im, 'name')
					a.maybe_fire('rsp-${iid}')
				}
			}
		}
		'response.function_call_arguments.delta' {
			iid := get_str(obj, 'item_id')
			if iid == '' {
				return
			}
			mut c := a.call_for('rsp-${iid}')
			c.arguments += get_str(obj, 'delta')
			a.maybe_fire('rsp-${iid}')
		}
		'response.output_item.done' {
			if item := obj['item'] {
				im := any_map(item)
				if get_str(im, 'type') == 'function_call' {
					iid := get_str(im, 'id')
					key := if iid != '' { 'rsp-${iid}' } else { 'rsp-done-${a.order.len}' }
					mut c := a.call_for(key)
					if c.id == '' {
						c.id = get_str(im, 'call_id')
					}
					if c.name == '' {
						c.name = get_str(im, 'name')
					}
					if full := im['arguments'] {
						s := full.str()
						if s != '' {
							c.arguments = s
						}
					}
					a.maybe_fire(key)
				} else if get_str(im, 'type') == 'message' {
					if content := im['content'] {
						for part in any_arr(content) {
							a.emit_text(get_str(any_map(part), 'text'))
						}
					}
				}
			}
		}
		'response.completed' {
			if resp := obj['response'] {
				rm := any_map(resp)
				if out := rm['output'] {
					for item in any_arr(out) {
						im := any_map(item)
						if get_str(im, 'type') == 'function_call' {
							iid := get_str(im, 'id')
							key := if iid != '' { 'rsp-${iid}' } else { 'rsp-c-${a.order.len}' }
							mut c := a.call_for(key)
							if c.id == '' {
								c.id = get_str(im, 'call_id')
							}
							if c.name == '' {
								c.name = get_str(im, 'name')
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
			a.err_msg = get_str(obj, 'message')
			if a.err_msg == '' {
				a.err_msg = get_str(obj, 'error')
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
		om := any_map(obj)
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
	om := any_map(obj)
	if om.len == 0 {
		return
	}
	if a.is_responses {
		if out := om['output'] {
			for item in any_arr(out) {
				im := any_map(item)
				match get_str(im, 'type') {
					'message' {
						if content := im['content'] {
							for part in any_arr(content) {
								a.emit_text(get_str(any_map(part), 'text'))
							}
						}
					}
					'function_call' {
						a.add_full_call(get_str(im, 'call_id'), get_str(im, 'name'), get_str(im,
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
		args := if c.arguments == '' { '{}' } else { c.arguments }
		calls << ToolCall{ id: c.id, name: c.name, arguments: args }
	}
	return TurnResult{ text: a.text, tool_calls: calls }
}

fn do_stream(url string, api_key string, body string, timeout_s int, mut acc Acc) !http.Response {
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
	mut sb := strings.new_builder(4096)
	sb.write_string('{"model":')
	sb.write_string(esc(c.model))
	sb.write_string(',"stream":false,"messages":[')
	for i, m in messages {
		if i > 0 {
			sb.write_string(',')
		}
		sb.write_string(encode_message(m))
	}
	sb.write_string('],"tools":[]}')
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
		data:          sb.str()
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
