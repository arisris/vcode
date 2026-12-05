module tui

import json2
import tools

// --- interactive question tool UI (opencode parity) ---

// question_from_args validates the tool payload and seeds UI state.
// One question at a time; each shows options + a custom-answer row.
fn question_from_args(args_json string, call_id string, sid string) !QuestionState {
	qs := tools.parse_questions(args_json)!
	mut st := QuestionState{ call_id: call_id, sid: sid }
	for q in qs {
		st.headers << q.header
		st.asks << q.question
		st.multi << q.multiple
		mut lbs := []string{cap: q.options.len}
		mut dss := []string{cap: q.options.len}
		for o in q.options {
			lbs << o.label
			dss << o.description
		}
		st.labels << lbs
		st.descs << dss
		st.answers << []string{}
	}
	st.q_idx = 0
	st.opt_sel = 0
	st.picked = []bool{len: if st.labels.len > 0 { st.labels[0].len } else { 0 }}
	return st
}

// question_rows counts the selectable rows for the current question
// (options + the trailing custom-answer row).
fn (st &QuestionState) rows() int {
	if st.q_idx < 0 || st.q_idx >= st.labels.len {
		return 1
	}
	return st.labels[st.q_idx].len + 1
}

// question_is_custom reports whether the cursor sits on the custom row.
fn (st &QuestionState) is_custom() bool {
	if st.q_idx < 0 || st.q_idx >= st.labels.len {
		return true
	}
	return st.opt_sel >= st.labels[st.q_idx].len
}

// question_confirm confirms the current question and advances.
// Single-select: the highlighted option (or the custom buffer). Multi:
// every toggled option plus the custom buffer when non-empty.
fn (mut app App) question_confirm() {
	mut st := &app.question
	if st.q_idx < 0 || st.q_idx >= st.headers.len {
		return
	}
	labels := st.labels[st.q_idx]
	mut ans := []string{}
	if st.multi[st.q_idx] {
		for i, on in st.picked {
			if on && i < labels.len {
				ans << labels[i]
			}
		}
		if st.custom.trim_space() != '' {
			ans << st.custom.trim_space()
		}
		if ans.len == 0 && labels.len > 0 {
			// nothing toggled: fall back to the highlighted option
			if st.opt_sel < labels.len {
				ans << labels[st.opt_sel]
			} else if st.custom.trim_space() != '' {
				ans << st.custom.trim_space()
			}
		}
	} else {
		if st.is_custom() {
			if st.custom.trim_space() != '' {
				ans << st.custom.trim_space()
			} else {
				return
			}
		} else {
			ans << labels[st.opt_sel]
		}
	}
	if ans.len == 0 {
		return
	}
	st.answers[st.q_idx] = ans
	st.q_idx++
	st.custom = ''
	st.opt_sel = 0
	if st.q_idx < st.headers.len {
		st.picked = []bool{len: st.labels[st.q_idx].len}
		app.sync_live_to_active()
		return
	}
	// all answered: reply JSON [[..],[..]] and clear state
	out := json2.encode(st.answers)
	call_id := st.call_id
	app.has_question = false
	app.question = QuestionState{}
	app.sync_live_to_active()
	app.replych <- out
	app.status = 'answered question'
	_ = call_id
}

// question_cancel dismisses the whole question tool.
fn (mut app App) question_cancel() {
	app.has_question = false
	app.question = QuestionState{}
	app.sync_live_to_active()
	app.replych <- 'cancel'
	app.status = 'question dismissed'
}

// question_height reserves draw rows for the card (top + header +
// question rows + options + custom + hint + bottom).
fn (app &App) question_height() int {
	if !app.has_question {
		return 0
	}
	st := app.question
	if st.q_idx < 0 || st.q_idx >= st.headers.len {
		return 0
	}
	inner := if app.input_bw > 6 { app.input_bw - 4 } else { 8 }
	opts := st.labels[st.q_idx].len
	return wrap(st.asks[st.q_idx], inner).len + opts + 4
}
