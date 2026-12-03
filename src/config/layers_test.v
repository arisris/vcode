module config

import json2
import os

// setup_layers isolates HOME and cwd in tmp, writes a global config and a
// project config, and returns (tmp, old_home, old_wd) for teardown.
fn setup_layers() (string, string, string) {
	tmp := os.join_path(os.vtmp_dir(), 'vcode_layers_test')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(os.join_path(tmp, '.config/vcode')) or { panic(err.msg()) }
	os.mkdir_all(os.join_path(tmp, 'proj/.vcode')) or { panic(err.msg()) }
	global := '{"model":"global-model","max_steps":11,"perms":{"write":"deny"}}'
	os.write_file(os.join_path(tmp, '.config/vcode/vcode.json'), global) or {
		panic(err.msg())
	}
	project := '{"model":"project-model","perms":{"bash":"deny"}}'
	os.write_file(os.join_path(tmp, 'proj/.vcode/vcode.json'), project) or {
		panic(err.msg())
	}
	old_home := os.getenv('HOME')
	old_wd := os.getwd()
	os.setenv('HOME', tmp, true)
	os.chdir(os.join_path(tmp, 'proj')) or { panic(err.msg()) }
	return tmp, old_home, old_wd
}

fn teardown_layers(tmp string, old_home string, old_wd string) {
	os.setenv('HOME', old_home, true)
	os.chdir(old_wd) or {}
	os.unsetenv('VCODE_MODEL')
	os.rmdir_all(tmp) or {}
}

fn test_project_beats_global() {
	tmp, old_home, old_wd := setup_layers()
	defer {
		teardown_layers(tmp, old_home, old_wd)
	}
	c := load_layered()
	// project overrides its own keys...
	assert c.model == 'project-model'
	assert c.perms.bash == 'deny'
	// ...but inherits the rest of the global layer
	assert c.max_steps == 11
	assert c.perms.write == 'deny'
	// untouched defaults survive both layers
	assert c.perms.read == 'allow'
}

fn test_env_beats_project_and_global() {
	tmp, old_home, old_wd := setup_layers()
	defer {
		teardown_layers(tmp, old_home, old_wd)
	}
	os.setenv('VCODE_MODEL', 'env-model', true)
	c := load_layered()
	assert c.model == 'env-model'
	assert c.max_steps == 11
}

fn test_project_path_prefers_dotdir() {
	tmp, old_home, old_wd := setup_layers()
	defer {
		teardown_layers(tmp, old_home, old_wd)
	}
	assert project_layer_path() == './.vcode/vcode.json'
	// without the dotdir form, the flat ./vcode.json is used
	os.rm('./.vcode/vcode.json') or {}
	assert project_layer_path() == ''
	os.write_file('./vcode.json', '{"model":"flat-model"}') or { panic(err.msg()) }
	assert project_layer_path() == './vcode.json'
	c := load_layered()
	assert c.model == 'flat-model'
}

fn test_reload_reports_sources() {
	tmp, old_home, old_wd := setup_layers()
	defer {
		teardown_layers(tmp, old_home, old_wd)
	}
	c, srcs := reload()
	assert c.model == 'project-model'
	assert srcs.len == 2
	assert srcs[1] == './.vcode/vcode.json'
}

fn test_broken_project_file_falls_back() {
	tmp, old_home, old_wd := setup_layers()
	defer {
		teardown_layers(tmp, old_home, old_wd)
	}
	os.write_file('./.vcode/vcode.json', 'not json{{{') or { panic(err.msg()) }
	c := load_layered()
	assert c.model == 'global-model'
	assert json2.decode[Config]('{}') or { Config{} }.model == 'gpt-4o-mini'
}
