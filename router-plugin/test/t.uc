// 极简测试工具：test(name, fn)、eq(actual, expected)、ok(cond)。最后 done() 打印结果并按失败数设置退出码。
'use strict';

let passed = 0, failed = 0, current = '';

function show(v) { return sprintf('%J', v); }

function same(a, b) {
	if (type(a) != type(b)) return false;
	if (type(a) == 'array') {
		if (length(a) != length(b)) return false;
		for (let i = 0; i < length(a); i++) if (!same(a[i], b[i])) return false;
		return true;
	}
	if (type(a) == 'object') {
		if (length(keys(a)) != length(keys(b))) return false;
		for (let k in keys(a)) if (!exists(b, k) || !same(a[k], b[k])) return false;
		return true;
	}
	return a == b;
}

function fail(msg) { die({ assert: true, msg }); }

function eq(a, b, what) { if (!same(a, b)) fail((what ? what + '：' : '') + '期望 ' + show(b) + '，实际 ' + show(a)); }

function ok(c, what) { if (!c) fail(what ?? '条件不成立'); }

function has(text, sub, what) { if (index(text ?? '', sub) < 0) fail((what ? what + '：' : '') + show(text) + ' 里没有 ' + show(sub)); }

function test(name, fn) {
	current = name;
	try {
		fn();
		passed++;
	} catch (e) {
		failed++;
		print('✗ ', name, '\n    ', type(e) == 'object' && e.assert ? e.msg : (e.message ?? e) + '\n' + (e.stacktrace?.[0]?.context ?? ''), '\n');
	}
}

function done(suite) {
	print(sprintf('%s: %d 通过，%d 失败\n', suite, passed, failed));
	exit(failed ? 1 : 0);
}

return { test, eq, ok, has, done, same };
