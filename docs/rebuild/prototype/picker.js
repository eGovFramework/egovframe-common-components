(() => {
  'use strict';

  function project(name, group, folder, branch, modules) {
    return modules.map(module => {
      const id = `${folder}/${module}`;
      return { id, name, group, path: `/Volumes/Example/Work/${id}`, module, branch };
    });
  }

  const projects = [
    project('주문', '개인', 'personal/orders', 'main', ['api', 'web']),
    project('주문', '업무', 'company/orders', 'hotfix', ['api', 'web']),
    project('정산', '업무', 'company/commerce/services/payments/billing', 'main', ['api', 'worker'])
  ];
  const initial = projects[0][0];

  function shortPath(target) {
    const parts = target.id.split('/');
    if (parts.length > 3) parts.splice(1, parts.length - 3, '…');
    return parts.join(' / ');
  }

  function createPicker() {
    const dialog = document.createElement('dialog');
    dialog.className = 'picker';
    dialog.setAttribute('aria-labelledby', 'picker-title');
    dialog.innerHTML = `
      <h2 id="picker-title">프로젝트 열기</h2>
      <p class="picker-note">예시 폴더만 표시합니다. 실제 파일은 읽지 않습니다.</p>
      <label class="picker-search">
        <svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">
          <circle cx="10" cy="10" r="7"/><path d="m15 15 6 6"/>
        </svg>
        <input autofocus autocomplete="off" spellcheck="false" aria-label="이름이나 경로로 찾기" placeholder="이름이나 경로로 찾기">
      </label>
      <div class="picker-list" role="radiogroup" aria-label="프로젝트">
        ${projects.map(([target], index) => `
          <label class="picker-row">
            <input type="radio" name="picker-project" value="${index}">
            <span class="picker-location">
              <strong>${target.name}</strong> <span>${target.group}</span>
              <span class="picker-crumbs"></span>
            </span>
            <span class="picker-branch">
              <svg aria-hidden="true" width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5">
                <circle cx="4" cy="3" r="2"/><circle cx="4" cy="13" r="2"/><circle cx="12" cy="4" r="2"/>
                <path d="M4 5v6m8-5c0 5-8 2-8 5"/>
              </svg>${target.branch}
            </span>
          </label>`).join('')}
      </div>
      <div class="picker-empty" hidden>
        <p role="status">일치하는 프로젝트가 없습니다.</p>
        <button type="button" class="btn picker-reset">검색어 지우기</button>
      </div>
      <div class="picker-detail">
        <div class="picker-modules" role="radiogroup" aria-label="Python 모듈"></div>
        <div class="picker-path" aria-live="polite" aria-atomic="true">
          선택한 폴더의 전체 경로
          <code></code>
        </div>
      </div>
      <div class="picker-actions">
        <button type="button" class="btn picker-cancel">취소</button>
        <button type="button" class="btn primary picker-choose">이 대상 선택</button>
      </div>`;
    document.body.append(dialog);

    const search = dialog.querySelector('.picker-search input');
    const list = dialog.querySelector('.picker-list');
    const rows = Array.from(list.children, label => ({
      label, radio: label.querySelector('input'), crumbs: label.querySelector('.picker-crumbs')
    }));
    const empty = dialog.querySelector('.picker-empty');
    const detail = dialog.querySelector('.picker-detail');
    const modules = dialog.querySelector('.picker-modules');
    const path = dialog.querySelector('.picker-path code');
    const choose = dialog.querySelector('.picker-choose');
    let selected, onChoose;

    function preview(row, target) {
      selected = target;
      row.target = target;
      row.crumbs.textContent = shortPath(target);
      path.innerHTML = target.path.replaceAll('/', '/<wbr>');
    }

    function highlight(row) {
      row.radio.checked = true;
      preview(row, row.target);
      modules.innerHTML = `<span>Python 모듈</span>${row.matches.map((target, index) => `
        <label class="picker-module">
          <input type="radio" name="picker-module" value="${index}" ${target === selected ? 'checked' : ''}>
          ${target.module}
        </label>`).join('')}`;
    }

    function filter() {
      const terms = search.value.normalize().trim().toLowerCase().split(/\s+/);
      let active;
      rows.forEach((row, index) => {
        row.matches = projects[index].filter(target => {
          const text = `${target.name} ${target.group} ${target.path} ${target.branch}`.toLowerCase();
          return terms.every(term => text.includes(term));
        });
        row.label.hidden = row.radio.disabled = !row.matches.length;
        if (row.label.hidden) return;
        row.target = row.matches.includes(selected) ? selected : row.matches[0];
        row.crumbs.textContent = shortPath(row.target);
        if (!active || row.target === selected) active = row;
      });
      list.hidden = detail.hidden = choose.disabled = !active;
      empty.hidden = !!active;
      if (active) highlight(active);
    }

    function commit() {
      if (choose.disabled) return;
      dialog.close();
      onChoose(selected);
    }

    search.addEventListener('input', filter);
    search.addEventListener('keydown', event => {
      if (event.isComposing || choose.disabled || !['ArrowDown', 'ArrowUp'].includes(event.key)) return;
      event.preventDefault();
      const visible = rows.filter(row => !row.label.hidden);
      const current = visible.findIndex(row => row.radio.checked);
      const step = event.key === 'ArrowDown' ? 1 : -1;
      const next = visible[(current + step + visible.length) % visible.length];
      highlight(next);
      next.radio.focus();
    });
    list.addEventListener('change', event => highlight(rows[event.target.value]));
    modules.addEventListener('change', event => {
      const row = rows.find(row => row.radio.checked);
      preview(row, row.matches[event.target.value]);
    });
    dialog.addEventListener('keydown', event => {
      if (event.key !== 'Enter' || event.isComposing || event.target.tagName !== 'INPUT') return;
      event.preventDefault();
      if (!event.repeat) commit();
    });
    dialog.querySelector('.picker-reset').addEventListener('click', () => {
      search.value = '';
      filter();
      search.focus();
    });
    dialog.querySelector('.picker-cancel').addEventListener('click', () => dialog.close());
    choose.addEventListener('click', commit);

    return (currentTarget, callback) => {
      if (dialog.open) return;
      onChoose = callback;
      selected = projects.flat().find(target => target.id === currentTarget?.id) ?? initial;
      search.value = '';
      filter();
      dialog.showModal();
    };
  }

  let show;
  function open(currentTarget, onChoose) {
    show ??= createPicker();
    show(currentTarget, onChoose);
  }

  window.projectPicker = { targets: projects.flat(), open };
})();
