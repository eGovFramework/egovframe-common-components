import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import session from '../../Sources/CLI/relay_session.ts';

const model = { provider: 'openai-codex', id: 'gpt-5' };
const DRAFT = 'd = await commit.draft()';
const COMMIT = 'await d.commit("fix: 합계", ["- 설명"])';

// Real Git repositories and the real extension. Only OMP's commit kernel and the relay CLI are stand-ins.
async function open(t, { permission = 'full', agent = { kind: 'main' }, hasUI = true, tools = ['task', 'eval'] } = {}) {
	const base = realpathSync(mkdtempSync(join(tmpdir(), 'relay commit ')));
	t.after(() => rmSync(base, { recursive: true, force: true }));
	const project = join(base, '합성 저장소'), remote = join(base, 'remote.git'), cli = join(base, 'maru');
	const env = { ...process.env, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' };
	const git = (...args) => execFileSync('/usr/bin/git', ['-C', project, ...args], { encoding: 'utf8', env, stdio: ['ignore', 'pipe', 'pipe'] }).trimEnd();
	execFileSync('/usr/bin/git', ['init', '-q', '--bare', remote], { env });
	execFileSync('/usr/bin/git', ['init', '-q', '-b', 'main', project], { env });
	git('config', 'user.name', 'Sample'); git('config', 'user.email', 'sample@example.invalid');
	git('remote', 'add', 'origin', remote);
	writeFileSync(join(project, 'mixed.txt'), 'one\ntwo\nthree\n');
	writeFileSync(join(project, 'staged.txt'), 'base\n');
	git('add', '.'); git('commit', '-qm', 'first'); git('push', '-q', '-u', 'origin', 'main');
	// User: one line of mixed.txt and a staged file. Agent: another line of mixed.txt.
	writeFileSync(join(project, 'mixed.txt'), 'user\ntwo\nagent\n');
	writeFileSync(join(project, 'staged.txt'), 'user staged\n');
	git('add', 'staged.txt');

	const id = `${model.provider}/${model.id}`;
	const role = { reviewer: 'review', scout: 'scout', task: 'worker' }[agent.name];
	writeFileSync(cli, `#!/bin/sh\ncat >> '${base}/events'; echo >> '${base}/events'\necho '${JSON.stringify({ ok: true, role, allowed: [id], priority: [id], model: id, concurrency: 2, automatic: true, review: false, quiet: true })}'\n`, { mode: 0o700 });
	const handlers = new Map(), notices = [], dialogs = [];
	const ctx = {
		cwd: project, agent, model, hasUI, answer: true,
		models: { current: () => model, list: () => [model] },
		abort() { ctx.aborted = true; }, shutdown() {},
		ui: { notify: text => notices.push(text), confirm: async (title, body) => { dialogs.push(body); await ctx.during?.(); return ctx.answer; } },
	};
	const vars = { MARU_RELAY_PROJECT: project, MARU_RELAY_CLI: cli, MARU_RELAY_ID: 'a'.repeat(32), MARU_RELAY_PERMISSION: permission };
	const saved = Object.fromEntries(Object.keys(vars).map(key => [key, process.env[key]]));
	Object.assign(process.env, vars);
	t.after(() => { for (const key in saved) if (saved[key] === undefined) delete process.env[key]; else process.env[key] = saved[key]; });
	session({ on: (name, callback) => handlers.set(name, callback), setModel() {}, registerCommand() {}, getActiveTools: () => tools });
	const emit = (name, data = {}) => handlers.get(name)(data, ctx);
	await emit('session_start');
	let calls = 0;
	// Runs `effect` only when the extension admits the call, as OMP does.
	const call = async (toolName, input, effect = () => '') => {
		const toolCallId = String(++calls);
		const verdict = await emit('tool_call', { toolName, toolCallId, input });
		if (verdict?.block) return { refused: verdict.reason };
		let text, isError = false;
		try { text = effect(); } catch (error) { isError = true; text = String(error.stderr || error.message); }
		return { ran: true, report: (await emit('tool_result', { toolName, toolCallId, isError, content: [{ type: 'text', text }] }))?.additionalContext };
	};
	const cell = (code, effect) => call('eval', { language: 'py', code }, effect);
	const summary = rows => () => ['HEAD x on main · scope: Main', rows ? 'Selected:' : 'Selected: nothing', ...(rows || []),
		'Unrecorded: 1 path(s)', '  · staged.txt  +1', 'Staged by others: 1 path(s), left staged.'].join('\n');
	const draft = () => cell(DRAFT, summary(['  ◐ mixed.txt  +1 −1 of +2 −2; left out: pre-existing  [Main]']));
	// OMP builds the commit from a private index, so the user's index and files stay put.
	const agentCommit = () => {
		const own = { ...env, GIT_INDEX_FILE: join(base, 'private-index') };
		const run = (args, input) => execFileSync('/usr/bin/git', ['-C', project, ...args], { encoding: 'utf8', env: own, input }).trim();
		run(['read-tree', 'HEAD']);
		run(['update-index', '--cacheinfo', `100644,${run(['hash-object', '-w', '--stdin'], 'one\ntwo\nagent\n')},mixed.txt`]);
		run(['update-ref', 'HEAD', run(['commit-tree', run(['write-tree']), '-p', 'HEAD', '-m', 'fix: 합계'])]);
		git('update-index', '--cacheinfo', `100644,${git('rev-parse', 'HEAD:mixed.txt')},mixed.txt`);
		return 'committed';
	};
	return { base, project, remote, git, ctx, emit, call, cell, draft, summary, agentCommit, notices, dialogs,
		commit: () => cell(COMMIT, agentCommit), push: () => call('bash', { command: 'git push' }, () => git('push', 'origin', 'main')) };
}

test('commits only the approved agent lines, then confirms the remote separately', async t => {
	const s = await open(t);
	const first = s.git('rev-parse', 'HEAD');
	assert.ok((await s.draft()).ran);
	const { report } = await s.commit();
	assert.match(report, /새 커밋 확인 · main .*아직 원격에 푸시하지 않음 · 커밋하지 않은 파일 2개/);
	for (const part of [s.project, 'main', 'fix: 합계', 'mixed.txt']) assert.ok(s.dialogs[0].includes(part), part);
	assert.doesNotMatch(s.dialogs[0], /staged\.txt/);
	assert.equal(s.git('rev-parse', 'HEAD^'), first);
	assert.equal(s.git('show', 'HEAD:mixed.txt'), 'one\ntwo\nagent');
	assert.equal(readFileSync(join(s.project, 'mixed.txt'), 'utf8'), 'user\ntwo\nagent\n');
	assert.equal(s.git('diff', '--cached', '--name-only'), 'staged.txt');
	assert.match((await s.push()).report, /원격 일치 확인 · main .*커밋하지 않은 파일 2개/);
	assert.equal(s.ctx.aborted, undefined);
});

test('cancelling stops commit and push until the next request, and a retry needs a new draft', async t => {
	const s = await open(t);
	const first = s.git('rev-parse', 'HEAD');
	s.ctx.answer = false;
	await s.draft();
	assert.match((await s.commit()).refused, /취소/);
	for (const command of ['git push', 'git -C . commit -am x', 'true && git push origin main']) {
		assert.match((await s.call('bash', { command })).refused, /취소/, command);
	}
	assert.match((await s.draft()).refused, /취소/);
	assert.ok((await s.call('bash', { command: 'git status' })).ran);
	assert.equal(s.git('rev-parse', 'HEAD'), first);
	s.ctx.answer = true;
	await s.emit('before_agent_start', { prompt: '다시 커밋해 줘' });
	assert.match((await s.commit()).refused, /초안을 먼저/);
	await s.draft();
	assert.match((await s.commit()).report, /새 커밋 확인/);
	assert.match((await s.commit()).refused, /초안을 먼저/);
});

test('refuses roles and sessions that may not commit, and says so before work starts', async t => {
	for (const [options, reason] of [
		[{ permission: 'read' }, /읽기 전용.*직접 커밋/],
		[{ agent: { kind: 'sub', name: 'reviewer' } }, /읽기 전용/],
		[{ agent: { kind: 'sub', name: 'scout' } }, /읽기 전용/],
		[{ agent: { kind: 'sub', name: 'task' } }, /주 에이전트/],
		[{ hasUI: false }, /승인 화면이 없어/],
		[{ tools: ['task'] }, /eval 도구가 꺼져/],
	]) {
		const s = await open(t, options);
		assert.match((await s.draft()).refused, reason);
		await s.emit('before_agent_start', { prompt: '변경분을 커밋해 줘' });
		if (!options.agent) assert.match(s.notices.at(-1), reason);
		assert.equal(s.dialogs.length, 0);
	}
	for (const permission of ['full', 'develop', 'ask']) {
		const s = await open(t, { permission });
		assert.ok((await s.draft()).ran, permission);
		assert.match((await s.emit('before_agent_start', { prompt: 'commit 해 줘' })).message.content, /commit\.draft\(\)/);
	}
});

test('never opens general eval, wider scopes or commit overrides', async t => {
	const s = await open(t);
	await s.draft();
	for (const code of [
		'import os', '%load x.py', `${DRAFT}; import os`, `${DRAFT}\nimport os`, 'd = await commit.draft("*")',
		'd = await commit.draft(repo="../other")', 'await d.take("**")', 'await d.only(open("x").read())',
		'await d.commit("x", no_verify=True)', 'await d.commit("x", amend=True)', 'await d.commit("x" + evil())',
		'await d.commit(f"{evil()}")', 'await d.commit("a\\x22")', 'await d.commit("")', `${DRAFT}\n${COMMIT}`, `${COMMIT}\nprint(1)`,
	]) assert.match((await s.cell(code)).refused, /세션 정책/, code);
	assert.match((await s.call('eval', { language: 'js', code: DRAFT })).refused, /세션 정책/);
	assert.equal(s.dialogs.length, 0);
	assert.ok((await s.cell('await d.show("mixed.txt")\nawait d.diff()')).ran);
	assert.ok((await s.cell('await d.only("src/**", \'mixed.txt\')\nawait d.drop("a.txt", "2a")')).ran);
});

test('separates nothing to commit, a moved branch, hook failures and unexpected history', async t => {
	const s = await open(t);
	await s.cell(DRAFT, s.summary());
	assert.match((await s.commit()).refused, /커밋할 변경 없음/);
	await s.draft();
	s.ctx.during = () => s.git('commit', '-q', '--allow-empty', '-m', 'other');
	assert.match((await s.commit()).refused, /바뀌었습니다/);
	s.ctx.during = undefined;
	await s.draft();
	assert.match((await s.cell(COMMIT, () => { throw Error('hook failed'); })).report, /새 커밋 없음 · Git 또는 커밋 훅 오류/);
	await s.draft();
	assert.match((await s.cell(COMMIT, () => { throw Error('Please tell me who you are'); })).report, /새 커밋 없음 · Git 작성자/);
	await s.draft();
	const two = () => { s.git('commit', '-q', '--allow-empty', '-m', 'x'); return s.agentCommit(); };
	assert.match((await s.cell(COMMIT, two)).report, /승인한 커밋 외의 이력 변경/);
	s.git('reset', '-q', '--hard');
	assert.match((await s.draft()).refused, /커밋할 변경 없음/);
	s.git('checkout', '-q', '--detach');
	assert.match((await s.draft()).refused, /분리된 HEAD/);
});

test('separates authentication failure, remote rejection and an unreflected push', async t => {
	const s = await open(t);
	await s.draft();
	await s.commit();
	const fail = text => () => { throw Error(text); };
	const bash = effect => s.call('bash', { command: 'git push origin main' }, effect);
	assert.match((await bash(fail('fatal: Authentication failed for https://example.invalid'))).report, /Git 인증 실패/);
	assert.match((await bash(fail('! [remote rejected] main -> main (protected branch hook declined)'))).report, /원격이 푸시를 거절/);
	assert.match((await bash(() => 'done')).report, /원격 푸시 미반영/);
	s.git('remote', 'set-url', 'origin', join(s.base, 'gone.git'));
	assert.match((await bash(() => 'done')).report, /원격 확인 실패/);
});
