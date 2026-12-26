"use strict";

const $ = id => document.getElementById(id);
const input = $("text");
const snippets = [
  ["summary", "구조 요약", "이 프로젝트의 구조와 주요 진입점을 요약해 주세요."],
  ["review", "변경 검토", "최근 변경 사항을 검토하고 위험한 부분을 근거와 함께 알려 주세요."],
  ["test", "테스트 제안", "현재 변경 사항에 필요한 테스트와 빠뜨리기 쉬운 예외를 제안해 주세요."],
  ["plan", "계획 작성", "파일을 수정하지 말고 다음 작업의 단계별 계획을 작성해 주세요: "],
];
const states = {idle: "대기 중", done: "완료", working: "작업 중", blocked: "확인 필요"};
const stateLabel = state => states[state] || "상태 미확인";
const threads = new Map();
let projects = [], project, agent, thread, csrf, online = false, predictions = false, busy = "", refreshing;
const ready = () => online && !busy && (agent?.state === "idle" || agent?.state === "done");
const command = text => /^\s*[!/]/m.test(text) || /[\x00-\x09\x0b-\x1f\x7f]/.test(text);

// OMP can spend 120 seconds waiting for a reply. A timeout never retries a POST.
async function api(path, data, request = new AbortController()) {
  const options = {cache: "no-store", mode: "same-origin", redirect: "error", signal: request.signal};
  if (data) Object.assign(options, {
    method: "POST", headers: {"Content-Type": "application/json", "X-Maru-CSRF": csrf},
    body: JSON.stringify(data),
  });
  let response, result;
  const timeout = setTimeout(() => request.abort(), path === "prompt" ? 150000 : path === "start" ? 30000 : 10000);
  try {
    response = await fetch(`/api/${path}`, options);
    result = await response.json();
  } catch {
    if (request.signal.aborted) throw new Error("응답 시간이 초과되었습니다.");
    throw new Error("Mac 연결과 네트워크를 확인하세요.");
  } finally {
    clearTimeout(timeout);
  }
  if (!response.ok || result.error) {
    const error = new Error(result.error || "요청을 처리하지 못했습니다.");
    error.delivery = result.delivery;
    throw error;
  }
  return result;
}

function options(id, items, selected, empty, label) {
  const select = $(id);
  const values = [["", empty], ...items.map(item => [item.id, label(item)])];
  if (select.length !== values.length || values.some(([key, name], i) =>
    select[i].value !== key || select[i].textContent !== name)) {
    select.replaceChildren(...values.map(([key, name]) => new Option(name, key)));
  }
  select.value = selected?.id || "";
  select.title = select.selectedOptions[0]?.textContent || "";
}

function labelDuplicates(items) {
  const seen = new Set(), duplicates = new Set();
  for (const {name} of items) {
    if (seen.has(name)) duplicates.add(name);
    seen.add(name);
  }
  for (const item of items) {
    item.label = duplicates.has(item.name) ? `${item.id.slice(-8)} · ${item.name}` : item.name;
  }
}

function selectTarget(projectId, agentId) {
  project = projects.find(p => p.id === projectId);
  const agents = project?.agents || [];
  agent = agents.find(a => a.id === agentId);
  options("project", projects, project, projects.length ? "선택하세요" : "프로젝트 없음", p => p.label);
  labelDuplicates(agents);
  options("agent", agents, agent, agents.length ? "선택하세요" : project ? "실행 전" : "선택 대기",
    a => `${a.label.replace(/^(.+) · ([0-9a-f]{4})$/, "$2 · $1")} · ${stateLabel(a.state)}`);
  const target = agent ? `전송 대상: ${project.label} → ${agent.label}` : "";
  if ($("target").textContent !== target) $("target").textContent = target;
  const key = agent && JSON.stringify([project.id, agent.id]);
  if (key && !threads.has(key)) threads.set(key, {
    projectId: project.id, messages: document.createElement("div"), draft: "", suggestions: [],
  });
  const next = threads.get(key);
  const changedThread = next !== thread;
  if (changedThread) {
    if (thread) {
      thread.draft = input.value;
      thread.notice = $("notice").textContent;
    }
    thread = next;
    $("messages").replaceChildren(...(thread ? [thread.messages] : []));
    input.readOnly = false;
    input.value = thread?.draft || "";
    $("notice").textContent = thread?.notice || "";
    dismiss();
    $("conversation").scrollTop = $("conversation").scrollHeight;
  }
  render();
  if (changedThread) suggest();
}

function render() {
  const active = ready();
  $("refresh").disabled = Boolean(busy || refreshing);
  $("project").disabled = Boolean(busy) || !projects.length;
  $("agent").disabled = Boolean(busy) || !project?.agents.length;
  $("start").disabled = Boolean(busy) || !online || !project;
  $("memory").disabled = $("start").disabled;
  $("file").disabled = $("snippet").disabled = !active;
  input.disabled = !active && !input.readOnly;
  $("send").disabled = composing || Boolean(refreshing) || !active || !input.value.trim() || command(input.value);
  const remaining = input.maxLength - input.value.length;
  $("remaining").hidden = remaining > 200;
  if (remaining <= 200) $("remaining").textContent = `${remaining}자 남음`;
  if (!active) dismiss();
  const status = busy || (!online ? "연결 끊김 · 새로고침해 주세요" :
    !projects.length ? "개인 프로젝트 없음" : !project ? "프로젝트를 선택하세요" :
    !project.agents.length ? "에이전트를 실행해 주세요" : !agent ? "에이전트를 선택하세요" :
    active ? "대화 가능" : agent.state === "working" ? "작업 중 · 잠시 기다려 주세요" :
    `${stateLabel(agent.state)} · Mac에서 직접 확인해 주세요`);
  const counts = project && online ? `실행 ${project.running}개 · 작업 중 ${project.working}개` : "";
  if ($("activity").textContent !== status) $("activity").textContent = status;
  if ($("counts").textContent !== counts) $("counts").textContent = counts;
  $("status").className = active ? "ready" : busy || agent?.state === "working" ? "" : "blocked";
  $("welcome").hidden = Boolean(thread?.messages.childElementCount);
  if ($("welcome").hidden) return;
  $("title").textContent = project?.label || "프로젝트 대화";
  $("guide").textContent = active ? `${agent.label}에게 무엇을 물어볼까요?` :
    !busy && online && !projects.length ? "Mac에서 개인 프로젝트를 추가한 뒤 새로고침하세요." : status;
  $("examples").hidden = !active || Boolean(input.value);
  const launch = online && project && !project.agents.length;
  $("nextAction").hidden = Boolean(busy || (online && projects.length && !launch));
  $("nextAction").textContent = launch ? "에이전트 실행" : "새로고침";
  $("nextAction").disabled = launch ? $("start").disabled : $("refresh").disabled;
}

function forgetSuggestions(projectId) {
  for (const value of threads.values()) {
    if (projectId !== undefined && value.projectId !== projectId) continue;
    value.suggestions = [];
    value.previous = value.reply = "";
  }
}

function applyState(state, started = false) {
  projects = state.projects.filter(p => p.group === "personal");
  labelDuplicates(projects);
  csrf = state.csrf;
  online = true;
  if (predictions && !state.predictions) {
    if (!token) dismiss(); // Manual @ and / completions are independent.
    forgetSuggestions();
  }
  predictions = state.predictions;
  // Never infer a destination from list order or from a newly appeared agent.
  const current = project && projects.find(p => p.id === project.id && p.name === project.name);
  const retained = !started && agent && current && current.space === project.space &&
    current.agents.find(a => a.id === agent.id && a.name === agent.name && a.kind === agent.kind);
  const lost = !started && ((project && !current) || (agent && !retained));
  const detached = lost && thread && input.value;
  selectTarget(current?.id, retained?.id);
  if (detached) {
    // Let the user copy the draft, never carry it into another conversation.
    input.value = detached;
    input.readOnly = true;
    $("notice").textContent = "전송 대상이 사라졌습니다. 다른 대상을 선택하기 전에 초안을 복사하세요.";
  } else if (lost) $("notice").textContent = "이전 전송 대상이 변경되었습니다. 대상을 다시 선택하세요.";
}

async function refresh(resume = false) {
  if (busy || refreshing || $("launch").open || $("recall").open) return;
  const request = refreshing = new AbortController();
  $("refresh").disabled = $("send").disabled = true;
  const wasReady = ready(), previousThread = thread;
  try {
    const state = await api("state", null, request);
    if (refreshing !== request) return;
    applyState(state);
    if (previousThread?.deliveryNotice && thread !== previousThread) {
      $("notice").textContent = `이전 에이전트 · ${previousThread.deliveryNotice}`;
      previousThread.deliveryNotice = "";
    }
    if ((resume || !wasReady) && ready() && thread === previousThread) suggest();
  } catch {
    if (refreshing === request) {
      online = false;
      if (!projects.length) options("project", [], null, "연결 대기");
    }
  } finally {
    if (refreshing === request) {
      refreshing = null;
      render();
    }
  }
}

function lock(label) {
  refreshing?.abort();
  refreshing = null;
  busy = label;
  $("notice").textContent = "";
  render();
}

$("project").onchange = event => {
  if (busy) return;
  if (!thread) {
    $("notice").textContent = "";
    input.readOnly = false;
    input.value = "";
  }
  selectTarget(event.target.value);
};
$("agent").onchange = event => {
  if (!busy && project && $("project").value === project.id) selectTarget(project.id, event.target.value);
};
$("refresh").onclick = () => refresh();
$("nextAction").onclick = () => $(online && project && !agent ? "start" : "refresh").click();
let memoryRequest;
async function recall(action) {
  memoryRequest?.abort();
  const request = memoryRequest = new AbortController();
  $("toggleMemory").disabled = true;
  $("toggleMemory").textContent = "확인 중…";
  $("toggleMemory").classList.remove("destructive");
  if (action !== "status") {
    // Even if the response is lost, the Mac may have deleted the history.
    forgetSuggestions(project.id);
  }
  $("tasks").replaceChildren();
  $("memoryState").textContent = "작업 기억 확인 중…";
  try {
    const {enabled, items} = await api("memory", {project: project.id, action}, request);
    if (memoryRequest !== request || !$("recall").open) return;
    $("memoryState").textContent = !enabled ? "꺼짐" : !items.length ? "켜짐 · 아직 저장된 작업이 없습니다." :
      "전송 여부가 불확실하면 Mac에서 먼저 확인하세요. 복원은 입력창만 채웁니다.";
    for (const task of items) {
      const button = document.createElement("button");
      const when = new Date(task.at * 1000).toLocaleString("ko-KR", {dateStyle:"short", timeStyle:"short"});
      const meta = document.createElement("span");
      meta.textContent = `${task.state === "pending" ? "완료 미확인" : "다음 추천"} · ${task.agent.slice(-4)} · ${when}`;
      button.append(meta, task.text);
      button.disabled = !ready();
      button.onclick = () => {
        if (input.value && !confirm("작성 중인 내용을 교체할까요?")) return;
        $("recall").close();
        input.value = task.text;
        input.focus();
        changed();
      };
      $("tasks").append(button);
    }
    $("toggleMemory").textContent = enabled ? "끄고 기록 삭제" : "기억 켜기";
    $("toggleMemory").classList.toggle("destructive", enabled);
    $("toggleMemory").disabled = false;
    $("toggleMemory").onclick = () => {
      if (!enabled || confirm("이 프로젝트의 저장된 요청과 추천 이력을 지울까요?")) recall(enabled ? "disable" : "enable");
    };
  } catch (error) {
    if (request === memoryRequest) {
      $("memoryState").textContent = error.message;
      $("toggleMemory").textContent = "다시 확인";
      $("toggleMemory").disabled = false;
      $("toggleMemory").onclick = () => recall("status");
    }
  }
}
$("memory").onclick = () => {
  dismiss();
  refreshing?.abort();
  refreshing = null;
  $("memoryName").textContent = `${project.label} · ${agent?.label || "복원하려면 에이전트를 선택하세요"}`;
  $("recall").showModal();
  recall("status");
};
$("closeRecall").onclick = () => $("recall").close();
$("recall").onclose = () => {
  if ($("recall").open) return;
  memoryRequest?.abort();
  memoryRequest = null;
  $("tasks").replaceChildren();
  render();
  refresh(true);
};
function showPredictionWarning() {
  $("predictionWarning").hidden = $("kind").value !== "omp" || !project.predictions;
}
$("kind").onchange = showPredictionWarning;
$("start").onclick = () => {
  dismiss();
  refreshing?.abort();
  refreshing = null;
  $("destination").textContent = `${project.label} · ${project.permission}`;
  $("permissionWarning").hidden = project.permission !== "전체 허용";
  for (const option of $("kind").querySelectorAll("[data-native]")) {
    option.disabled = project.permission !== "직접 승인";
    if (option.disabled && option.selected) $("kind").value = "omp";
  }
  showPredictionWarning();
  $("launch").showModal();
  $("launch").scrollTop = 0;
};
$("cancel").onclick = () => $("launch").close();
$("launch").onclose = render;
$("confirm").onclick = async () => {
  if (!$("launch").open || busy) return;
  const kind = $("kind").value;
  $("launch").close();
  lock("에이전트 실행 중…");
  try {
    applyState(await api("start", {
      project: project.id, kind, permission: project.permission, predictions: project.predictions,
    }), true);
  } catch (error) {
    $("notice").textContent = `${error.message} 다시 실행하기 전에 Mac에서 실행 여부를 확인하세요.`;
  } finally {
    busy = "";
    render();
    refresh();
  }
};

function message(author, text, mine = false) {
  const article = document.createElement("article");
  if (mine) article.className = "mine";
  const name = document.createElement("div");
  name.className = "author";
  name.textContent = author;
  const bubble = document.createElement("div");
  bubble.className = "bubble";
  bubble.textContent = text;
  article.append(name, bubble);
  thread.messages.append(article);
  $("welcome").hidden = true;
  article.scrollIntoView({block: mine ? "end" : "nearest"});
  return article;
}

async function send() {
  const draft = input.value;
  const text = draft.trim();
  if (composing || refreshing || !ready() || !text || command(draft)) return;
  if ($("project").value !== project.id || $("agent").value !== agent.id) {
    selectTarget();
    $("notice").textContent = "전송하지 않았습니다. 대상을 다시 선택하세요.";
    return;
  }
  lock("답변을 기다리는 중…");
  input.value = "";
  const pending = message("나", text, true);
  thread.deliveryNotice = "";
  thread.reply = "";
  thread.suggestions = [];
  try {
    const result = await api("prompt", {project: project.id, agent: agent.id, text});
    agent.state = result.state;
    if (result.text) message(agent.name, result.text);
    if (predictions && result.state !== "blocked") {
      thread.previous = text.slice(-1200);
      thread.reply = result.text.slice(-1200);
    }
  } catch (error) {
    if (error.delivery === "not_sent") {
      pending.remove();
      input.value = draft;
    } else {
      pending.firstElementChild.textContent = "나 · 전송 여부 미확인";
      agent.state = "unknown";
    }
    thread.deliveryNotice = error.delivery ? error.message :
      `${error.message} 중복 전송하지 말고 Mac의 Herdr에서 처리 여부를 확인하세요.`;
    $("notice").textContent = thread.deliveryNotice;
  } finally {
    busy = "";
    render();
    refresh(true);
    if (ready() && document.activeElement === document.body && matchMedia("(pointer: fine)").matches) input.focus();
  }
}
$("send").onclick = send;

// Only one completion source owns the editor at a time.
let timer, lookup, token, selected = 0, composing = false;
function dismiss() {
  clearTimeout(timer);
  lookup?.abort();
  lookup = token = null;
  $("popup").hidden = $("suggestions").hidden = true;
  input.removeAttribute("aria-activedescendant");
  $("choices").replaceChildren();
  $("suggestions").replaceChildren();
}

// Accepting only fills the editor; sending stays a separate, explicit action.
function accept(value) {
  if (!ready()) return;
  input.value = value;
  dismiss();
  render();
  input.focus();
}
function showSuggestions(values) {
  const draft = input.value;
  const buttons = values.filter(value => value.length > draft.length && value.startsWith(draft) &&
    value.length <= input.maxLength && !command(value)).map(value => {
    const button = document.createElement("button");
    button.textContent = value;
    button.onmousedown = event => event.preventDefault();
    button.onclick = () => accept(value);
    return button;
  });
  if (!buttons.length) return false;
  const key = document.createElement("kbd");
  key.textContent = "Tab";
  buttons[0].append(" ", key);
  $("suggestions").replaceChildren(...buttons);
  $("suggestions").hidden = false;
  return true;
}
function suggest() {
  const draft = input.value;
  if (!predictions || composing || document.hidden || !ready() || token || !thread.reply || draft.length > 200 || command(draft) ||
      input.selectionStart !== draft.length || input.selectionEnd !== draft.length) return;
  clearTimeout(timer);
  lookup?.abort();
  if (thread.suggestions.includes(draft) || showSuggestions(thread.suggestions)) return;
  const body = {project: project.id, agent: agent.id, previous: thread.previous, reply: thread.reply, draft};
  timer = setTimeout(async () => {
    const request = lookup = new AbortController();
    try {
      const {suggestions} = await api("suggest", body, request);
      // Draft edits and agent switches dismiss(), which replaces the current lookup.
      if (lookup !== request || !predictions || !ready() || input.value !== draft ||
          input.selectionStart !== draft.length || input.selectionEnd !== draft.length) return;
      thread.suggestions = suggestions;
      showSuggestions(suggestions);
    } catch { /* Optional local suggestions must not interrupt composition. */ }
  }, 380);
}

function highlight(index) {
  const choices = $("choices").children;
  choices[selected]?.setAttribute("aria-selected", "false");
  selected = (index + choices.length) % choices.length;
  choices[selected].setAttribute("aria-selected", "true");
  input.setAttribute("aria-activedescendant", choices[selected].id);
  choices[selected].scrollIntoView({block: "nearest"});
}
function replace(start, end, value) {
  if (input.value.length - (end - start) + value.length > input.maxLength) {
    dismiss();
    $("notice").textContent = "메시지는 4,000자까지 입력할 수 있습니다.";
    return;
  }
  input.setRangeText(value, start, end, "end");
  input.focus();
  changed();
}
function choices(items) {
  $("hint").textContent = !items.length ? "일치하는 항목이 없습니다" :
    token.file ? "프로젝트 파일 · 경로 삽입" : "로컬 문구 · 선택 후 수정하세요";
  items.forEach(([label, value], index) => {
    const row = document.createElement("div");
    row.id = `choice-${index}`;
    row.setAttribute("role", "option");
    row.textContent = label;
    row.onmousedown = event => event.preventDefault();
    row.onclick = () => replace(token.start, token.end, value);
    $("choices").append(row);
  });
  if (items.length) highlight(0);
}
function complete() {
  dismiss();
  if (composing || !ready() || input.selectionStart !== input.selectionEnd) return;
  const end = input.selectionStart;
  const match = input.value.slice(0, end).match(/(?:^|\s)([@/])([^\s]*)$/);
  if (!match) return suggest();
  const query = match[2];
  token = {file: match[1] === "@", start: end - query.length - 1, end};
  $("popup").hidden = false;
  if (!token.file) {
    choices(snippets.filter(([key, title]) => key.startsWith(query.toLowerCase()) || title.includes(query))
      .map(([key, title, text]) => [`/${key} · ${title}`, text]));
    return;
  }
  $("hint").textContent = "파일 검색 중…";
  const params = new URLSearchParams({project: project.id, q: query});
  timer = setTimeout(async () => {
    const request = lookup = new AbortController();
    try {
      const {files} = await api(`files?${params}`, null, request);
      if (request !== lookup) return;
      if (input.selectionStart !== end || input.selectionEnd !== end) return dismiss();
      choices(files.map(path => [path, `@${path} `]));
    } catch (error) {
      if (request === lookup) $("hint").textContent = error.message;
    }
  }, 160);
}
function changed() {
  if (thread) thread.deliveryNotice = "";
  $("notice").textContent = command(input.value) && !/^\s*\/\S*$/.test(input.value) ?
    "명령은 전송할 수 없습니다. 일반 문장으로 입력하세요." : "";
  render();
  complete();
}
function trigger(symbol) {
  const before = input.value.slice(0, input.selectionStart);
  replace(input.selectionStart, input.selectionEnd, (/\S$/.test(before) ? " " : "") + symbol);
}
$("file").onclick = () => trigger("@");
$("snippet").onclick = () => trigger("/");
$("examples").querySelectorAll("button").forEach((button, index) => {
  const [, title, text] = snippets[index];
  button.append(title);
  button.title = text;
  button.setAttribute("aria-label", `${title} 문구 입력`);
  button.onclick = () => replace(0, 0, text);
});
input.addEventListener("compositionstart", () => {
  composing = true;
  $("send").disabled = true;
  dismiss();
});
input.oninput = event => {
  if (composing || event.isComposing) render();
  else changed();
};
input.addEventListener("compositionend", () => {
  composing = false;
  changed();
});
input.onclick = complete;
document.addEventListener("pointerdown", event => {
  if (!event.target.closest(".composer")) dismiss();
});
input.onkeydown = event => {
  if (composing || event.isComposing || event.keyCode === 229) return;
  const key = event.key;
  const rows = $("choices").children;
  if (key === "Escape") dismiss();
  else if (rows.length && (key === "ArrowUp" || key === "ArrowDown")) {
    event.preventDefault();
    highlight(selected + (key === "ArrowDown" ? 1 : -1));
  } else if (rows.length && !event.shiftKey && (key === "Tab" || key === "Enter")) {
    event.preventDefault();
    rows[selected].click();
  } else if (key === "Tab" && !event.shiftKey && !$("suggestions").hidden) {
    event.preventDefault();
    $("suggestions").firstElementChild.click();
  } else if (key === "Enter" && !event.shiftKey &&
             (event.ctrlKey || event.metaKey || matchMedia("(pointer: fine)").matches)) {
    event.preventDefault();
    if (!token && !event.repeat) send();
  } else if (["ArrowLeft", "ArrowRight", "Home", "End", "ArrowUp", "ArrowDown"].includes(key)) dismiss();
};

document.addEventListener("visibilitychange", () => {
  if (document.hidden) {
    dismiss();
    refreshing?.abort();
    refreshing = null;
  } else refresh(true);
});
// Safari's software keyboard shrinks the visual viewport, not the layout viewport.
if (window.visualViewport) {
  const fitKeyboard = () => {
    const {height, scale} = window.visualViewport;
    document.body.style.setProperty("--viewport", scale === 1 ? `${height}px` : "");
  };
  window.visualViewport.addEventListener("resize", fitKeyboard);
  fitKeyboard();
}
setInterval(() => { if (!document.hidden) refresh(); }, 12000);
refresh();
if ("serviceWorker" in navigator) navigator.serviceWorker.register("/sw.js").catch(() => {
  $("notice").textContent = "앱 등록에 실패했습니다. 브라우저에서 계속 사용할 수 있습니다.";
});
