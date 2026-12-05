# schema — declarative JSON Schema builder

Replaces hand-written raw JSON strings (see `tools.definitions_for` before
the migration: 13 inline strings, `question` alone 778B nested 4 levels).

```v
import schema

read := schema.s_obj({
	'path':   schema.s_str('File path')
	'offset': schema.s_int('First line (1-based)')
	'limit':  schema.s_int('Max lines')
}, ['path'])

println(read.to_json())
// {"type":"object","properties":{"limit":{...},"offset":{...},"path":{...}},"required":["path"]}
```

Helpers: `s_str`, `s_int`, `s_bool`, `s_num`, `s_arr`, `s_arr_desc`,
`s_arr_min`, `s_arr_full(desc+minItems)`, `s_obj`, `s_obj_desc`.

Guarantees:
- `to_json()` emits keys in fixed order
  (`type,description,properties,required,items,minItems`), property names
  sorted, leaf values escaped via `json2.encode`.
- Empty `properties`/`required` omitted (semantically `== {}` / `[]`).
- Output always parses via `json2.decode[Any]` (see `schema_test.v` which
  rebuilds `read/write/todowrite/question` and compares against the old
  strings' key requirements).
