module tui

import agent
import config
import os

fn with_ciso_dir(f fn (string)) {
	dir := os.join_path(os.vtmp_dir(), 'vcode_complete_test')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic('mkdir: ${err}') }
	old := os.getwd()
	os.chdir(dir) or { panic('chdir: ${err}') }
	os.setenv('VCODE_SESSIONS_DIR', os.join_path(dir, 'sessions'), true)
	os.setenv('VCODE_NO_PERSIST', '', true)
	os.setenv('VCODE_SESSIONS_FORCE_PERSIST', '1', true)
	f(dir)
	os.setenv('VCODE_SESSIONS_FORCE_PERSIST', '', true)
	os.setenv('VCODE_SESSIONS_DIR', '', true)
	os.chdir(old) or {}
	os.rmdir_all(dir) or {}
}

fn mk_capp() &App {
	mut app := &App{}
	app.sessions = [Session{ id: 's1', title: 'New Session', model: 'm', agent: 'build' }]
	app.active = 0
	app.next_sid = 2
	return app
}

fn test_completion_candidates_merges_custom_sorted() {
	custom := [
		agent.CustomCommand{ name: 'review', source: 'cwd', path: 'commands/review.md', content: 'x' },
		agent.CustomCommand{ name: 'zeta', source: 'global', path: 'g/zeta.md', content: 'x' },
		agent.CustomCommand{ name: 'help', source: 'cwd', path: 'commands/help.md', content: 'x' },
		agent.CustomCommand{ name: 'q', source: 'cwd', path: 'commands/q.md', content: 'x' },
	]
	cands := completion_candidates(custom)
	mut names := cands.map(it.name)
	// builtin/custom clash ('help') and alias-key clash ('q') stay builtin-only
	assert names.count(it == '/help') == 1
	assert '/q' !in names
	assert '/review' in names
	assert '/zeta' in names
	// merged list stays ascending for a stable popup
	for i in 1 .. names.len {
		assert names[i - 1] < names[i]
	}
	// custom rows carry their source as the description
	for c in cands {
		if c.name == '/review' {
			assert c.desc == 'custom (cwd)'
		}
		if c.name == '/zeta' {
			assert c.desc == 'custom (global)'
		}
	}
}

fn test_filter_completions_prefix_and_alias() {
	cands := completion_candidates([
		agent.CustomCommand{ name: 'review', source: 'cwd', path: 'p', content: 'x' },
	])
	// '/' alone lists everything
	assert filter_completions(cands, '/').len == cands.len
	// prefix narrows; exact hit is excluded (nothing left to complete)
	m := filter_completions(cands, '/m').map(cands[it].name)
	assert m == ['/mcp', '/model']
	assert filter_completions(cands, '/model') == []int{}
	// custom commands complete like builtins, interleaved in sort order
	r := filter_completions(cands, '/re').map(cands[it].name)
	assert r == ['/reload', '/resume', '/review']
	// alias '/q' matches its target without listing itself
	q := filter_completions(cands, '/q').map(cands[it].name)
	assert q == ['/exit']
	// guards: spaces and newlines never show the popup
	assert filter_completions(cands, '/m x') == []int{}
	assert filter_completions(cands, 'm') == []int{}
}

fn test_cmd_matches_and_accept_custom_on_disk() {
	with_ciso_dir(fn (_ string) {
		os.mkdir_all('commands') or { panic(err.msg()) }
		os.write_file('commands/greet.md', 'Say hi to {{args}}') or { panic(err.msg()) }
		mut app := mk_capp()
		app.input = '/gr'
		app.cursor = app.input.len
		ms := app.cmd_matches()
		names := ms.map(app.completion_list()[it].name)
		assert names == ['/greet']
		// keyboard/tab path: selection resolves to the custom command
		app.comp_sel = 0
		app.accept_completion(ms)
		assert app.input == '/greet'
		// full custom command still dispatches (popup is additive only)
		app.evch = chan agent.UiEvent{cap: 512}
		app.replych = chan string{cap: 8}
		app.input = '/greet bob'
		app.cursor = app.input.len
		app.submit()
		assert app.busy == true
		assert app.transcript[0].body == 'Say hi to bob'
	})
}

fn test_model_candidates_legacy_matches_old_picker() {
	// model outside known_models: pinned first, fallbacks appended
	cfg := config.Config{ model: 'my-model' }
	items := model_candidates(cfg)
	assert items[0] == 'my-model'
	for m in known_models {
		assert m in items
	}
	assert items.len == 1 + known_models.len
	// model inside known_models: same set, current stays first (old dedup)
	cfg2 := config.Config{ model: 'gpt-4o-mini' }
	items2 := model_candidates(cfg2)
	assert items2[0] == 'gpt-4o-mini'
	assert items2.len == known_models.len
}

fn test_model_candidates_lists_providers() {
	cfg := config.Config{
		model:     'm1'
		provider:  'p1'
		providers: [
			config.Provider{ name: 'p1', base_url: 'https://p1.test', model: 'm1' },
			config.Provider{ name: 'p2', base_url: 'https://p2.test', model: 'm2' },
			config.Provider{ name: 'p3', base_url: 'https://p3.test' },
		]
	}
	items := model_candidates(cfg)
	// current selection first, then every provider as `provider:model`
	assert items[0] == 'p1:m1'
	assert 'p2:m2' in items
	// empty provider model falls back to the current model
	assert 'p3:m1' in items
	// legacy fallbacks still offered (bare model = current endpoint)
	assert 'gpt-4o-mini' in items
	// unknown-name provider entries never surface
	mut cfg2 := cfg
	cfg2.providers << config.Provider{ name: '', model: 'ghost' }
	assert ':ghost' !in model_candidates(cfg2)
}

fn test_model_picker_switches_provider() {
	with_ciso_dir(fn (_ string) {
		mut app := mk_capp()
		app.cfg = config.Config{
			model:     'm1'
			provider:  'p1'
			providers: [
				config.Provider{
					name:     'p1'
					base_url: 'https://p1.test/v1'
					model:    'm1'
				},
				config.Provider{
					name:     'p2'
					base_url: 'https://p2.test/v1'
					model:    'm2'
				},
			]
		}
		app.run_command('/model')
		assert app.has_modal == true
		assert app.modal.tag == 'model'
		assert app.model_items[0] == 'p1:m1'
		idx := app.model_items.index('p2:m2')
		assert idx >= 0
		app.modal.sel = idx
		app.apply_modal()
		assert app.has_modal == false
		assert app.cfg.provider == 'p2'
		assert app.cfg.model == 'm2'
		assert app.ag.client.base_url == 'https://p2.test/v1'
		assert app.ag.client.model == 'm2'
		assert app.status == 'model: p2:m2'
	})
}
