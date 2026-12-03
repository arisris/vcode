module agent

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
	ex := get_agent('explore')
	assert 'bash' !in ex.tools
	assert 'read' in ex.tools
	assert get_agent('build').tools.len == 0
}

fn test_unknown_agent_falls_back_to_build() {
	assert get_agent('nope').id == 'build'
}
