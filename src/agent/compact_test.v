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

fn test_compact_never_orphans_tool_messages() {
	// tool exchange straddling the naive cut: assistant(tool_calls) + 2
	// tool outputs. The tail must start at the assistant, never mid-group.
	mut hist := [llm.Message{ role: 'system', content: 'sys' }]
	hist << llm.Message{ role: 'user', content: 'q0' }
	hist << llm.Message{
		role:       'assistant'
		content:    'run two greps'
		tool_calls: [
			llm.ToolCall{ id: 'g1', name: 'grep', arguments: '{"pattern":"a"}' },
			llm.ToolCall{ id: 'g2', name: 'grep', arguments: '{"pattern":"b"}' },
		]
	}
	hist << llm.Message{ role: 'tool', content: 'hit-a', tool_call_id: 'g1' }
	hist << llm.Message{ role: 'tool', content: 'hit-b', tool_call_id: 'g2' }
	hist << llm.Message{ role: 'user', content: 'q1' }
	hist << llm.Message{ role: 'assistant', content: 'a1' }
	// rest len = 6, keep = 4 → naive cut lands on the first tool message.
	out := compact_messages(hist, 'summary', 4)
	assert out[0].role == 'system' && out[0].content == 'sys'
	assert out[1].content == 'summary'
	tail := out[2..]
	assert tail.len == 5
	assert tail[0].role == 'assistant'
	assert tail[0].tool_calls.len == 2
	for m in tail {
		assert m.role != 'tool' || tail.index(m) > 0
	}
	// every tool output in the tail still has its assistant call in the tail
	mut ids := map[string]bool{}
	for m in tail {
		if m.role == 'assistant' {
			for tc in m.tool_calls {
				ids[tc.id] = true
			}
		}
	}
	for m in tail {
		if m.role == 'tool' {
			assert m.tool_call_id in ids
		}
	}
	// dropped side stays consistent with what compact_messages dropped
	dropped := dropped_for_compact(hist, 4)
	assert dropped.len == 1
	assert dropped[0].content == 'q0'
}
