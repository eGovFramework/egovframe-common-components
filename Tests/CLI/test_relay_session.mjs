import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import session from '../../Sources/CLI/relay_session.ts';

// Exercise the real subprocess boundary, without invoking OMP, account discovery or a provider.
async function open(t, fallback = { provider: 'anthropic', id: 'claude-sonnet-4' }, child = false, timeline = false, paidScout = false) {
	const project = mkdtempSync(join(tmpdir(), 'relay test '));
	const cli = join(project, 'maru');
	const primary = { provider: 'openai-codex', id: 'gpt-5' };
	const allowed = [primary, fallback].map(m => `${m.provider}/${m.id}`);
	const decision = { ok: true, allowed, priority: allowed, model: allowed[0], concurrency: 2, automatic: true, review: true, quiet: true };
	writeFileSync(cli, `#!/bin/sh
[ "$#" = 2 ] && [ "$1" = relay ] && [ "$2" = event ] || exit 1
request=$(cat)
printf '%s\\n' "$request" >> events
case "$request" in
  *'"event":"failure"'*) echo '${JSON.stringify({ ...decision, model: allowed[1] })}' ;;
  *'"event":"subagent"'*'"role":"${paidScout ? "scout" : "worker"}"'*) echo '${JSON.stringify({ ...decision, model: allowed[1], priority: [allowed[1],allowed[0]] })}' ;;
  *'"event":"subagent"'*) echo '${JSON.stringify({ ...decision, priority: [allowed[0]] })}' ;;
  *'"event":"check"'*) echo '{"ok":true,"role":"worker"}' ;;
  *) echo '${JSON.stringify(decision)}' ;;
esac
`, { mode: 0o700 });
	const handlers = new Map();
	const messages = [], timers = [];
	const ctx = {
		cwd: project, agent: child ? {kind:'sub', id:'alpha', name:'task'} : { kind: 'main' }, model: primary, hasUI: true,
		models: { current: () => ctx.model, list: () => [primary, fallback] },
		abort() { ctx.aborted = true; }, shutdown() { ctx.closed = true; },
		ui: { notify(text) { ctx.notice = text; } }, hasPendingMessages: () => false,
		getAsyncJobSnapshot: () => ({ running: [] }), isIdle: () => true,
		setTimeout: callback => timers.push(callback),
	};
	const environment = { MARU_RELAY_PROJECT: project, MARU_RELAY_CLI: cli, MARU_RELAY_ID: 'a'.repeat(32) };
	if (timeline) environment.MARU_RELAY_EXECUTION = 'b'.repeat(32);
	const saved = Object.fromEntries(Object.keys(environment).map(key => [key, process.env[key]]));
	try {
		Object.assign(process.env, environment);
		session({ on: (name, callback) => handlers.set(name, callback), setModel: model => { ctx.model = model; },
			registerCommand: (name, command) => handlers.set(name, command.handler),
			getActiveTools: () => ['task'], sendUserMessage: message => messages.push(message) });
	} finally {
		for (const key of Object.keys(environment)) {
			if (saved[key] === undefined) delete process.env[key]; else process.env[key] = saved[key];
		}
	}
	t.after(() => rmSync(project, { recursive: true, force: true }));
	const emit = (name, data = {}) => handlers.get(name)(data, ctx);
	const events = () => readFileSync(join(project, 'events'), 'utf8').trim().split('\n').map(JSON.parse);
	await emit('session_start');
	await emit('before_agent_start', { prompt: 'fix SENSITIVE' });
	const fail = async () => {
		await emit('message_end', { message: { role: 'assistant', provider: ctx.model.provider, model: ctx.model.id,
			stopReason: 'error', errorMessage: '429 SENSITIVE', content: [{ type: 'thinking', thinking: 'SENSITIVE' }] } });
		await emit('agent_end');
	};
	return { emit, ctx, events, fail, messages, timers };
}

test('only explicit, bounded interactive notes cross the handoff boundary', async t => {
	const { emit, events, ctx } = await open(t);
	for (const args of ['작업 검증 필요', 'password=never', '가'.repeat(321), '']) {
		assert.equal(await emit('input', { source: 'interactive', text: `/maru-note ${args}` }), undefined);
		await emit('maru-note', args);
	}
	assert.equal((await emit('input', { source: 'rpc', text: '/maru-note 외부 요청' })).handled, true);
	assert.deepEqual(events().filter(e => e.event === 'memo').map(e => e.goal), ['작업 검증 필요', '']);
	assert.equal(ctx.aborted, undefined);
});

test('rejects a model override even when it is another approved model', async t => {
	const { emit, ctx } = await open(t);
	ctx.model = ctx.models.list()[1];
	assert.deepEqual(await emit('before_provider_request', { payload: { private: true } }), {});
	assert.equal(ctx.aborted, true);
});

test('never replays after a write or passes prompt, path escape, tool contents or errors to the journal', async t => {
	const { emit, events, fail, timers } = await open(t);
	await emit('tool_call', { toolName: 'write', toolCallId: 'w', input: { path: '../SENSITIVE.py', content: 'SENSITIVE' } });
	await emit('tool_result', { toolCallId: 'w', isError: false });
	await fail();
	const rows = events();
	assert.doesNotMatch(JSON.stringify(rows), /SENSITIVE/);
	assert.deepEqual(rows.filter(r => r.event === 'tool').map(r => [r.phase, r.unsafe]), [['before', true], ['after', true]]);
	assert.equal(rows.some(r => r.event === 'failure'), false);
	assert.equal(timers.length, 0);
});

test('file observations retain the source path but not read selectors or edit bodies', async t => {
	const { emit, events } = await open(t);
	await emit('tool_call', { toolName: 'read', toolCallId: 'r', input: { path: 'src/page.ts:10-20' } });
	await emit('tool_call', { toolName: 'edit', toolCallId: 'e', input: '@@:open src/page.ts\n@@:find\nSENSITIVE\n@@:rep\nnext' });
	assert.deepEqual(events().filter(e => e.event === 'tool').map(e => e.ref), ['src/page.ts', 'src/page.ts']);
	assert.doesNotMatch(JSON.stringify(events()), /SENSITIVE/);
});

test('one bounded continuation switches providers without replaying the original request', async t => {
	const { emit, ctx, fail, messages, timers } = await open(t);
	await emit('tool_call', { toolName: 'read', toolCallId: 'r', input: { path: 'src/app.ts' } });
	await emit('tool_result', { toolCallId: 'r', isError: false, content: 'SENSITIVE' });
	await fail();
	await timers.shift()();
	assert.equal(ctx.model.provider, 'anthropic');
	assert.equal(messages.length, 1);
	assert.doesNotMatch(messages[0], /SENSITIVE/);
	await emit('before_agent_start', { prompt: messages[0] });
	await fail();
	assert.equal(timers.length, 0);
});

test('Meta Model API delegation requires consent and never adds an automatic fallback', async t => {
	const { emit, ctx } = await open(t, { provider: 'meta', id: 'muse-spark-1.3' });
	const request = { invocationKind: 'task', parentToolCallId: 't', agent: 'task' };
	ctx.ui.confirm = async () => false;
	assert.equal((await emit('before_subagent_spawn', request)).block, true);
	ctx.ui.confirm = async () => true;
	assert.deepEqual((await emit('before_subagent_spawn', request)).model, ['meta/muse-spark-1.3']);
});

test('parallel paid scouts share one bounded consent and a denial blocks both', async t => {
	for (const allow of [true,false]) {
		const model = {provider:'nvidia',id:'qwen/qwen4-35b-a3b'};
		const {emit,ctx,messages} = await open(t,model,false,true,true);
		await emit('agent_end');
		await emit('maru-team','bounds | booking');
		await emit('before_agent_start',{prompt:messages[0]});
		await emit('tool_call',{toolName:'task',toolCallId:'pair',input:{tasks:[{agent:'scout'},{agent:'scout'}]}});
		await emit('tool_result',{toolCallId:'pair',isError:false});
		const confirmations = [];
		ctx.ui.confirm = async (_,detail) => { confirmations.push(detail); return allow; };
		const spawn = () => emit('before_subagent_spawn',{agent:'scout',invocationKind:'task',parentToolCallId:'pair'});
		const pair = await Promise.all([spawn(),spawn()]);
		assert.equal(confirmations.length,1);
		assert.match(confirmations[0],/nvidia\/qwen\/qwen4-35b-a3b.*2건/);
		for (const result of pair) {
			if (allow) assert.deepEqual(result.model,['nvidia/qwen/qwen4-35b-a3b']);
			else assert.equal(result.block,true);
		}
		assert.equal((await spawn()).block,true);
	}
});

test('native task roles bind read-only routes and paid delegation requires explicit confirmation', async t => {
	const { emit, ctx, events } = await open(t, { provider: 'nvidia', id: '01-ai/yi-large' });
	const request = { invocationKind: 'task', parentToolCallId: 't', agent: 'SENSITIVE', modelRole: 'smol' };
	for (const [agent, modelRole, role] of [['security-reviewer','task','review'],['SENSITIVE','smol','scout'],['other','slow','review']]) {
		const result = await emit('before_subagent_spawn', { ...request, agent, modelRole });
		assert.deepEqual(result.model, ['openai-codex/gpt-5']);
		assert.equal(events().at(-1).role, role);
	}
	assert.doesNotMatch(JSON.stringify(events()), /SENSITIVE/);
	assert.equal((await emit('before_subagent_spawn', { ...request, invocationKind: 'eval' })).block, true);
	const worker = { ...request, modelRole: 'task' };
	ctx.ui.confirm = async () => false;
	assert.equal((await emit('before_subagent_spawn', worker)).block, true);
	ctx.ui.confirm = async () => true;
	assert.deepEqual((await emit('before_subagent_spawn', worker)).model, ['nvidia/01-ai/yi-large']);
});

test('child allows one clean model refusal, never a generic 400, partial generation or tool replay', async t => {
	const other = {provider:'anthropic',id:'claude-sonnet-4'};
	const parent = await open(t,other);
	const spawn = await parent.emit('before_subagent_spawn',{invocationKind:'task',parentToolCallId:'t',agent:'task'});
	assert.deepEqual(spawn.model,['anthropic/claude-sonnet-4','openai-codex/gpt-5']);
	for (const kind of ['rejected','input','tool','partial','auth']) {
		const {ctx,emit,events} = await open(t,other,true);
		if (kind==='tool') await emit('tool_call',{toolName:'write',toolCallId:'w',input:{path:'sample'}});
		await emit('message_end',{message:{role:'assistant',...ctx.model,model:ctx.model.id,stopReason:'error',
			errorStatus:kind==='auth'?403:400,content:kind==='partial'?[{type:'text',text:'partial'}]:[],
			errorMessage:kind==='input'?'invalid payload':'The requested model is not supported. SENSITIVE'}});
		ctx.model=other;
		await emit('before_provider_request');
		assert.equal(!!ctx.aborted,kind!=='rejected',kind);
		assert.doesNotMatch(JSON.stringify(events()),/SENSITIVE/);
		if (kind==='rejected') {
			assert.equal(events().at(-1).fallbackFrom,'openai-codex/gpt-5');
			ctx.model=ctx.models.list()[0];
			await emit('before_provider_request');
			assert.equal(ctx.aborted,true);
		}
	}
});

test('native ACP switches are authorized before dispatch and can advance again without a payload hook', async t => {
	for (const [status, detail] of [[429,'quota'],[undefined,'Provider stream timed out while waiting for the first event'],[undefined,'Unknown model ID: gemini-3.8-flash']]) {
		const agy = {provider:'antigravity-cli',id:'gemini-4-neon'};
		const next = {provider:'anthropic',id:'claude-sonnet-4'};
		const {ctx,emit,events} = await open(t,agy,true);
		const primary = ctx.model;
		ctx.models.list = () => [primary,agy,next];
		for (const [from,to,code,text] of [[primary,agy,400,'The requested model is not supported'],[agy,next,status,detail]]) {
			await emit('message_end',{message:{role:'assistant',provider:from.provider,model:from.id,stopReason:'error',content:[],errorStatus:code,errorMessage:text}});
			ctx.model=to;
			await emit('retry_fallback_applied',{from:`${from.provider}/${from.id}`,to:`${to.provider}/${to.id}`});
			assert.equal(ctx.aborted,undefined);
			assert.equal(events().at(-1).fallbackFrom,`${from.provider}/${from.id}`);
		}
		await emit('before_provider_request');
		assert.equal(events().at(-1).provider,'anthropic');
	}
});

test('concurrent native fallback and request hooks consume just one approved switch', async t => {
	const other = {provider:'github-copilot',id:'gpt-5.4-nano'};
	const {emit,ctx,events} = await open(t,other,true);
	const from = 'openai-codex/gpt-5', to = 'github-copilot/gpt-5.4-nano';
	await emit('message_end',{message:{role:'assistant',provider:ctx.model.provider,model:ctx.model.id,
		stopReason:'error',errorStatus:400,errorMessage:'code=model_not_available_for_integrator',content:[]}});
	ctx.model = other;
	await Promise.all([emit('retry_fallback_applied',{from,to}),emit('before_provider_request')]);
	assert.equal(ctx.aborted,undefined);
	assert.equal(events().filter(row=>row.fallbackFrom===from).length,1);
	assert.equal(events().filter(row=>row.event==='rejected').length,1);
});

test('a fallback can start before the empty refusal is journaled', async t => {
	const other = {provider:'anthropic',id:'claude-sonnet-4'};
	const {emit,ctx,events} = await open(t,other,true);
	const pending = emit('message_end',{message:{role:'assistant',provider:ctx.model.provider,model:ctx.model.id,
		stopReason:'error',errorStatus:400,errorMessage:'The requested model is not supported.',content:[{type:'text',text:''}]}});
	ctx.model=other;
	await Promise.all([pending,emit('before_provider_request')]);
	assert.equal(ctx.aborted,undefined);
	const rows = events();
	assert.ok(rows.findIndex(e=>e.event==='rejected') >= 0);
	assert.ok(rows.findIndex(e=>e.fallbackFrom) > rows.findIndex(e=>e.event==='rejected'));
});

test('structured OMP status wins over diagnostics and loop errors never cause replay', async t => {
	for (const [status, errorInternal, kind] of [[429,false,'limit'], [503,false,'network'], [403,false], [429,true]]) {
		const { emit, events, timers } = await open(t);
		await emit('message_end', { message: { role: 'assistant', provider: 'openai-codex', model: 'gpt-5',
			stopReason: 'error', errorStatus: status, errorInternal, errorMessage: 'SENSITIVE 429' } });
		await emit('agent_end');
		assert.equal(events().find(e => e.event === 'failure')?.kind, kind);
		assert.equal(timers.length, kind ? 1 : 0);
		assert.doesNotMatch(JSON.stringify(events()), /SENSITIVE/);
	}
});

test('only explicit successful answers qualify; refusal and failure survive shutdown without leaking text', async t => {
	for (const [text, outcome] of [
		['I can’t run a single-scout delegation under the active instructions.', 'refused'],
		['죄송하지만 해당 요청은 수행할 수 없습니다.\nMARU_RESULT: SUCCESS', 'refused'],
		['음수 크기도 계속 거부합니다.\nMARU_RESULT: SUCCESS', 'success'],
		['검증 결과:\n예약 시스템은 중복 요청을 거절합니다.\nMARU_RESULT: SUCCESS', 'success'],
		['위임을 거절합니다.\nMARU_RESULT: SUCCESS', 'refused'],
		['실행에 실패했습니다.\nMARU_RESULT: SUCCESS', 'failed'],
		['Failed to verify.\nMARU_RESULT: FAILED', 'failed'],
		['', 'unverified'], ['Just a reply', 'unverified'],
		['Verified SENSITIVE\nMARU_RESULT: SUCCESS', 'success'],
		['Evidence\n**MARU_RESULT: SUCCESS**', 'success'],
		['Evidence\n**MARU_RESULT: FAILED**\n**MARU_RESULT: SUCCESS**', 'unverified'],
		['**MARU_RESULT: SUCCESS**', 'unverified'],
		['Evidence\n> **MARU_RESULT: SUCCESS**', 'unverified'],
		['Evidence\n**MARU_RESULT: SUCCESS', 'unverified'],
		['Both agents reported MARU_RESULT: SUCCESS. Static analysis only.\nMARU_RESULT: SUCCESS', 'success'],
		['One agent reported MARU_RESULT: FAILED.\nMARU_RESULT: SUCCESS', 'unverified'],
		['Bounds verified\nMARU_RESULT: SUCCESS\nBooking verified\nMARU_RESULT: SUCCESS\nMARU_RESULT: SUCCESS', 'success'],
		['MARU_RESULT: SUCCESS\nMARU_RESULT: SUCCESS', 'unverified'],
		['Bounds verified\nMARU_RESULT: UNKNOWN\nMARU_RESULT: SUCCESS', 'unverified'],
		['Bounds verified\nMARU_RESULT: REFUSED\nMARU_RESULT: SUCCESS', 'unverified'],
	]) {
		const {emit, events, ctx} = await open(t);
		await emit('message_end', {message:{role:'assistant',provider:ctx.model.provider,model:ctx.model.id,
			stopReason:'stop',content:[{type:'text',text}]}});
		await emit('agent_end');
		await emit('session_shutdown');
		const [record, finish] = events().slice(-2);
		assert.equal(record.outcome, outcome);
		assert.equal(record.done, outcome === 'success');
		assert.equal(finish.state, outcome === 'success' ? 'completed' : 'interrupted');
		assert.equal(finish.outcome, outcome);
		assert.doesNotMatch(JSON.stringify(events()), /SENSITIVE|single-scout/);
	}
});

test('a success claim cannot substitute for a requested delegation', async t => {
	const {emit, events, ctx} = await open(t);
	await emit('agent_end');
	await emit('before_agent_start', {prompt:'두 에이전트에 위임해 주세요'});
	await emit('message_end', {message:{role:'assistant',provider:ctx.model.provider,model:ctx.model.id,
		stopReason:'stop',content:[{type:'text',text:'Verified\nMARU_RESULT: SUCCESS'}]}});
	assert.equal(events().at(-1).outcome, 'unverified');
	assert.match(ctx.notice, /위임 기록/);
});

test('explicit delegation rejects missing receipts, duplicate or excess assignments and partial batches', async t => {
	const off = await open(t);
	await off.emit('agent_end');
	await off.emit('maru-team', 'one | two');
	assert.equal(off.messages.length, 0);
	const {emit, ctx, messages, events} = await open(t, undefined, false, true);
	await emit('agent_end');
	for (const args of ['one', 'one | ', 'one | ONE', 'one | two | three']) await emit('maru-team', args);
	assert.equal(messages.length, 0);
	await emit('maru-team', 'SENSITIVE domain | booking matrix');
	assert.equal(messages.length, 1);
	await emit('before_agent_start', {prompt: messages[0]});
	const denied = await emit('tool_call', {toolName:'task', toolCallId:'t', input:{tasks:[{agent:'scout'}]}});
	assert.equal(denied.block, true);
	await emit('message_end', {message:{role:'assistant',provider:ctx.model.provider,model:ctx.model.id,
		stopReason:'stop',content:[{type:'text',text:'Verified\nMARU_RESULT: SUCCESS'}]}});
	assert.equal(events().at(-1).outcome, 'refused');
	assert.doesNotMatch(JSON.stringify(events()), /SENSITIVE|booking matrix/);
});

test('team dispatch counts the requested pair and blocks edits and duplicate launches', async t => {
	const {emit, messages, events, ctx} = await open(t, undefined, false, true);
	await emit('agent_end');
	await emit('maru-team', 'domain | booking');
	await emit('before_agent_start', {prompt: messages[0]});
	const batch = {toolName:'task', toolCallId:'team', input:{tasks:[{agent:'scout'},{agent:'scout'}]}};
	assert.equal((await emit('tool_call', batch))?.block, undefined);
	await emit('tool_result', {toolCallId:'team', isError:false});
	await emit('message_end', {message:{role:'assistant',provider:ctx.model.provider,model:ctx.model.id,
		stopReason:'stop',content:[{type:'text',text:'Verified\nMARU_RESULT: SUCCESS'}]}});
	assert.equal(events().at(-1).expectedChildren, 2);
	assert.equal(events().at(-1).outcome, 'unverified');
	const report = text => emit('message_end', {message:{role:'assistant',provider:ctx.model.provider,model:ctx.model.id,
		stopReason:'stop',content:[{type:'text',text:`${text}\nMARU_RESULT: SUCCESS`}]}});
	const bounds = 'MARU_CHECK 1: SENSITIVE index == count excluded under strict upper bound';
	const booking = 'MARU_CHECK 2: Half-open intervals allow adjacent bookings';
	for (const invalid of [bounds, `${bounds}\n${bounds}`, `${bounds}\nMARU_CHECK 2:  `, `${bounds}\n${booking}\nMARU_RESULT: FAILED`,
		`${bounds}\nMARU_CHECK 2: **SUCCESS**`, `${bounds}\n${booking} — FAILED`, `${bounds}\n${bounds.replace("1:", "2:")}`]) {
		await report(invalid);
		assert.equal(events().at(-1).outcome, 'unverified');
	}
	await report(`${bounds}\n${booking}`);
	assert.equal(events().at(-1).outcome, 'success');
	assert.doesNotMatch(JSON.stringify(events()), /SENSITIVE|Half-open/);
	assert.equal((await emit('tool_call', batch)).block, true);
	assert.equal((await emit('tool_call', {toolName:'write',toolCallId:'w',input:{path:'a'}})).block, true);
});

test('requests one review after edits and routes the reviewer without forwarding task content', async t => {
	const { emit, ctx, events } = await open(t);
	await emit('tool_call', { toolName: 'write', toolCallId: 'w', input: { path: 'src/app.ts', content: 'SENSITIVE' } });
	await emit('tool_result', { toolCallId: 'w', isError: false });
	await emit('message_end', { message: { role: 'assistant', provider: ctx.model.provider, model: ctx.model.id,
		stopReason: 'stop', content: [{type:'text', text:'Edited\nMARU_RESULT: SUCCESS'}] } });
	assert.equal((await emit('session_stop')).continue, true);
	assert.equal(await emit('session_stop'), undefined);
	const spawn = await emit('before_subagent_spawn', { agent: 'reviewer', invocationKind: 'task', parentToolCallId: 't' });
	assert.deepEqual(spawn.model, ['openai-codex/gpt-5']);
	assert.equal(events().at(-1).role, 'review');
	assert.doesNotMatch(JSON.stringify(events()), /SENSITIVE/);
});
