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

test('a constraint or a worker name is not the requested action', t => {
    const { main, last } = board(t);
    for (const [request, expected] of [
        ['두 조사를 위임해. 수량을 계산해. 파일을 수정하지 말고 명령 금지.', '데이터 집계'],
        ['WarehouseAudit and GeometryAudit: compute net values and cross-check the totals. Never edit.', '데이터 집계'],
        ['Please address WarehouseAudit and StockCount in Prefix test.py', '프로젝트 작업'],
        ['수정 없이 구조를 조사해', '자료 조사'],
        ['Fix the login crash', '오류 수정'],
        ['변경 사항 검토해줘', '변경 사항 검토'],
    ]) {
        start(main, request);
        assert.equal(last().title, expected);
        end(main);
    }
});

const refusal = '상위 지침상 직접 파일을 먼저 확인하지 않고 scout 에이전트에 위임할 수 없어, 요청하신 방식으로는 조사를 진행할 수 없습니다.';
const noApproval = 'Both workers failed to start because the task tool requires approval and no interactive approval UI is available.';
const answer = (stopReason, text) => ({ role: 'assistant', stopReason, content: [{ type: 'text', text }] });
const finish = (actor, text, stopReason = 'stop') => {
    actor.emit('message_end', { message: answer(stopReason, text) });
    return actor.emit('agent_end', { messages: [answer(stopReason, text)] });
};
const leak = /위임|approval|PRIVATE|boom/;

test('a lead that stops on a refusal or blocked delegation waits with that outcome and fails on shutdown', t => {
    for (const [text, stage] of [[refusal, 'refused'], [noApproval, 'denied']]) {
        const { main, last, events } = board(t);
        start(main);
        finish(main, `${text} PRIVATE`);
        assert.deepEqual([last().state, last().stage], ['waiting', stage]);
        main.emit('session_shutdown');
        assert.deepEqual([last().role, last().state, last().stage], ['lead', 'failed', stage]);
        assert.doesNotMatch(JSON.stringify(events), leak);
    }
});

test('only a new prompt or a successful delegation clears a failure, not generic work', t => {
    const { main, last, events } = board(t);
    start(main);
    finish(main, noApproval);
    main.emit('message_end', { message: answer('stop', 'PRIVATE') });
    main.emit('agent_end', { willContinue: true });
    main.emit('turn_start');
    assert.deepEqual([last().state, last().stage], ['running', 'work']);
    finish(main, 'PRIVATE');
    assert.deepEqual([last().state, last().stage], ['waiting', 'denied']);
    start(main);
    finish(main, 'PRIVATE');
    assert.deepEqual([last().state, last().stage], ['waiting', 'wait']);
    start(main);
    finish(main, refusal);
    call(main, 'retry', 'task', { prompt: 'PRIVATE' });
    main.emit('tool_result', { toolCallId: 'retry', isError: false, content: [{ type: 'text', text: 'PRIVATE' }] });
    finish(main, 'PRIVATE');
    assert.deepEqual([last().state, last().stage], ['waiting', 'wait']);
    start(main);
    finish(main, refusal);
    main.emit('session_shutdown');
    assert.deepEqual([last().state, last().stage], ['failed', 'refused']);
    assert.doesNotMatch(JSON.stringify(events), leak);
});

test('a delegation counts only when it started, whichever event reports the block', t => {
    const { main, last, events } = board(t);
    start(main);
    call(main, 'd1', 'task', { prompt: 'PRIVATE' });
    main.emit('tool_approval_requested', { approvalId: 'p1', toolCallId: 'd1' });
    assert.deepEqual([last().state, last().stage], ['blocked', 'ask']);
    main.emit('tool_approval_resolved', { approvalId: 'p1', toolCallId: 'd1', approved: false });
    assert.deepEqual([last().state, last().stage], ['running', 'denied']);
    const count = events.length;
    main.emit('tool_result', { toolCallId: 'd1', isError: true, content: 'PRIVATE' });
    main.emit('tool_execution_end', { toolCallId: 'd1', isError: true, result: 'PRIVATE' });
    assert.equal(events.length, count);
    finish(main, 'PRIVATE');
    assert.deepEqual([last().state, last().stage], ['waiting', 'denied']);

    start(main); // a non-error result while approval was never granted is still a block
    call(main, 'd2', 'task', {});
    main.emit('tool_approval_requested', { approvalId: 'p2', toolCallId: 'd2' });
    main.emit('tool_execution_end', { toolCallId: 'd2', isError: false, result: 'PRIVATE' });
    main.emit('tool_approval_resolved', { approvalId: 'p2', toolCallId: 'd2', approved: false });
    finish(main, 'PRIVATE');
    assert.deepEqual([last().state, last().stage], ['waiting', 'denied']);

    start(main);
    call(main, 'd3', 'task', {});
    main.emit('tool_result', { toolCallId: 'd3', isError: true, content: 'boom PRIVATE' });
    assert.equal(last().stage, 'delegation_error');
    finish(main, 'PRIVATE');
    assert.deepEqual([last().state, last().stage], ['waiting', 'delegation_error']);

    start(main);
    call(main, 'd4', 'task', {});
    main.emit('tool_execution_end', { toolCallId: 'd4', isError: true, result: 'The task tool requires approval and no interactive approval UI is available.' });
    assert.equal(last().stage, 'denied');
    call(main, 'd5', 'task', {}); // approved retry
    main.emit('tool_approval_requested', { approvalId: 'p5', toolCallId: 'd5' });
    main.emit('tool_approval_resolved', { approvalId: 'p5', toolCallId: 'd5', approved: true });
    main.emit('tool_result', { toolCallId: 'd5', isError: false, content: 'PRIVATE' });
    finish(main, 'PRIVATE');
    assert.deepEqual([last().state, last().stage], ['waiting', 'wait']);

    start(main);
    call(main, 'd6', 'task', {});
    main.emit('tool_result', { toolCallId: 'd6', isError: false, content: [{ type: 'text', text: noApproval }] });
    assert.equal(last().stage, 'denied');
    assert.equal(events.filter(e => e.stage === 'error').length, 0);
    assert.doesNotMatch(JSON.stringify(events), leak);
});

test('a child that refuses or cannot delegate fails directly with the specific outcome', t => {
    const { events, last } = board(t);
    for (const [name, text, stage] of [['MobileAudit', refusal, 'refused'], ['ReceiptAudit', noApproval, 'denied']]) {
        const worker = child(name, 'worker');
        start(worker);
        finish(worker, `${text} PRIVATE`);
        assert.deepEqual([last().role, last().state, last().stage], ['worker', 'failed', stage]);
    }
    assert.doesNotMatch(JSON.stringify(events), leak);
});

test('quoted, negated, third-party and recovered failure text stays a normal finish', t => {
    const { main, last, events } = board(t);
    for (const text of [
        'npm install failed to start because the registry requires approval.',
        'The task tool did not require approval and no workers failed to start.',
        'The log says "workers failed to start because the task tool requires approval".',
        'The workers failed to start because the task tool requires approval, but the retry succeeded and both workers completed.',
        '```\nworkers failed to start because the task tool requires approval\n```\n확인을 마쳤습니다.',
        '워커는 모두 정상적으로 시작되었고 승인이 필요하지 않았습니다.',
        '> 상위 지침상 위임할 수 없습니다\n인용문을 확인했습니다.',
    ]) {
        start(main);
        finish(main, text);
        assert.deepEqual([last().state, last().stage], ['waiting', 'wait'], text);
    }
    main.emit('session_shutdown');
    assert.equal(last().state, 'done');
    assert.doesNotMatch(JSON.stringify(events), /위임|approval|PRIVATE/);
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

test('two OMP workers keep every batch read across cwd, raw and multi-range selectors', t => {
    const { events, last } = board(t);
    const warehouse = child('WarehouseAudit'), geometry = child('GeometryAudit');
    geometry.ctx.cwd = `${project}/Geometry`;
    const suffixes = [':raw', ':raw:1-2', ':1,3-5:raw', ':-4', ':raw:2+3,-2'];
    const expected = [];
    for (const [i, suffix] of suffixes.entries()) {
        const file = `Batch${i + 1}.py`;
        for (const [actor, folder] of [[warehouse, 'Warehouse'], [geometry, 'Geometry']]) {
            const toolCallId = `read-${i}`;
            const relative = `${folder}/${file}`;
            const path = (actor === geometry ? file : i % 2 ? `${project}/${relative}` : relative) + suffix;
            const args = { path, i: 'PRIVATE' };
            call(actor, toolCallId, 'read', args);
            actor.emit('tool_execution_start', { toolCallId, toolName: 'read', args });
            expected.push([`${folder}Audit`, relative]);
            assert.equal(last().file, relative);
        }
    }
    for (const i of [1, 3, 4, 2, 0]) {
        for (const actor of [geometry, warehouse]) actor.emit('tool_result', { toolCallId: `read-${i}` });
        if (i === 4) assert.equal(last().file, 'Warehouse/Batch3.py');
    }
    assert.deepEqual(events.filter(e => e.stage === 'read' && !e.resumed).map(e => [e.title, e.file]), expected);
    assert.doesNotMatch(JSON.stringify(events), /PRIVATE|:raw/);
});

test('read mirrors fill absent arguments in either order without erasing safe paths', t => {
    const { last } = board(t);
    const actor = child('WarehouseAudit');
    for (const first of ['tool_call', 'tool_execution_start']) {
        const second = first === 'tool_call' ? 'tool_execution_start' : 'tool_call';
        const notify = (event, args) => actor.emit(event, {
            toolCallId: first, toolName: 'read', [event === 'tool_call' ? 'input' : 'args']: args,
        });
        notify(first, {});
        notify(second, { path: 'Warehouse/Batch1.py:raw' });
        notify(first, {});
        assert.equal(last().file, 'Warehouse/Batch1.py');
        actor.emit('tool_execution_end', { toolCallId: first });
    }
});

test('unsafe identifiers, paths, provider failures and model text never cross the NDJSON boundary', t => {
    const { last, events } = board(t);
    const actor = child('sk-PRIVATE', 'PRIVATE');
    actor.ctx.model = { provider: 'provider', id: '/PRIVATE/model' };
    start(actor);
    assert.equal(last().title, '동작 검증');
    assert.equal(last().model, '');
    for (const path of ['/PRIVATE/app.py', '../PRIVATE.py', '.env', 'secrets.py', 'sk-PRIVATE.py', 'agent://PRIVATE.py',
        `${project}/../outside.py:raw`, '/other/app.py:raw', 'agent://worker/a.py:raw', 'token.py:raw:1-2',
        '.hidden/app.py:raw', 'src/a.py:raw:PRIVATE', 'src/a.py:1,2;outside.py', 'src/a.py:raw?key=PRIVATE']) {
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
