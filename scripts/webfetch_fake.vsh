#!/usr/bin/env -S v run

// webfetch_fake.vsh — deterministic loopback HTTP server for the webfetch
// live test (no public internet needed).
//
// Usage: v run scripts/webfetch_fake.vsh [port]   (default 8476)
//
// Routes:
//   GET /hello   -> 200 "hello-webfetch <marker>" (small, fast)
//   GET /big     -> 200 large body (~30k) with BIG-START ... BIG-END markers
//                   (exercises max_chars truncation)
//   GET /slow    -> sleeps ~3s then 200 "slow-ok" (exercises timeout_s)
//   anything else -> 404
import net.http
import os
import time

struct WebfetchFakeHandler {}

fn ok(body string) http.Response {
	return http.Response{
		status_code: 200
		body:        body
	}
}

fn not_found(path string) http.Response {
	return http.Response{
		status_code: 404
		body:        'not found: ${path}'
	}
}

fn (mut h WebfetchFakeHandler) handle(req http.Request) http.Response {
	if req.method != .get {
		return http.Response{
			status_code: 405
			body:        'method not allowed'
		}
	}
	if req.url.contains('/hello') {
		return ok('hello-webfetch ok')
	}
	if req.url.contains('/big') {
		// ~30k body: default webfetch cap (12k) must truncate it.
		return ok('BIG-START-' + 'x'.repeat(30000) + '-BIG-END')
	}
	if req.url.contains('/slow') {
		time.sleep(3 * time.second)
		return ok('slow-ok')
	}
	return not_found(req.url)
}

port := if os.args.len > 1 { os.args[1].int() } else { 8476 }
if port <= 0 || port > 65535 {
	eprintln('invalid port: ${os.args[1]}')
	exit(1)
}
mut s := &http.Server{
	addr:                 '127.0.0.1:${port}'
	handler:              &WebfetchFakeHandler{}
	show_startup_message: false
}
s.listen_and_serve()
