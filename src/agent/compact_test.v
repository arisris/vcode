module agent

import llm

fn mk_hist(n int) []llm.Message {
	mut h := [llm.Message{ role: 'system', content: 'sys' }]
	for i in 0 .. n {
		h << llm.Message{ role: 'user', content: 'q${i}' }
		h << llm.Message{ role: 'assistant', content: 'a${i}' }
	}
	return h
}

fn test_compact_keeps_system_and_tail() {
	hist := mk_hist(8) // 1 + 16
	out := compact_messages(hist, '', 6)
	assert out.len == 1 + 1 + 6
	assert out[0].role == 'system' && out[0].content == 'sys'
	assert out[1].content.contains('10 older messages dropped')
	assert out.last().content == 'a7'
	dropped := dropped_for_compact(hist, 6)
	assert dropped.len == 10
}

fn test_compact_small_history_unchanged() {
	hist := mk_hist(2) // 1 + 4
	out := compact_messages(hist, '', 10)
	assert out.len == hist.len
	assert dropped_for_compact(hist, 10).len == 0
}

fn test_compact_uses_llm_summary_when_given() {
	hist := mk_hist(8)
	out := compact_messages(hist, 'did X, todo Y', 4)
	assert out.len == 1 + 1 + 4
	assert out[1].content == 'did X, todo Y'
}

fn test_compact_no_system_prompt() {
	mut hist := []llm.Message{}
	for i in 0 .. 6 {
		hist << llm.Message{ role: 'user', content: 'q${i}' }
	}
	out := compact_messages(hist, '', 2)
	assert out.len == 1 + 2
	assert out[0].content.contains('4 older')
}

fn test_build_compact_prompt_skips_tool_and_caps() {
	hist := [
		llm.Message{ role: 'user', content: 'hello' },
		llm.Message{ role: 'tool', content: 'big-output', tool_call_id: 'c1' },
		llm.Message{ role: 'assistant', content: 'x'.repeat(600) },
	]
	p := build_compact_prompt(hist)
	assert p.contains('[user] hello')
	assert !p.contains('big-output')
	assert p.contains('...')
}
