(() => {
  'use strict';
  const { targets, open } = window.projectPicker;
  const { cases, inspect, finish } = window.evidence;
  const $ = selector => document.querySelector(selector);
  const example = $('#example');
  const sheet = $('#sheet');
  const paths = {
    folder: 'M3 6a2 2 0 0 1 2-2h5l2 3h7a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2ZM3 10h18',
    mac: 'M3 4h18v13H3ZM8 21h8m-4-4v4',
    branch: 'M6 3v12m0 0a3 3 0 1 1-.1 0M18 3a3 3 0 1 1-.1 0M18 9q0 7-9 9',
    search: 'M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 0 1 15 0ZM16 16l5 5',
    arrow: 'M4 12h16m-6-6 6 6-6 6',
    check: 'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0Zm-15 0 3 3 7-7',
    clock: 'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0ZM12 7v5l3 2',
    lock: 'M5 10h14v11H5Zm3 0V7a4 4 0 0 1 8 0v3m-4 5v2',
    code: 'm7 6-6 6 6 6m10-12 6 6-6 6M14 4l-4 16',
    alert: 'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0ZM12 7v6m0 4v.1',
    spin: 'M22 12a10 10 0 1 1-10-10',
    play: 'M6 4v16l14-8Z', stop: 'M5 5h14v14H5Z',
  };
  const icon = name => `<svg class="icon ${name === 'spin' ? 'spinner' : ''}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${paths[name]}"/></svg>`;
  const button = (action, label, css = 'btn primary') => `<button type="button" class="${css}" data-do="${action}">${label}</button>`;
  const clock = time => new Date(time).toLocaleTimeString('ko-KR', { hour12: false });
  const byId = id => targets.find(t => t.id === id);
  const nameOf = t => `${t.name} ${t.module.toUpperCase()}`;
  const pathMarkup = path => path.replaceAll('/', '/<wbr>');
  const heading = title => `<h2 tabindex="-1" id="question">${title}</h2>`;
  const pill = (label, glyph, tone = '') => `<span class="pill ${tone}">${icon(glyph)}${label}</span>`;
  const top = (status, note = '') => `<div class="meta">${status}<span class="time">${note}</span></div>`;
  const outcomes = { passed: '통과', failed: '실패', unverified: '검증 안 됨', unknown: '결과 미확인', stopped: '중단됨', timedOut: '시간 초과' };
  const key = 'maru-ux:sheet:1';
  const blank = () => ({ target: null, scenario: 'pass', recent: [], past: [], run: null });
  const knownCase = id => cases.some(c => c.id === id);
  function restore() {
    let saved;
    try { saved = JSON.parse(sessionStorage.getItem(key)); }
    catch (error) {
      if (error instanceof SyntaxError || error.name === 'SecurityError') return blank();
      throw error;
    }
    const validRun = run => run && byId(run.target) && finish(run.scenario) &&
      Number.isSafeInteger(run.number) && Number.isSafeInteger(run.start) && Number.isSafeInteger(run.end);
    if (!saved || !knownCase(saved.scenario) || (saved.target && !byId(saved.target)) ||
        !Array.isArray(saved.recent) || !Array.isArray(saved.past) || !saved.past.every(validRun) ||
        (saved.run && !validRun(saved.run))) return blank();
    return saved;
  }
  const model = restore();
  let target = byId(model.target);
  let view = !target ? 'start' : model.run?.target === target.id ? 'reconnect' : 'idle';
  let timer, checkedAt, plan, result, reason;
  function save() {
    try { sessionStorage.setItem(key, JSON.stringify(model)); }
    catch (error) {
      if (!['SecurityError', 'QuotaExceededError'].includes(error.name)) throw error;
      $('.simulation').textContent = '모의 실험 · 새로고침 시 기록 소실';
    }
  }

  for (const group of new Set(cases.map(item => item.group))) {
    const optgroup = document.createElement('optgroup');
    optgroup.label = group;
    for (const item of cases.filter(c => c.group === group)) optgroup.append(new Option(item.label, item.id));
    example.append(optgroup);
  }

  function renderTarget() {
    $('#target').innerHTML = target ? `<div class="project"><div>
      <p class="location">${icon('mac')} 이 Mac <span class="divider">/</span> ${target.group} <span class="divider">/</span> ${target.name}</p>
      <div class="project-title"><h1>${nameOf(target)} 테스트</h1><span class="branch">${icon('branch')}${target.branch}</span></div>
      <p class="mono path">${pathMarkup(target.path)}</p></div>
      ${button('open', `${icon('folder')}프로젝트 열기 <kbd>⌘O</kbd>`, 'btn')}</div>` : '';
    const other = model.run && byId(model.run.target);
    $('#other').innerHTML = other && other !== target ? `<div class="other-run"><div><b>${other.group} / ${nameOf(other)}</b> · 기존 실행 확인 필요<br><code>${pathMarkup(other.path)}</code></div>${button('return', '기존 실행으로 돌아가기', 'btn')}</div>` : '';
    example.value = model.scenario;
    example.disabled = $('#restart').disabled = Boolean(model.run);
  }

  function hero() {
    const first = !target;
    const headline = first ? '어느 프로젝트를 확인할까요?' : '테스트를 실행할 수 있을까요?';
    const intro = first ? '프로젝트와 모듈을 고르면 필요한 조건을 알려드립니다.<br>명령은 직접 승인한 뒤에만 실행됩니다.' : '선택한 모듈에 필요한 도구와 시험 범위를 확인합니다.<br>프로젝트 코드는 실행하지 않습니다.';
    const action = first ? button('open', `${icon('folder')}프로젝트 열기 <kbd>⌘O</kbd>`) : button('inspect', `${icon('search')}준비 확인`);
    const content = `<div class="body inspect"><div class="inspect-copy">
      ${first ? pill('로컬 프로젝트', 'mac') : pill('미확인', 'clock')}
      ${heading(headline)}<p class="lead">${intro}</p><div class="actions">${action}</div></div>
      <img src="inspect.svg" width="340" height="260" alt=""></div>`;
    if (first) return content;
    return content + `<div class="strip"><strong>확인할 항목</strong><span>${icon('code')}Python 환경</span><span>${icon('folder')}테스트 파일</span><span>${icon('lock')}읽기 권한</span></div>`;
  }

  function preparation() {
    const report = inspect(model.scenario);
    const ready = report.state === 'ready';
    const status = { ready: '준비됨', blocked: '준비 불가', error: '확인 실패' }[report.state];
    const items = report.checks.map(item => `<li>
      <span class="check-label ${item.state === 'ok' ? '' : 'problem'}">${icon(item.state === 'ok' ? 'check' : 'alert')}${item.label}</span>
      <span>${item.value}</span><span class="caption">${item.source}</span></li>`).join('');
    const next = ready && !model.run ? button('review', `실행 내용 보기 ${icon('arrow')}`) : '';
    return `${top(pill(status, ready ? 'code' : 'alert', ready ? '' : 'warn'), `${clock(checkedAt)} 확인 · 읽기 전용`)}
      ${heading(report.title)}<p class="lead">${report.description}</p>
      <ul class="checks" aria-label="필수 조건과 출처">${items}</ul>
      ${model.run ? '<p class="notice">기존 실행의 종료부터 확인하세요. 새 명령을 시작할 수 없습니다.</p>' : ''}
      <div class="actions">${next}${button('inspect', '다시 확인', next ? 'link' : 'btn')}</div>`;
  }

  function review() {
    const args = ['-I','-S','-B','-X','pycache_prefix=/dev/null','/Applications/MARU WorkBench.app/Contents/Resources/sheet_unittest.py'];
    const expires = plan.scenario === 'expired' ? '5분 경과 예시 · 시간 단축' : `${clock(plan.issued + 300000)} 전에 승인`;
    return `${top(pill('실행 검토', 'lock'), `미실행 · ${expires}`)}
      ${heading(`${nameOf(target)}에서 명령 하나를 실행할까요?`)}
      <dl class="info">
        <dt>작업 폴더</dt><dd><code>${pathMarkup(target.path)}</code></dd>
        <dt>실행 파일</dt><dd><code>${pathMarkup('/Library/Developer/CommandLineTools/usr/bin/python3')}</code></dd>
        <dt>인수 · 순서대로</dt><dd><ol class="argv">${args.map(s => `<li><code>${pathMarkup(s)}</code></li>`).join('')}</ol></dd>
        <dt>시험 범위</dt><dd>${target.module} 모듈 · <code>test*.py</code>, <code>*_test.py</code></dd>
        <dt>근거</dt><dd>모듈 선언과 Python 3 확인 · unittest</dd>
        <dt>사전 작업</dt><dd>없음 · 실행 한도 5분</dd>
      </dl>
      <div class="risk"><strong>${icon('alert')}내 계정으로 프로젝트 코드를 실행합니다.</strong><br>파일을 바꾸거나 네트워크에 접속할 수 있습니다. 신뢰하지 않는 폴더라면 취소하세요.</div>
      <div class="actions end"><span class="caption">모의 실험 · 실제 실행 없음</span>${button('cancel', '취소', 'btn')}${button('approve', `${icon('play')}이 명령 한 번 실행`)}</div>`;
  }

  function progress() {
    const active = model.run;
    const [status,title,text] = {
      running: ['실행 중', `${nameOf(target)} 테스트를 실행하고 있습니다.`, '중단을 요청해도 이미 생긴 변경은 남을 수 있습니다.'],
      stopping: ['중단 확인 중', '중단을 요청했습니다.', '아직 종료가 확인되지 않았습니다. 남은 작업을 확인하고 있습니다.'],
      reconnect: ['결과 미확인', '기존 실행을 먼저 확인하세요.', '아직 실행 중일 수 있습니다. 상태를 조회해도 새 명령을 시작하지 않습니다.'],
    }[view];
    const waiting = view === 'reconnect';
    const action = view === 'running' ? button('stop', `${icon('stop')}중단 요청`, 'btn danger') : button('status', '상태 다시 확인');
    return `${top(pill(status, waiting ? 'alert' : 'spin', waiting ? 'warn' : ''), `${clock(active.start)} 시작`)}
      ${heading(title)}<p class="lead">${text}</p>
      <div class="actions">${action}<span class="caption">모의 실행 #${active.number} · 실제 변경 없음</span></div>`;
  }

  function completed() {
    const proof = finish(result.scenario);
    const {outcome, passed, failed, skipped, exitCode} = proof;
    const good = outcome === 'passed';
    const tone = good ? 'good' : outcome === 'failed' ? 'bad' : 'warn';
    const count = n => n === null ? '미확인' : `${n}건`;
    const title = outcome === 'unverified' ? (skipped ? '모든 테스트를 건너뛰었습니다.' : '실행된 테스트가 없습니다.') : proof.title;
    const advice = {
      failed: '선택한 모듈에서 한 건이 실패했습니다. 이 집계만으로 원인이나 실패한 파일은 알 수 없습니다.',
      unverified: skipped ? '건너뜀으로 표시된 시험의 실행 조건을 확인하세요.' : '시험이 있는 폴더와 파일 이름이 위 규칙에 맞는지 확인하세요.',
      unknown: '종료 코드 0은 명령의 종료값입니다. 집계가 없어 통과나 실패 건수를 판단할 수 없습니다.',
      stopped: '변경된 파일과 남은 작업을 직접 확인하세요. 중단은 원상 복구가 아닙니다.',
      timedOut: '실행 한도 5분에 도달한 상황입니다. 변경된 파일과 남은 작업을 확인하세요.',
      passed: '건너뛴 시험과 다른 모듈은 통과 범위에 포함되지 않습니다.',
    }[outcome];
    return `${top(pill(outcomes[outcome], good ? 'check' : 'alert', tone), `이번 실행 #${result.number} · ${clock(result.end)} 종료`)}
      ${heading(title)}<p class="lead">${proof.description}</p>
      <dl class="stats"><div><dt>통과</dt><dd>${count(passed)}</dd></div><div><dt>실패</dt><dd>${count(failed)}</dd></div><div><dt>건너뜀</dt><dd>${count(skipped)}</dd></div></dl>
      <div class="actions"><button type="button" class="btn primary" data-do="detail" aria-controls="proof" aria-expanded="false">${proof.action}</button>${button('inspect', '다시 확인', 'link')}</div>
      <div id="proof" class="evidence" hidden><dl class="info"><dt>작업 폴더</dt><dd><code>${pathMarkup(target.path)}</code></dd>
        <dt>시험 범위</dt><dd><code>test*.py, *_test.py</code> · unittest</dd>
        <dt>모의 실행</dt><dd>${clock(result.start)} 시작 → ${clock(result.end)} 종료</dd>
        <dt>종료 코드</dt><dd>${exitCode ?? '미확인'}</dd></dl><p>${advice}</p></div>`;
  }

  function panel() {
    if (view === 'start' || view === 'idle') return hero();
    if (view === 'checking') return `${pill('확인 중','spin')}${heading('모듈의 실행 조건을 읽고 있습니다.')}
      <p class="lead">아직 코드를 실행하지 않았습니다.</p><div class="actions">${button('cancelCheck', '확인 취소', 'btn')}</div>`;
    if (view === 'checked') return preparation();
    if (view === 'review') return review();
    if (view === 'invalid') return `${pill(model.scenario === 'changed' ? '파일 변경' : '검토 만료','alert','warn')}${heading('실행하지 않았습니다.')}
      <p class="lead">${reason} 이전 승인은 사용할 수 없습니다.</p><div class="actions">${button('inspect', '다시 확인')}</div>`;
    if (view === 'done') return completed();
    return progress();
  }

  function renderPast() {
    const records = model.past.filter(r => r.target === target?.id && r !== result);
    const recent = model.recent.map(byId).filter(t => t && t !== target);
    const row = t => `<div class="past-row"><div><strong>${t.group} / ${nameOf(t)}</strong> · ${t.branch}<code>${pathMarkup(t.path)}</code></div>
      <div><button class="link" data-do="choose" data-id="${t.id}" aria-label="${t.group} ${nameOf(t)} 열기">열기</button>
      ${model.recent.includes(t.id) ? `<button class="link" data-do="forget" data-id="${t.id}">잊기</button>` : ''}</div></div>`;
    let html = '';
    if (records.length) html += `<details><summary>이전 결과 <span>${records.length}건 · 현재 판단에 사용하지 않음</span></summary>
      ${records.map(r => `<div class="past-row"><div>모의 실행 #${r.number} · ${clock(r.end)}<code>${pathMarkup(target.path)}</code></div>이전 판정: ${outcomes[finish(r.scenario).outcome]}</div>`).join('')}</details>`;
    if (recent.length) html += `<details><summary>최근 프로젝트 <span>${recent.length}개</span></summary>${recent.map(row).join('')}</details>`;
    if (!target) html += `<section class="samples"><h3>예시 폴더 바로 열기</h3>${targets.filter(t => t.module === 'api' && t.name === '주문').map(row).join('')}</section>`;
    $('#past').innerHTML = html;
  }

  function show(next, focus = '#question') {
    clearTimeout(timer);
    view = next;
    if (view !== 'review') plan = null;
    if (view !== 'done') result = null;
    renderTarget();
    const content = panel();
    sheet.innerHTML = ['start','idle'].includes(view) ? content : `<div class="body">${content}</div>`;
    renderPast();
    if (focus && !$('dialog[open]')) {
      $(focus).focus({ preventScroll: true });
      const bounds = sheet.getBoundingClientRect();
      if (bounds.top < 0 || bounds.bottom > window.innerHeight) {
        sheet.scrollIntoView({ block: bounds.height > window.innerHeight ? 'start' : 'nearest' });
      }
      if (focus !== '#question') $('#announce').textContent = $('#question').textContent;
    }
  }

  function choose(t) {
    target = t;
    model.target = t.id;
    model.recent = [t.id, ...model.recent.filter(id => id !== t.id)];
    save();
    show(model.run?.target === t.id ? 'reconnect' : 'idle');
  }

  function prepare() {
    // A one-time file change or expiration invalidates only the original plan.
    if (view === 'invalid' && ['changed', 'expired'].includes(model.scenario)) {
      model.scenario = 'pass';
      save();
    }
    show('checking');
    timer = setTimeout(() => {
      checkedAt = Date.now();
      show('checked');
    }, 950);
  }

  function invalidate() {
    reason = model.scenario === 'changed' ? '검토 중 파일이 변경됐습니다.' : '계획 발행 후 5분이 지났습니다.';
    show('invalid');
  }

  function beginReview() {
    if (view !== 'checked' || model.run || inspect(model.scenario).state !== 'ready') return;
    plan = { issued: Date.now(), since: performance.now(), target, scenario: model.scenario };
    show('review', '[data-do="cancel"]');
    timer = setTimeout(invalidate, ['changed','expired'].includes(plan.scenario) ? 2500 : 300000);
  }

  function approve() {
    if (!plan || model.run || plan.target !== target || model.scenario !== plan.scenario) return;
    if (['changed','expired'].includes(plan.scenario) || Date.now() - plan.issued >= 300000 || performance.now() - plan.since >= 300000) return invalidate();
    const start = Date.now();
    model.run = { target: target.id, scenario: plan.scenario, start, end: start + 4600, number: (model.past[0]?.number ?? 0) + 1 };
    save();
    show('running');
    timer = setTimeout(() => model.run.scenario === 'offline' ? show('reconnect') : status(), 4600);
  }

  function status() {
    const run = model.run;
    const wait = run.end - Date.now();
    if (wait > 0) {
      show(run.scenario === 'stop' ? 'stopping' : 'running');
      timer = setTimeout(status, wait);
      return;
    }
    result = run;
    model.past.unshift(run);
    model.past.length = Math.min(12, model.past.length);
    model.run = null;
    save();
    show('done');
  }

  function stop() {
    const run = model.run;
    if (Date.now() < run.end) {
      run.scenario = 'stop';
      run.end = Date.now() + 1400;
      save();
    }
    status();
  }

  const actions = {
    open: () => open(target, choose),
    choose: b => choose(byId(b.dataset.id)),
    forget: b => {
      model.recent = model.recent.filter(id => id !== b.dataset.id);
      save();
      renderPast();
      $('#announce').textContent = '최근 목록에서만 지웠습니다. 폴더와 실행 기록은 그대로입니다.';
      $('[data-do="open"]').focus();
    },
    return: () => choose(byId(model.run.target)),
    inspect: prepare,
    cancelCheck: () => show('idle', '[data-do="inspect"]'),
    review: beginReview,
    cancel: () => show('checked', '[data-do="review"]'),
    approve, status, stop,
    detail: b => {
      const proof = $('#proof');
      proof.hidden = !proof.hidden;
      b.setAttribute('aria-expanded', String(!proof.hidden));
      b.textContent = proof.hidden ? finish(result.scenario).action : '근거 접기';
      if (!proof.hidden) proof.scrollIntoView({ block: 'nearest' });
    },
  };
  document.addEventListener('click', event => {
    const b = event.target.closest('[data-do]');
    if (!b || b.disabled || (b.dataset.do === 'approve' && event.detail > 1)) return;
    actions[b.dataset.do](b);
  });
  document.addEventListener('keydown', event => {
    if (event.isComposing || $('dialog[open]')) return;
    if (event.key === 'Enter' && (event.repeat || event.target.dataset.do === 'approve')) event.preventDefault();
    if (event.key === 'Escape' && view === 'review' && event.target !== example) actions.cancel();
    if (event.metaKey && event.key.toLowerCase() === 'o') {
      event.preventDefault();
      actions.open();
    }
  });
  example.addEventListener('change', () => {
    model.scenario = example.value;
    save();
    show(target ? 'idle' : 'start');
  });
  $('#restart').addEventListener('click', () => {
    Object.assign(model, blank());
    target = undefined;
    save();
    show('start');
  });
  window.addEventListener('pageshow', event => {
    if (event.persisted) {
      Object.assign(model, restore());
      target = byId(model.target);
      show(!target ? 'start' : model.run?.target === target.id ? 'reconnect' : 'idle');
    }
  });
  show(view, null);
})();
