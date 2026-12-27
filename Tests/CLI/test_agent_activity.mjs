import assert from 'node:assert/strict';
import { PassThrough } from 'node:stream';
import test from 'node:test';
import activity, { observe } from '../../Sources/CLI/agent_activity.ts';
import reply from '../../Sources/CLI/space_reply.ts';

const project = '/work/PRIVATE-project';
function session(agent, install = activity) {
    const ctx = { cwd: project, agent, model: { provider: 'openai-codex', id: 'gpt-5' } };
    const hooks = new Map();
    const pi = { on(name, fn) {
        if (!hooks.has(name)) hooks.set(name, []);
        hooks.get(name).push(fn);
    } };
    install(pi);
    function emit(name, data = {}) {
        for (const fn of hooks.get(name)) {
            const result = fn(data, ctx);
            if (result !== undefined) return result;
        }
    }
    emit('session_start');
    return { ctx, emit };
}

function board(t, extra) {
    const events = [], streams = [];
    const main = session({ kind: 'main', id: 'Main', name: 'main' }, pi => {
        observe(pi, cwd => {
            assert.equal(cwd, project);
            const stream = new PassThrough();
            stream.on('data', line => events.push(JSON.parse(line)));
            streams.push(stream);
            return stream;
        });
        extra?.(pi);
    });
    t.after(() => main.emit('session_shutdown'));
    return { main, events, streams, last: () => events.at(-1) };
}
const child = (id, name = 'task', parentId = 'Main') => session({ kind: 'sub', id, name, parentId });
const start = (actor, prompt = '검증 PRIVATE') => actor.emit('before_agent_start', { prompt });
const call = (actor, toolCallId, toolName, input) => actor.emit('tool_call', { toolCallId, toolName, input });
const end = (actor, stopReason = 'stop') => actor.emit('agent_end', {
    messages: [{ role: 'assistant', stopReason, content: [{ type: 'text', text: 'PRIVATE' }] }],
});

test('rebound workers share the root but not their identity, calls, usage or terminal state', t => {
    const { main, events, last } = board(t);
    const run = last().id;
    assert.match(run, /^[a-f0-9]{32}$/);
    assert.equal(last().parent, '');
    start(main);
    const a = child('MobileAudit', 'scout');
    const first = last().id;
    const b = child('ReceiptAudit', 'reviewer');
    const second = last().id;
    assert.notEqual(first, second);
    start(a);
    call(a, 'shared', 'edit', { path: 'Sources/app.ts' });
    assert.deepEqual([last().title, last().role, last().id, last().parent, last().file],
        ['MobileAudit', 'scout', first, run, 'Sources/app.ts']);
    start(b);
    call(b, 'shared', 'write', { path: `${project}/Sources/app.ts`, content: 'PRIVATE' });
    assert.deepEqual([last().title, last().role, last().id, last().parent, last().file],
        ['ReceiptAudit', 'review', second, run, 'Sources/app.ts']);
    a.emit('tool_result', { toolCallId: 'shared', isError: false });
    a.emit('message_end', { message: { role: 'assistant', stopReason: 'stop',
        usage: { input: 20, cacheRead: 10, cacheWrite: 2, output: 8, cost: { total: 0.25 } } } });
    end(a);
    assert.equal(last().state, 'done');
    assert.deepEqual(events.filter(e => e.input !== undefined).map(e => [e.id, e.input, e.output, e.cost]), [[first, 32, 8, 0.25]]);
    const nested = child('0-Explore', 'explore', 'ReceiptAudit');
    assert.equal(last().parent, second);
    end(nested, 'aborted');
    assert.equal(last().state, 'interrupted');
    b.emit('tool_result', { toolCallId: 'shared', isError: true, content: 'PRIVATE' });
    assert.deepEqual([last().id, last().stage], [second, 'error']);
    end(b, 'error');
    assert.equal(last().state, 'failed');
    end(main);
    assert.deepEqual([last().id, last().state], [run, 'waiting']);
    start(main);
    assert.equal(last().state, 'running');
    const replacement = child('MobileAudit');
    assert.notEqual(last().id, first);
    start(replacement);
    main.emit('session_shutdown');
    assert.deepEqual(events.slice(-2).map(e => [e.role, e.state]), [['worker', 'interrupted'], ['lead', 'interrupted']]);
    const sequences = new Map();
    for (const event of events) {
        assert.equal(event.run, run);
        assert.equal(event.seq, (sequences.get(event.id) ?? 0) + 1);
        sequences.set(event.id, event.seq);
    }
    assert.doesNotMatch(JSON.stringify(events), /PRIVATE/);
});

test('approvals take priority over concurrent tools; rejection and tool errors are recoverable', t => {
    const { main, last, events } = board(t);
    start(main);
    call(main, 'a', 'edit', { paths: ['a.py'] });
    call(main, 'b', 'bash', { command: 'npm test PRIVATE' });
    for (const id of ['a', 'b']) {
        assert.equal(main.emit('tool_approval_requested', { approvalId: id, toolCallId: id, prompt: 'PRIVATE' }), undefined);
    }
    main.emit('tool_approval_resolved', { approvalId: 'a', toolCallId: 'a', approved: true });
    assert.deepEqual([last().state, last().stage], ['blocked', 'ask']);
    main.emit('tool_approval_resolved', { approvalId: 'b', toolCallId: 'b', approved: false, reason: 'PRIVATE' });
    assert.deepEqual([last().state, last().stage, last().file], ['running', 'edit', 'a.py']);
    main.emit('tool_result', { toolCallId: 'a', isError: true, content: 'PRIVATE' });
    main.emit('tool_execution_end', { toolCallId: 'a', isError: true, result: 'PRIVATE' });
    assert.equal(events.filter(e => e.stage === 'error').length, 2);
    const failed = child('TestRunner');
    call(failed, 'c', 'bash', { command: 'PRIVATE' });
    failed.emit('tool_result', { toolCallId: 'c', isError: true });
    failed.emit('agent_end', { messages: [] });
    assert.equal(last().state, 'failed');
    main.emit('tool_execution_start', { toolName: 'bash', toolCallId: 'test', args: { command: 'swift test --filter PRIVATE' } });
    assert.equal(last().stage, 'test');
    main.emit('tool_execution_end', { toolCallId: 'test', isError: false });
    assert.deepEqual([last().state, last().stage], ['running', 'work']);
    main.emit('agent_end', { willContinue: true, awaitingAsyncWork: true });
    assert.equal(last().state, 'waiting');
    main.emit('turn_start');
    assert.equal(last().state, 'running');
    end(main);
    main.emit('session_shutdown');
    assert.equal(last().state, 'done');
    assert.doesNotMatch(JSON.stringify(events), /PRIVATE/);
});

test('a parked child can return without mutating a retired row or an unrelated run', t => {
    const { main, last } = board(t);
    const actor = child('worker');
    const first = last().id;
    start(actor);
    end(actor);
    assert.equal(last().state, 'done');
    actor.emit('before_agent_start', { reason: 'revive', prompt: '' });
    assert.notEqual(last().id, first);
    assert.equal(last().state, 'running');
    main.emit('session_switch', { reason: 'new' });
    const live = last();
    actor.emit('before_agent_start', { reason: 'revive', prompt: '' });
    assert.equal(last(), live);
});

test('unsafe identifiers, paths, provider failures and model text never cross the NDJSON boundary', t => {
    const { last, events } = board(t);
    const actor = child('sk-PRIVATE', 'PRIVATE');
    actor.ctx.model = { provider: 'provider', id: '/PRIVATE/model' };
    start(actor);
    assert.equal(last().title, '동작 검증');
    assert.equal(last().model, '');
    for (const path of ['/PRIVATE/app.py', '../PRIVATE.py', '.env', 'secrets.py', 'sk-PRIVATE.py', 'agent://PRIVATE.py']) {
        call(actor, 'PRIVATE', 'read', { path });
        assert.equal(last().file, '');
        actor.emit('tool_result', { toolCallId: 'PRIVATE', content: 'PRIVATE' });
    }
    call(actor, 'read', 'read', { path: 'app.py:9-22' });
    assert.equal(last().file, 'app.py');
    call(actor, 'patch', 'edit', '@@:open src/page.ts\n@@:find\nPRIVATE\n@@:rep\nother');
    assert.equal(last().file, 'src/page.ts');
    actor.emit('message_end', { message: { role: 'assistant', stopReason: 'error', model: 'sk-PRIVATE', provider: 'vendor',
        errorMessage: 'PRIVATE', content: [{ type: 'thinking', thinking: 'PRIVATE' }],
        usage: { input: -1, output: Infinity, cost: { total: 'PRIVATE' } } } });
    assert.equal(last().input, undefined);
    assert.equal(last().output, undefined);
    assert.equal(last().cost, undefined);
    actor.emit('agent_end', { messages: [] });
    assert.equal(last().state, 'failed');
    assert.doesNotMatch(JSON.stringify(events), /PRIVATE|secrets\.py|\.env/);
});

test('a disconnected stream cannot block space permissions, close the session or poison its next run', async t => {
    const argv = process.argv;
    process.argv = [...argv, '--model', 'openai-codex/gpt-5', '--tools', 'read,grep,glob'];
    t.after(() => { process.argv = argv; });
    const { main, events, streams, last } = board(t, reply);
    const old = last().id;
    const closed = new Promise(resolve => streams[0].once('close', resolve));
    streams[0].destroy(new Error('EPIPE'));
    await closed;
    assert.equal(start(main), undefined);
    assert.equal(call(main, 'read', 'read', { path: 'app.ts' }), undefined);
    assert.equal(call(main, 'write', 'write', { path: 'app.ts' }).block, true);
    assert.deepEqual(main.emit('before_subagent_spawn'), { model: ['openai-codex/gpt-5'] });
    main.emit('session_switch', { reason: 'new' });
    assert.notEqual(last().id, old);
    main.emit('message_end', { message: { role: 'assistant', stopReason: 'stop', usage: { input: 4 } } });
    assert.equal(events.reduce((sum, row) => sum + (row.input ?? 0), 0), 4);
    let aborted = false;
    main.ctx.abort = () => { aborted = true; };
    main.ctx.ui = { notify() {} };
    main.ctx.model = { provider: 'other', id: 'other' };
    assert.deepEqual(main.emit('before_provider_request'), {});
    assert.equal(aborted, true);
});
