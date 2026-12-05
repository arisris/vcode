module tui

import agent
import json2
import term.ui

fn test_question_single_select_flow() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	args := '{"questions":[{"header":"Scope","question":"A or B?","options":[{"label":"A","description":"first"},{"label":"B","description":"second"}]}]}'
	app.apply(agent.UiEvent{ kind: 'question_request', tool: 'question', text: args, call_id: 'q1' })
	assert app.has_question
	assert app.question.headers == ['Scope']
	// select second option, confirm
	app.question.opt_sel = 1
	spawn fn (mut app &App) {
		reply := <-app.replych
		answers := json2.decode[[][]string](reply)!
		assert answers == [['B']]
	}(mut app)
	app.question_confirm()
	assert !app.has_question
}

fn test_question_multi_toggle_and_custom() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	args := '{"questions":[{"header":"H","question":"Q?","multiple":true,"options":[{"label":"A","description":"a"},{"label":"B","description":"b"}]}]}'
	app.apply(agent.UiEvent{ kind: 'question_request', tool: 'question', text: args, call_id: 'q2' })
	assert app.has_question
	assert app.question.multi[0]
	app.question.picked[0] = true
	app.question.custom = 'C'
	spawn fn (mut app &App) {
		reply := <-app.replych
		answers := json2.decode[[][]string](reply)!
		assert answers == [['A', 'C']]
	}(mut app)
	app.question_confirm()
	assert !app.has_question
}

fn test_question_cancel_replies_cancel() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	args := '{"questions":[{"header":"H","question":"Q?","options":[{"label":"A","description":""}]}]}'
	app.apply(agent.UiEvent{ kind: 'question_request', tool: 'question', text: args, call_id: 'q3' })
	assert app.has_question
	spawn fn (mut app &App) {
		reply := <-app.replych
		assert reply == 'cancel'
	}(mut app)
	app.question_cancel()
	assert !app.has_question
}

// Regression: space on the custom row must type a space, not submit.
// Before the fix a multi-word custom answer was cut at the first space.
fn test_question_space_types_in_custom() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	args := '{"questions":[{"header":"H","question":"Q?","options":[{"label":"A","description":""}]}]}'
	app.apply(agent.UiEvent{ kind: 'question_request', tool: 'question', text: args, call_id: 'q4' })
	app.question.opt_sel = app.question.rows() - 1
	on_event(&ui.Event{ typ: .key_down, code: .null, utf8: 'a' }, app)
	on_event(&ui.Event{ typ: .key_down, code: .space }, app)
	on_event(&ui.Event{ typ: .key_down, code: .null, utf8: 'b' }, app)
	assert app.has_question
	assert app.question.custom == 'a b'
}

// End-to-end keypress flow: typing "hi you" as custom must reach the
// model verbatim (single) and alongside toggles (multi).
fn test_question_custom_multiword_reaches_model() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	args := '{"questions":[{"header":"H","question":"Q?","options":[{"label":"A","description":""}]}]}'
	app.apply(agent.UiEvent{ kind: 'question_request', tool: 'question', text: args, call_id: 'q5' })
	on_event(&ui.Event{ typ: .key_down, code: .null, utf8: 'hi' }, app)
	on_event(&ui.Event{ typ: .key_down, code: .space }, app)
	on_event(&ui.Event{ typ: .key_down, code: .null, utf8: 'you' }, app)
	spawn fn (mut app &App) {
		reply := <-app.replych
		answers := json2.decode[[][]string](reply)!
		assert answers == [['hi you']]
	}(mut app)
	on_event(&ui.Event{ typ: .key_down, code: .enter }, app)
	assert !app.has_question
}

fn test_question_multi_toggle_plus_custom_phrase() {
	mut app := &App{
		evch:    chan agent.UiEvent{cap: 8}
		replych: chan string{cap: 8}
	}
	args := '{"questions":[{"header":"H","question":"Q?","multiple":true,"options":[{"label":"A","description":"a"},{"label":"B","description":"b"}]}]}'
	app.apply(agent.UiEvent{ kind: 'question_request', tool: 'question', text: args, call_id: 'q6' })
	// toggle A via keyboard
	on_event(&ui.Event{ typ: .key_down, code: .space }, app)
	assert app.question.picked == [true, false]
	// jump to custom, type "c d"
	on_event(&ui.Event{ typ: .key_down, code: .down }, app)
	on_event(&ui.Event{ typ: .key_down, code: .down }, app)
	assert app.question.is_custom()
	on_event(&ui.Event{ typ: .key_down, code: .null, utf8: 'c' }, app)
	on_event(&ui.Event{ typ: .key_down, code: .space }, app)
	on_event(&ui.Event{ typ: .key_down, code: .null, utf8: 'd' }, app)
	spawn fn (mut app &App) {
		reply := <-app.replych
		answers := json2.decode[[][]string](reply)!
		assert answers == [['A', 'c d']]
	}(mut app)
	on_event(&ui.Event{ typ: .key_down, code: .enter }, app)
	assert !app.has_question
}
