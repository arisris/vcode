module llm

import json2

struct Box {
mut:
	items []string
}

fn test_chat_delta_parse() {
	mut tbox := &Box{}
	mut nbox := &Box{}
	tf := TextFn(fn [mut tbox] (s string) { tbox.items << s })
	gf := ToolFn(fn [mut nbox] (tc ToolCall) { nbox.items << tc.name })
	mut acc := Acc{
		on_text: tf
		on_tool: gf
	}
	// split mid-event to exercise the buffer
	ev_tool := 'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"read","arguments":"{\\"path\\":\\"x\\"}"}}]}}]}'
	acc.feed('data: {"choices":[{"delta":{"content":"hel')
	acc.feed('lo there"}}]}\n\n' + ev_tool[..60])
	acc.feed(ev_tool[60..] + '\n\ndata: [DONE]\n\n')
	assert acc.text == 'hello there'
	assert tbox.items == ['hello there']
	assert nbox.items == ['read']
	res := acc.result()!
	assert res.tool_calls.len == 1
	assert res.tool_calls[0].name == 'read'
	assert res.tool_calls[0].id == 'c1'
	assert res.tool_calls[0].arguments == '{"path":"x"}'
}

fn test_responses_delta_parse() {
	mut tbox := &Box{}
	tf := TextFn(fn [mut tbox] (s string) { tbox.items << s })
	mut acc := Acc{
		on_text: tf
		on_tool: fn (_ ToolCall) {}
		is_responses: true
	}
	acc.feed('data: {"type":"response.output_text.delta","delta":"Hi"}\n\n')
	acc.feed('data: {"type":"response.output_item.added","item":{"id":"it_1","type":"function_call","name":"bash","call_id":"c9"}}\n\n')
	acc.feed('data: {"type":"response.function_call_arguments.delta","item_id":"it_1","delta":"{\\"comm"}\n\n')
	acc.feed('data: {"type":"response.function_call_arguments.delta","item_id":"it_1","delta":"and\\":1}"}\n\n')
	acc.feed('data: {"type":"response.completed","response":{"output":[]}}\n\ndata: [DONE]\n\n')
	assert acc.text == 'Hi'
	res := acc.result()!
	assert res.tool_calls.len == 1
	assert res.tool_calls[0].name == 'bash'
	assert res.tool_calls[0].id == 'c9'
	assert res.tool_calls[0].arguments == '{"command":1}'
}

fn test_finalize_non_stream() {
	mut acc := Acc{
		on_text: fn (_ string) {}
		on_tool: fn (_ ToolCall) {}
	}
	acc.finalize_non_stream('{"choices":[{"message":{"content":"hey","tool_calls":[{"id":"k","function":{"name":"list","arguments":"{}"}}]}}]}')
	res := acc.result()!
	assert res.text == 'hey'
	assert res.tool_calls.len == 1
	assert res.tool_calls[0].name == 'list'

	mut racc := Acc{
		on_text: fn (_ string) {}
		on_tool: fn (_ ToolCall) {}
		is_responses: true
	}
	racc.finalize_non_stream('{"output":[{"type":"message","content":[{"text":"yo"}]},{"type":"function_call","call_id":"c2","name":"glob","arguments":"{\\"pattern\\":\\"*.v\\"}"}]}')
	rres := racc.result()!
	assert rres.text == 'yo'
	assert rres.tool_calls[0].name == 'glob'
}

fn test_request_encoding() {
	msgs := [
		Message{role: 'system', content: 'sys'},
		Message{role: 'user', content: 'hi'},
	]
	body := encode_chat_body('m', msgs, [
		ToolDef{name: 'read', description: 'r', parameters: '{"type":"object"}'},
	])
	assert body.contains('"stream":true')
	assert body.contains('"role":"system"')
	assert body.contains('"type":"function"')
	rbody := encode_responses_body('m', msgs, [
		ToolDef{name: 'read', description: 'r', parameters: '{"type":"object"}'},
	])
	assert rbody.contains('"input"')
	assert rbody.contains('"function_call_output"') == false
}

fn body_parses(body string) bool {
	_ = json2.decode[json2.Any](body) or { return false }
	return true
}

// A malformed tool-call arguments fragment in history (quirky provider,
// truncated stream, debug repr) must never poison the whole request body:
// encode falls back to {} and the body stays valid JSON.
fn test_malformed_args_never_break_body() {
	for bad in ['{"path":', "{'path': 'x'}", 'not json at all', '[1,2]', ''] {
		msgs := [
			Message{role: 'user', content: 'Halo'},
			Message{
				role: 'assistant'
				tool_calls: [ToolCall{id: '1', name: 'read', arguments: bad}]
			},
			Message{role: 'tool', content: 'x', tool_call_id: '1'},
		]
		assert body_parses(encode_chat_body('m', msgs, []))
		assert body_parses(encode_responses_body('m', msgs, []))
	}
	// valid object args pass through untouched
	msgs := [
		Message{
			role: 'assistant'
			tool_calls: [ToolCall{id: '1', name: 'read', arguments: '{"path":"x"}'}]
		},
	]
	assert encode_chat_body('m', msgs, []).contains('{"path":"x"}')
	// result() normalizes too, so stored history stays clean
	mut acc := Acc{
		on_text: fn (_ string) {}
		on_tool: fn (_ ToolCall) {}
	}
	acc.calls['k'] = &CallAcc{
		id:        '1'
		name:      'read'
		arguments: '{"path":'
	}
	acc.order << 'k'
	res := acc.result()!
	assert res.tool_calls[0].arguments == '{}'
}

// A broken tool schema degrades to an empty object schema, not a 400.
fn test_bad_schema_falls_back() {
	defs := [ToolDef{name: 'bogus', description: 'b', parameters: '{"type":'}]
	msgs := [Message{role: 'user', content: 'Halo'}]
	assert body_parses(encode_chat_body('m', msgs, defs))
	assert body_parses(encode_responses_body('m', msgs, defs))
}

// Tricky content (invalid UTF-8, control chars, emoji) must survive the
// body intact: esc() escapes, never emits raw bytes.
fn test_tricky_content_round_trips() {
	tricky := 'bad \xff byte, nul \x00, ctrl \x01, euro €, split \xe2\x82 tail'
	msgs := [Message{role: 'user', content: tricky}]
	body := encode_chat_body('m', msgs, [])
	dec := json2.decode[json2.Any](body) or { panic('body invalid: ${err.msg()}') }
	m := dec as map[string]json2.Any
	arr := m['messages'] or { panic('no messages') }
	items := arr as []json2.Any
	first := (items[0] as map[string]json2.Any)['content'] or { panic('no content') }
	assert first.str() == tricky
}
