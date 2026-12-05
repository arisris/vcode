module agent

import llm

// compact_keep_last is how many recent messages survive /compact; older
// turns collapse into one summary line (or an LLM summary when online).
pub const compact_keep_last = 10

// compact_threshold below this many messages /compact is a no-op.
pub const compact_threshold = 12

// compact_cut returns the index into rest (history minus the leading system
// prompt) where the kept tail starts. The naive len-keep cut can land inside
// a tool exchange: the tail would start with a `tool` message whose assistant
// (tool_calls) was dropped, which providers reject as an orphan tool output
// on the next turn. Walk the boundary back over tool messages so the tail
// always starts at a clean turn edge (keeping a bit more is always safe).
fn compact_cut(rest []llm.Message, keep int) int {
	mut cut := rest.len - keep
	for cut > 0 && cut < rest.len && rest[cut].role == 'tool' {
		cut--
	}
	if cut < 0 {
		cut = 0
	}
	return cut
}

// compaction_stub is the offline fallback summary: honest truncation,
// no model call needed.
pub fn compaction_stub(dropped int) string {
	if dropped <= 0 {
		return '[context compacted: no messages dropped]'
	}
	return '[context compacted: ${dropped} older messages dropped to save context; ' +
		'only recent turns are kept. Ask the user for anything missing.]'
}

// compact_messages shrinks hist to: the original system prompt (if any),
// one summary message, and the last keep_last non-system messages.
// Pure truncation, fully offline-safe and unit-tested.
pub fn compact_messages(hist []llm.Message, summary string, keep_last int) []llm.Message {
	keep := if keep_last <= 0 { compact_keep_last } else { keep_last }
	mut sys := []llm.Message{}
	mut rest := []llm.Message{}
	for m in hist {
		if m.role == 'system' && sys.len == 0 {
			sys << m
		} else {
			rest << m
		}
	}
	if rest.len <= keep {
		return hist.clone()
	}
	cut := compact_cut(rest, keep)
	if cut <= 0 {
		// the whole non-system history is one giant tool exchange;
		// dropping anything would orphan tool outputs, so keep all.
		return hist.clone()
	}
	dropped := cut
	tail := rest[cut..].clone()
	sum := if summary.trim_space() == '' { compaction_stub(dropped) } else { summary.trim_space() }
	mut out := sys.clone()
	out << llm.Message{ role: 'system', content: sum }
	out << tail
	return out
}

// build_compact_prompt renders the one-shot summarization request used by
// /compact when the network is up: the model condenses dropped turns.
pub fn build_compact_prompt(dropped []llm.Message) string {
	mut sb := 'Summarize the following conversation turns into a compact ' +
		'context note (decisions, file changes, open tasks). Be terse.\n'
	for m in dropped {
		if m.role == 'tool' {
			continue
		}
		mut head := m.content.trim_space()
		if head.len > 500 {
			head = head[..500] + '...'
		}
		if head != '' {
			sb += '\n[${m.role}] ${head}'
		}
	}
	return sb
}

// dropped_for_compact returns the messages compact_messages would drop
// (the middle of the history), for the LLM-summary path.
pub fn dropped_for_compact(hist []llm.Message, keep_last int) []llm.Message {
	keep := if keep_last <= 0 { compact_keep_last } else { keep_last }
	mut rest := []llm.Message{}
	mut seen_sys := false
	for m in hist {
		if m.role == 'system' && !seen_sys {
			seen_sys = true
			continue
		}
		rest << m
	}
	if rest.len <= keep {
		return []
	}
	cut := compact_cut(rest, keep)
	if cut <= 0 {
		return []
	}
	return rest[..cut].clone()
}
