module agent

import config
import mcp

fn test_builtin_agents_modes() {
	assert get_agent('build').mode == 'primary'
	assert get_agent('plan').mode == 'primary'
	assert get_agent('explore').mode == 'subagent'
	assert get_agent('general').mode == 'subagent'
	assert is_primary('build') == true
	assert is_primary('plan') == true
	assert is_primary('explore') == false
	assert is_subagent('explore') == true
	assert is_subagent('general') == true
	assert is_subagent('build') == false
}

fn test_can_launch_rules() {
	assert can_launch('build', 'explore') == true
	assert can_launch('build', 'general') == true
	assert can_launch('plan', 'explore') == true
	// primaries are not valid subagent targets
	assert can_launch('build', 'build') == false
	assert can_launch('build', 'plan') == false
	// subagents cannot launch anything
	assert can_launch('explore', 'general') == false
	assert can_launch('general', 'explore') == false
}

fn test_plan_and_explore_are_readonly() {
	plan := get_agent('plan')
	assert 'read' in plan.tools
	assert 'write' !in plan.tools
	assert 'edit' !in plan.tools
	// new read-only tools are visible to plan/explore; todowrite is not
	for t in ['webfetch', 'todoread', 'question', 'diagnose'] {
		assert t in plan.tools
	}
	assert 'todowrite' !in plan.tools
	ex := get_agent('explore')
	assert 'bash' !in ex.tools
	assert 'read' in ex.tools
	for t in ['webfetch', 'todoread', 'question', 'diagnose'] {
		assert t in ex.tools
	}
	assert 'todowrite' !in ex.tools
	assert get_agent('build').tools.len == 0
}

fn test_unknown_agent_falls_back_to_build() {
	assert get_agent('nope').id == 'build'
}

fn test_mcp_tools_visible_to_build_hidden_from_plan() {
	evch := chan UiEvent{cap: 8}
	replych := chan string{cap: 8}
	mut reg := mcp.new_registry()
	mut build := new_agent_for(config.Config{ timeout_s: 600, max_steps: 25 }, evch,
		replych, 'build', '', 0)
	build.bind_mcp(reg)
	mut plan := new_agent_for(config.Config{ timeout_s: 600, max_steps: 25 }, evch,
		replych, 'plan', '', 0)
	plan.bind_mcp(reg)
	// empty registry: no MCP defs for anyone, builtins still filtered
	mut found := false
	for t in build.tool_defs() {
		if t.name.starts_with('mcp_') {
			found = true
		}
	}
	assert found == false
	assert build.tool_defs().len == 13 // 12 tools + subagent
	assert plan.tool_defs().len == 9 // readonly (8) + subagent, no MCP
	mut found_plan := false
	for t in plan.tool_defs() {
		if t.name.starts_with('mcp_') {
			found_plan = true
		}
	}
	assert found_plan == false
}
