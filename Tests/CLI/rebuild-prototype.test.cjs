'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
require('../../docs/rebuild/prototype/evidence.js');
const { inspect, finish, classify } = globalThis.evidence;

const run = { runId: 'current', adapter: 'python.unittest/1', terminationConfirmed: true, exitCode: 0 };
const final = {
    v: 1, kind: 'final', runId: run.runId, adapter: run.adapter, scopeComplete: true,
    total: 3, counts: { passed: 2, failed: 0, skipped: 1 },
};
const empty = { ...final, total: 0, counts: { passed: 0, failed: 0, skipped: 0 } };

function counts(result) {
    return [result.passed, result.failed, result.skipped];
}

test('권한 거절은 누락과 다르고, 둘이 겹치면 필수 결함과 미확인 사유를 함께 보여 준다', () => {
    assert.equal(inspect('empty').state, 'ready');
    assert.equal(inspect('missing').state, 'blocked');
    const denied = inspect('denied');
    assert.equal(denied.state, 'error');
    assert.ok(denied.checks.some(check => check.state === 'unknown'));
    assert.ok(!denied.checks.some(check => check.state === 'missing'));
    const mixed = inspect('mixed');
    assert.equal(mixed.state, 'blocked');
    assert.match(mixed.title, /Python 3/);
    assert.match(mixed.description, /권한/);
    assert.ok(mixed.checks.some(check => check.state === 'missing'));
    assert.ok(mixed.checks.some(check => check.state === 'unknown'));
});

test('정상 종료한 시험 0건, 전부 건너뜀, 집계 유실을 구별한다', () => {
    const none = finish('empty');
    assert.equal(none.exitCode, 0);
    assert.equal(none.outcome, 'unverified');
    assert.deepEqual(counts(none), [0, 0, 0]);
    const skipped = finish('skipped');
    assert.equal(skipped.outcome, 'unverified');
    assert.deepEqual(counts(skipped), [0, 0, 3]);
    assert.notEqual(none.description, skipped.description);
    const lost = finish('lost');
    assert.equal(lost.exitCode, 0);
    assert.equal(lost.outcome, 'unknown');
    assert.deepEqual(counts(lost), [null, null, null]);
});

test('연결이 끊기면 판정을 보류하고 종료 대조 후 실제 통과와 건너뜀을 함께 표시한다', () => {
    const unresolved = classify({ ...run, terminationConfirmed: false, final });
    assert.equal(unresolved.outcome, 'unknown');
    assert.equal(unresolved.exitCode, null);
    assert.deepEqual(counts(unresolved), [null, null, null]);
    const reconciled = finish('offline');
    assert.equal(reconciled.outcome, 'passed');
    assert.deepEqual(counts(reconciled), [4, 0, 1]);
    assert.deepEqual(reconciled, finish('pass'));
});

test('요청만으로 중단을 확정하지 않고 실제 종료 원인을 중간 집계보다 우선한다', () => {
    assert.equal(classify({ ...run, phase: 'stopping', terminationConfirmed: false, reasonCode: 'CANCEL_REQUESTED' }), null);
    assert.equal(classify({ ...run, final, reasonCode: 'CANCEL_REQUESTED' }).outcome, 'passed');
    for (const [reasonCode, expected] of [['USER_STOPPED', 'stopped'], ['DEADLINE_STOPPED', 'timedOut']]) {
        const result = classify({ ...run, reasonCode, exitCode: 1, final });
        assert.equal(result.outcome, expected);
        assert.deepEqual(counts(result), [null, null, null]);
    }
});

test('확인된 실패는 종료 0, 범위 누락이나 일반 출력의 성공 문구로 지울 수 없다', () => {
    const failure = { ...final, counts: { passed: 2, failed: 1, skipped: 0 } };
    for (const scopeComplete of [true, false]) {
        const result = classify({ ...run, final: { ...failure, scopeComplete }, stdout: 'OK' });
        assert.equal(result.outcome, 'failed');
        assert.equal(result.failed, 1);
    }
    for (const proof of [{ failureConfirmed: true }, { exitCode: 1 }, { adapter: 'command', exitCode: 5 }]) {
        const result = classify({ ...run, ...proof, stdout: 'OK' });
        assert.equal(result.outcome, 'failed');
        assert.deepEqual(counts(result), [null, null, null]);
    }
});

test('지원 시험기의 종료 5는 완전한 무시험 증거가 있을 때만 검증 안 됨이다', () => {
    const noTests = { ...run, exitCode: 5 };
    assert.equal(classify({ ...noTests, final: empty }).outcome, 'unverified');
    assert.equal(classify({ ...noTests, final: { ...final, counts: { passed: 0, failed: 0, skipped: 3 } } }).outcome, 'unverified');
    assert.equal(classify(noTests).outcome, 'unknown');
    assert.equal(classify({ ...noTests, final }).outcome, 'unknown');
    assert.equal(classify({ ...noTests, final: { ...empty, scopeComplete: false } }).outcome, 'unknown');
});

test('타 실행·손상·부분 집계나 종료 증거 누락으로 통과 또는 빈 시험을 만들지 않는다', () => {
    for (const change of [
        { runId: 'other' }, { adapter: 'other' }, { kind: 'partial' }, { v: 2 }, { scopeComplete: false },
        { total: 4 }, { counts: { passed: 3, failed: -1, skipped: 1 } },
        { counts: { passed: 1.5, failed: 0, skipped: 1.5 } },
        { total: 2147483648, counts: { passed: 2147483648, failed: 0, skipped: 0 } },
    ]) {
        const result = classify({ ...run, final: { ...final, ...change } });
        assert.equal(result.outcome, 'unknown');
        assert.deepEqual(counts(result), [null, null, null]);
    }
    assert.equal(classify({ ...run, exitCode: null, transportError: 1, final }).outcome, 'unknown');
    assert.equal(classify({ ...run, stdout: 'OK' }).outcome, 'unknown');
});
