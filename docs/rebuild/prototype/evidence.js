(function (window) {
    'use strict';

    const cases = [
        { id: 'pass', label: '기본 흐름', group: '실행 결과' },
        { id: 'fail', label: '시험 실패', group: '실행 결과' },
        { id: 'empty', label: '종료 코드 0 · 시험 0건', group: '실행 결과' },
        { id: 'skipped', label: '전부 건너뜀', group: '실행 결과' },
        { id: 'lost', label: '최종 집계 유실', group: '실행 결과' },
        { id: 'timeout', label: '시간 초과', group: '실행 결과' },
        { id: 'missing', label: 'Python 3 없음', group: '준비 확인' },
        { id: 'denied', label: '읽기 권한 거절', group: '준비 확인' },
        { id: 'mixed', label: '필수 도구 누락과 권한 거절', group: '준비 확인' },
        { id: 'changed', label: '승인 직전 파일 변경', group: '실행 검토' },
        { id: 'expired', label: '계획 만료', group: '실행 검토' },
        { id: 'offline', label: '연결 끊김 후 상태 확인', group: '실행 추적' },
    ];

    function inspect(id) {
        const missing = id === 'missing' || id === 'mixed';
        const denied = id === 'denied' || id === 'mixed';
        const checks = [
            {
                label: 'Python 3 실행 파일', source: '이 Mac의 개발 도구',
                value: missing ? '찾지 못함' : 'python3 확인', state: missing ? 'missing' : 'ok',
            },
            {
                label: '시험 범위', source: '선택한 모듈의 파일 목록',
                value: denied ? '읽기 권한이 없어 미확인' : 'test*.py · *_test.py', state: denied ? 'unknown' : 'ok',
            },
            { label: '필요한 환경', value: 'Python 3 · unittest', source: '모듈 선언', state: 'ok' },
        ];
        if (missing) {
            return {
                state: 'blocked', title: 'Python 3 실행 파일을 찾지 못했습니다.', checks,
                description: denied ? '읽기 권한이 없어 시험 범위도 확인하지 못했습니다.' : '이 모듈에는 Python 3가 필요합니다. 실행 파일 위치를 확인하세요.',
            };
        }
        if (denied) {
            return {
                state: 'error', title: '시험 폴더를 읽지 못했습니다.', checks,
                description: '읽기 권한이 없어 어떤 시험 파일이 있는지 알 수 없습니다.',
            };
        }
        return {
            state: 'ready', title: '테스트 명령을 검토할 수 있습니다.', checks,
            description: '아직 실행하지 않았습니다.',
        };
    }

    const adapter = 'python.unittest/1';

    function isCount(value) {
        return Number.isInteger(value) && value >= 0 && value <= 2147483647;
    }

    // 전용 집계의 실행 키와 수치를 대조한다. 일반 출력은 근거로 쓰지 않는다.
    function validFinal(proof) {
        const record = proof.final;
        if (proof.adapter !== adapter || record?.adapter !== adapter || record.v !== 1 || record.kind !== 'final' ||
            !proof.runId || record.runId !== proof.runId || typeof record.scopeComplete !== 'boolean' || !record.counts) {
            return false;
        }
        const { passed, failed, skipped } = record.counts;
        return isCount(record.total) && isCount(passed) && isCount(failed) && isCount(skipped) &&
            passed + failed + skipped === record.total;
    }

    // 09 F04: 진행 중에는 판정을 보류한다. 중단 요청과 실제 종료 원인은 다르다.
    function classify(proof) {
        const { phase, reasonCode } = proof;
        if (phase === 'running' || phase === 'stopping' || phase === 'starting' || phase === 'reserved') return null;
        const ended = proof.terminationConfirmed === true;
        const exitCode = ended && Number.isInteger(proof.exitCode) && proof.exitCode >= 0 && proof.exitCode <= 255
            ? proof.exitCode : null;
        const result = (outcome, title, description, action, counts) => ({
            outcome, title, description, action, exitCode,
            passed: counts?.passed ?? null, failed: counts?.failed ?? null, skipped: counts?.skipped ?? null,
        });
        if (!ended) {
            return result('unknown', '결과 미확인', '실행이 끝났는지 확인하지 못했습니다.', '상태 다시 확인');
        }
        if (reasonCode === 'USER_STOPPED' || reasonCode === 'DEADLINE_STOPPED') {
            const timeout = reasonCode === 'DEADLINE_STOPPED';
            return result(timeout ? 'timedOut' : 'stopped', timeout ? '시간 초과' : '중단됨',
                '종료를 확인했습니다. 실행 중 생긴 변경은 남아 있을 수 있습니다.', '남은 영향 보기');
        }

        const counts = validFinal(proof) ? proof.final.counts : null;
        const noTestsCode = proof.adapter === adapter && exitCode === 5;
        if (counts?.failed > 0 || proof.failureConfirmed === true || (exitCode !== null && exitCode !== 0 && !noTestsCode)) {
            if (counts?.failed > 0) {
                return result('failed', `${counts.failed}건 실패`, '선택한 시험 범위에서 실패를 확인했습니다.', '실패 범위 보기', counts);
            }
            return result('failed', '실행 실패', '실패를 확인했지만 시험 실패 건수는 알 수 없습니다.', '실패 범위 보기');
        }
        if (!counts || !proof.final.scopeComplete || exitCode === null || (noTestsCode && counts.passed > 0)) {
            let description = '종료는 확인했지만 최종 집계를 받지 못했습니다.';
            if (exitCode === null) description = '종료는 확인했지만 종료 원인을 알 수 없습니다.';
            else if (counts && !proof.final.scopeComplete) description = '종료는 확인했지만 선택한 범위를 끝까지 확인하지 못했습니다.';
            else if (proof.final) description = '종료는 확인했지만 최종 집계가 실행 기록과 맞지 않습니다.';
            return result('unknown', '결과 미확인', description, '종료 근거 보기');
        }
        if (counts.passed === 0) {
            const description = counts.skipped === 0
                ? '시험을 한 건도 찾지 못했습니다. 탐색 위치와 파일 이름을 확인하세요.'
                : `시험 ${counts.skipped}건을 모두 건너뛰었습니다. 건너뜀 조건을 확인하세요.`;
            return result('unverified', '검증 안 됨', description, '시험 범위 보기', counts);
        }
        return result('passed', `${counts.passed}건 통과 · ${counts.skipped}건 건너뜀`,
            counts.skipped ? '건너뛴 시험은 검증하지 않았습니다.' : '선택한 시험 범위의 결과입니다.', '실행 범위 보기', counts);
    }

    function finish(id) {
        const proof = { adapter, runId: id, terminationConfirmed: true, exitCode: null };
        const summary = (passed, failed, skipped) => ({
            v: 1, kind: 'final', adapter, runId: id, scopeComplete: true,
            total: passed + failed + skipped, counts: { passed, failed, skipped },
        });
        switch (id) {
            case 'pass':
            case 'offline':
                proof.exitCode = 0;
                proof.final = summary(4, 0, 1);
                break;
            case 'fail':
                proof.exitCode = 1;
                proof.final = summary(3, 1, 1);
                break;
            case 'empty':
                proof.exitCode = 0;
                proof.final = summary(0, 0, 0);
                break;
            case 'skipped':
                proof.exitCode = 0;
                proof.final = summary(0, 0, 3);
                break;
            case 'lost':
                proof.exitCode = 0;
                break;
            case 'timeout':
                proof.reasonCode = 'DEADLINE_STOPPED';
                break;
            case 'stop':
                proof.reasonCode = 'USER_STOPPED';
                break;
            default:
                return null; // 준비 차단이나 계획 무효로 시작하지 않은 경우에는 결과가 없다.
        }
        return classify(proof);
    }

    window.evidence = { cases, inspect, finish, classify };
})(globalThis);
