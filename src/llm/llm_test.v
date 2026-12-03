module llm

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
