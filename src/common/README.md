# common — shared JSON helpers

Single source of truth for tolerant JSON handling (all callers use this,
no duplicated `any_map`/`get_str` logic).

## RawJson — verbatim embed on encode

`@[raw]` only affects **decoding**. To embed pre-encoded JSON on **encode**,
use `RawJson` (implements `json2.JsonEncoder` — `to_json()` is written
verbatim, validated with fallback `'{}'`):

```v
import common
import json2

struct Tool {
	name       string
	parameters common.RawJson
}

tool := Tool{
	name:       'read'
	parameters: common.new_raw('{"type":"object","properties":{"path":{"type":"string"}}}')
}
println(json2.encode(tool))
// {"name":"read","parameters":{"type":"object",...}} — no double-escape
```

Rules:
- `new_raw('')` → `'{}'`; invalid JSON → `'{}'` (never poisons the document).
- `from_json(Any)` re-encodes canonically, so decode round-trips.

## Tolerant navigation

```v
m := common.decode_map(args_json) // invalid/non-object -> {}
path := common.get_str(m, 'path') // missing -> '', numbers/bools via str()
arr := common.any_arr(v)           // non-array -> []
obj := common.any_map(v)           // non-map -> {}
ok := common.id_matches(v, id)     // int/i64/f64/string tolerant
```

Used by `llm` (streaming deltas), `mcp/rpc` (JSON-RPC parse), `tools`
(single-decode `args_map`/`arg_str`).
