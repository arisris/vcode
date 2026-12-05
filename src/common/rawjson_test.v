module common

import json2

struct RawHolder {
	a RawJson
}

fn test_rawjson_embed_no_escape() {
	h := RawHolder{
		a: new_raw('{"x":1,"y":[true,null],"s":"hi"}')
	}
	assert json2.encode(h) == '{"a":{"x":1,"y":[true,null],"s":"hi"}}'
	// scalars embed verbatim too, never as quoted strings
	assert json2.encode(RawHolder{ a: new_raw('[1,2]') }) == '{"a":[1,2]}'
	assert json2.encode(RawHolder{ a: new_raw('42') }) == '{"a":42}'
	assert json2.encode(RawHolder{ a: new_raw('true') }) == '{"a":true}'
	assert json2.encode(RawHolder{ a: new_raw('null') }) == '{"a":null}'
}

fn test_rawjson_invalid_falls_back() {
	assert new_raw('{oops').to_json() == '{}'
	assert new_raw('').to_json() == '{}'
	assert new_raw('   ').to_json() == '{}'
	assert RawJson{}.to_json() == '{}'
	assert RawJson{ raw: 'not json' }.to_json() == '{}'
	assert json2.encode(RawHolder{ a: new_raw('{oops') }) == '{"a":{}}'
}

fn test_rawjson_decode_roundtrip() {
	h := json2.decode[RawHolder]('{"a":{"x":1}}') or { panic(err) }
	assert h.a.raw == '{"x":1}'
	assert json2.encode(h) == '{"a":{"x":1}}'
	// scalar/array payloads survive the trip as well
	h2 := json2.decode[RawHolder]('{"a":[1,true,"s"]}') or { panic(err) }
	assert json2.encode(h2) == '{"a":[1,true,"s"]}'
}

fn test_raw_or_helper() {
	assert raw_or(' {"b":2} ', '{}') == '{"b":2}'
	assert raw_or('{bad', 'fallback') == 'fallback'
	assert raw_or('', 'fallback') == 'fallback'
	assert raw_or('   ', '{}') == '{}'
}
