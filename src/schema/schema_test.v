// schema_test.v — rebuilds a representative subset of the raw JSON
// schemas from src/tools/tools.v (read, write, todowrite, question)
// with the declarative builder and checks the output decodes as JSON
// and carries the same important keys (not byte-identical).
module schema

import json2

// Raw parameter strings copied verbatim from src/tools/tools.v.
// They are fidelity references only; tools.v itself is untouched.
const old_read = '{"type":"object","properties":{"path":{"type":"string","description":"File path"},"offset":{"type":"integer","description":"First line (1-based)"},"limit":{"type":"integer","description":"Max lines"}},"required":["path"]}'
const old_write = '{"type":"object","properties":{"path":{"type":"string","description":"File path"},"content":{"type":"string","description":"Full file content"}},"required":["path","content"]}'
const old_todowrite = '{"type":"object","properties":{"todos":{"type":"array","items":{"type":"object","properties":{"content":{"type":"string"},"status":{"type":"string"}},"required":["content"]}}}},"required":["todos"]}'
const old_question = '{"type":"object","properties":{"question":{"type":"string","description":"Single question"},"questions":{"type":"array","items":{"type":"object","properties":{"question":{"type":"string"},"header":{"type":"string"}},"required":["question"]},"description":"Several questions"}},"required":[]}'

fn decode_ok(s string) bool {
	_ := json2.decode[json2.Any](s) or { return false }
	return true
}

fn test_read_schema() {
	sc := s_obj({
		'path':   s_str('File path')
		'offset': s_int('First line (1-based)')
		'limit':  s_int('Max lines')
	}, ['path'])
	got := sc.to_json()
	assert decode_ok(got)
	assert decode_ok(old_read)
	assert got.contains('"type":"object"')
	assert got.contains('"path"')
	assert got.contains('"offset"')
	assert got.contains('"limit"')
	assert got.contains('"type":"string"')
	assert got.contains('"type":"integer"')
	assert got.contains('"File path"')
	assert got.contains('"First line (1-based)"')
	assert got.contains('"required":["path"]')
}

fn test_write_schema() {
	sc := s_obj({
		'path':    s_str('File path')
		'content': s_str('Full file content')
	}, ['path', 'content'])
	got := sc.to_json()
	assert decode_ok(got)
	assert decode_ok(old_write)
	assert got.contains('"type":"object"')
	assert got.contains('"content"')
	assert got.contains('"Full file content"')
	assert got.contains('"required":["path","content"]')
}

fn test_todowrite_schema() {
	// object -> array -> object -> string: 4 levels deep.
	item := s_obj({
		'content': s_str('')
		'status':  s_str('')
	}, ['content'])
	sc := s_obj({
		'todos': s_arr(item)
	}, ['todos'])
	got := sc.to_json()
	assert decode_ok(got)
	assert decode_ok(old_todowrite)
	assert got.contains('"type":"object"')
	assert got.contains('"todos"')
	assert got.contains('"type":"array"')
	assert got.contains('"items"')
	assert got.contains('"content"')
	assert got.contains('"status"')
	assert got.contains('"required":["content"]')
	assert got.contains('"required":["todos"]')
}

fn test_question_schema() {
	// object -> array -> object -> string: 4 levels deep.
	item := s_obj({
		'question': s_str('')
		'header':   s_str('')
	}, ['question'])
	sc := s_obj({
		'question':  s_str('Single question')
		'questions': s_arr_desc(item, 'Several questions')
	}, []string{})
	got := sc.to_json()
	assert decode_ok(got)
	assert decode_ok(old_question)
	assert got.contains('"type":"object"')
	assert got.contains('"question"')
	assert got.contains('"questions"')
	assert got.contains('"header"')
	assert got.contains('"type":"array"')
	assert got.contains('"Single question"')
	assert got.contains('"Several questions"')
	assert got.contains('"required":["question"]')
}

fn test_min_items() {
	got := s_arr_min(s_str(''), 1).to_json()
	assert decode_ok(got)
	assert got.contains('"type":"array"')
	assert got.contains('"minItems":1')
	// unset (-1) omits minItems entirely.
	plain := s_arr(s_str('')).to_json()
	assert decode_ok(plain)
	assert !plain.contains('minItems')
}

fn test_empty_object_schema() {
	got := s_obj(map[string]Schema{}, []string{}).to_json()
	assert decode_ok(got)
	assert got == '{"type":"object"}'
}

fn test_scalar_helpers() {
	assert s_str('d').to_json() == '{"type":"string","description":"d"}'
	assert s_int('d').to_json() == '{"type":"integer","description":"d"}'
	assert s_bool('d').to_json() == '{"type":"boolean","description":"d"}'
	assert s_num('d').to_json() == '{"type":"number","description":"d"}'
	assert s_str('').to_json() == '{"type":"string"}'
}
