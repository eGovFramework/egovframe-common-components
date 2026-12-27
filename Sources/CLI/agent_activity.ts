import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { isAbsolute, relative, resolve } from 'node:path';
import type { Writable } from 'node:stream';
import { fileURLToPath } from 'node:url';
import type { ExtensionAPI, ExtensionContext } from '@oh-my-pi/pi-coding-agent';

type State = 'running' | 'waiting' | 'blocked' | 'done' | 'failed' | 'interrupted';
type Stage = 'start' | 'work' | 'read' | 'search' | 'edit' | 'write' | 'command' | 'ask' | 'delegate' |
    'review' | 'test' | 'wait' | 'finish' | 'error' | 'stop' | 'denied' | 'refused' | 'delegation_error';
// Specific outcomes that stay on a row until a new prompt or a successful delegation clears them.
type Failure = 'denied' | 'refused' | 'delegation_error';
// gated: a delegation that asked for approval and was not approved, so nothing actually started.
type Tool = { stage: Stage; file?: string; gated?: boolean; reported?: boolean };
type Usage = { input?: number; output?: number; cost?: number };
type Run = { id: string; project: string; stream: Writable; agents: Map<string, Activity> };

// OMP rebinds the factory to each spawned session, sometimes from a fresh module load.
// Share only within this process, never with a new OMP launched by a shell tool.
const key = Symbol.for('maru.omp.activity');
type Registry = { installed: WeakSet<ExtensionAPI>; root?: Activity };
const host = process as typeof process & { [key]?: Registry };
const registry: Registry = host[key] ??= { installed: new WeakSet<ExtensionAPI>() };
const newId = () => randomUUID().replaceAll('-', '');

function connect(project: string) {
    const env: NodeJS.ProcessEnv = { HOME: homedir() };
    for (const key of ['HERDR_ENV', 'HERDR_SOCKET_PATH', 'HERDR_BIN_PATH', 'HERDR_PANE_ID']) {
        if (process.env[key]) env[key] = process.env[key];
    }
    const bridge = fileURLToPath(new URL('./agent_board.py', import.meta.url));
    const child = spawn('/usr/bin/python3', ['-I', '-B', bridge, 'stream', String(process.pid)], {
        cwd: project, env, stdio: ['pipe', 'ignore', 'ignore'],
    });
    child.on('error', () => child.stdin.destroy());
    child.unref();
    return child.stdin;
}

function role(agent: ExtensionContext['agent']) {
    if (agent.kind === 'main') return 'lead';
    if (/^(review|reviewer|security-reviewer|audit|critic|advisor)$/i.test(agent.name)) return 'review';
    if (/^(scout|explore|research|search)$/i.test(agent.name)) return 'scout';
    return 'worker';
}

const sensitive = /secret|token|credential|passw|private|api.?key|bearer|authorization|cookie|sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|ASIA|AIza|eyJ|[a-f\d]{20}|[a-z\d_]{28}/i;
function workerName(id: string) {
    return id.length <= 32 && !sensitive.test(id) && /^(?:[A-Z][a-z]+(?:[A-Z][a-z]+|\d{1,3})+|\d{1,3}-[A-Za-z]{2,20})$/.test(id) ? id : '';
}

// Same ordered rules as Claude. Empty labels strip negative instructions first.
const titles: [string, RegExp][] = JSON.parse(readFileSync(new URL('./agent_titles.json', import.meta.url), 'utf8'))
    .map(([label, pattern]: [string, string]) => [label, new RegExp(pattern, label ? 'i' : 'gi')]);

function category(prompt: string) {
    let text = prompt.slice(0, 4000);
    for (const [label, rule] of titles) {
        if (!label) text = text.replace(rule, ' ');
        else if (rule.test(text)) return label;
    }
    return '프로젝트 작업';
}

// Only fixed labels leave this function; the text itself is never stored or sent.
const subject = /\b(?:workers?|agents?|subagents?|tasks?|delegat\w*)\b|워커|에이전트|위임|작업 도구/i;
const trouble = /\b(?:fail\w*|cannot|can't|could not|couldn't|unable|denied|rejected|declined|blocked)\b|실패|수 없|못|거부|거절|차단/i;
const refusal = /(?:상위 지침|지침상|정책상|규칙상).{0,120}(?:수 없|불가|거절)|(?:요청하신|요청한) 방식으로는.{0,40}(?:수 없|불가)|\b(?:can't|cannot|unable to|won't|must decline) (?:comply|proceed|delegate|continue)\b.{0,80}\b(?:instructions?|polic\w+|guidelines?)\b/i;
const approval = /\bapprovals?\b.{0,40}\b(?:denied|rejected|declined|unavailable|required)\b|\b(?:requires?|needs?|no|without)\s+(?:interactive\s+)?approval\b|승인.{0,15}(?:거부|거절|필요|불가)/i;
const launch = /\b(?:fail\w* to|could not|couldn't|cannot|can't|unable to) (?:start|spawn|launch|delegate)\b|(?:시작|실행|생성|위임)(?:하지 못|에 실패|할 수 없)/i;
const negated = /\b(?:do|does|did|was|were|is|are|has|have)(?:n't| not)\b|\bno (?:\w+ ){0,2}(?:error|fail\w*|denial|refus\w*)|\b(?:never|none)\b|(?:실패|거부|거절|차단|오류)(?:하지|되지|가 없|는 없)|필요(?:하지|없)/i;
const recovered = /\b(?:succeeded|recovered|resolved|retry worked)\b|재시도.{0,20}(?:성공|완료)|(?:해결|복구)(?:됐|되었|했)|성공적으로/i;

function textOf(value: unknown, depth = 0): string {
    if (typeof value === 'string') return value;
    if (depth > 2 || !value || typeof value !== 'object') return '';
    if (Array.isArray(value)) return value.map(item => textOf(item, depth + 1)).join('\n');
    const { text, content, result } = value as Record<string, unknown>;
    return textOf(text ?? content ?? result, depth + 1);
}

// `tool` means the text is the error of a delegation call, so the subject is already known.
function classify(text: string, tool = false): Failure | undefined {
    // Quoted and code text describes something else; third-party or recovered failures are not this agent's outcome.
    const plain = text.slice(-4000).replace(/```[\s\S]*?(?:```|(?![\s\S]))|`[^`\n]*`|"[^"\n]*"|“[^”\n]*”|「[^」\n]*」|^\s*>.*$/gm, ' ');
    if (recovered.test(plain)) return;
    for (const part of plain.split(/[.!?。\n]+/)) {
        if (negated.test(part)) continue;
        if (refusal.test(part)) return 'refused';
        if (!tool && !(subject.test(part) && trouble.test(part))) continue;
        if (approval.test(part)) return 'denied';
        if (launch.test(part)) return 'delegation_error';
    }
}

function model(provider?: string, id?: string) {
    if (!provider || !id || provider.length + id.length > 159 ||
        !/^[\w-]+$/.test(provider) || !/^[\w-][\w.-]*(?:\/[\w-][\w.-]*)*$/.test(id)) return '';
    const name = `${provider}/${id}`;
    return sensitive.test(name) ? '' : name;
}

// OMP read accepts :raw alone, before or after a range list, including tail ranges.
const range = String.raw`(?:-\d+|L?\d+(?:(?:-|\.\.)(?:L?\d+)?|\+\d+)?)`;
const ranges = `${range}(?:,${range})*`;
const readSelector = new RegExp(`:(?:raw|conflicts|raw:${ranges}|${ranges}(?::raw)?)$`, 'i');

function source(project: string, cwd: string, path: unknown, read: boolean) {
    if (typeof path !== 'string' || path.length > 1024 || /(?:^|\/)\.\.(?:\/|$)/.test(path)) return '';
    const target = read ? path.replace(readSelector, '').replace(/^@(?=\/)/, '') : path;
    if (!target || !isAbsolute(cwd) && !isAbsolute(target)) return '';
    const file = relative(project, resolve(cwd, target));
    return file.length <= 240 && !sensitive.test(file) &&
        /^(?:[\w가-힣-]{1,48}\/){0,12}[\w가-힣-][\w가-힣.-]{0,63}\.(swift|py|[cm]?[jt]sx?|rs|go|java|c|cpp|h|sh|css|html|kt|rb|md|sql|vue|m|mm)$/.test(file) ? file : '';
}

function tool(project: string, cwd: string, name: string, input: unknown): Tool {
    const args = input as { path?: unknown; paths?: unknown; command?: unknown } | undefined;
    switch (name) {
    case 'read': case 'write': case 'edit': case 'ast_edit': {
        const path = name === 'edit' && typeof input === 'string'
            ? /^@@:open ([^\r\n]+)/m.exec(input)?.[1]
            : args?.path ?? (Array.isArray(args?.paths) ? args.paths[0] : undefined);
        return { stage: name === 'ast_edit' ? 'edit' : name, file: source(project, cwd, path, name === 'read') };
    }
    case 'grep': case 'glob': case 'find': case 'web_search': return { stage: 'search' };
    case 'bash':
        if (typeof args?.command === 'string' && /^\s*(?:(?:npm|bun|swift|cargo|go|make) test\b|pytest\b|node --test\b|python3? -m (?:unittest|pytest)\b)/.test(args.command)) return { stage: 'test' };
        return { stage: 'command' };
    case 'eval': return { stage: 'command' };
    case 'task': return { stage: 'delegate' };
    case 'ask': return { stage: 'ask' };
    case 'wait': return { stage: 'wait' };
    default: return { stage: 'work' };
    }
}

class Activity {
    run: Run;
    runtimeId: string;
    id: string;
    parent: string;
    role: ReturnType<typeof role>;
    name: string;
    title: string;
    model: string;
    seq = 0;
    active: boolean;
    stage?: Stage;
    closed = false;
    reason?: string;
    failure?: Failure;
    tools = new Map<string, Tool>();
    approvals = new Set<string>();

    constructor(run: Run, ctx: ExtensionContext) {
        const agent = ctx.agent;
        this.run = run;
        this.runtimeId = agent.id;
        this.role = role(agent);
        this.active = agent.kind === 'sub';
        this.id = this.active ? newId() : run.id;
        this.parent = this.active ? run.agents.get(agent.parentId ?? '')?.id ?? run.id : '';
        this.name = this.active ? workerName(agent.id) : '';
        this.title = this.name;
        this.model = model(ctx.model?.provider, ctx.model?.id);
        run.agents.set(agent.id, this);
        this.send(this.active ? 'running' : 'waiting', 'start');
    }

    send(state: State, stage: Stage, file?: string, usage?: Usage, resumed?: boolean) {
        const { run, id, parent, role, model, title } = this;
        const { stream } = run;
        if (this.closed || !stream.writable) return;
        // Do not let a stuck or disconnected observer hold up OMP or grow an unbounded queue.
        if (stream.writableLength > 256 * 1024) { stream.destroy(); return; }
        this.stage = stage;
        const line = JSON.stringify({ kind: 'omp', run: run.id, id, parent, role, seq: ++this.seq,
            model, title, state, stage, file, resumed, ...usage }) + '\n';
        try { stream.write(line); }
        catch { stream.destroy(); }
    }

    show(usage?: Usage) {
        if (this.approvals.size) return this.send('blocked', 'ask', undefined, usage);
        // A parallel read must not hide an outstanding write or request for input.
        let next: Tool | undefined;
        for (const item of this.tools.values()) {
            if (item.stage === 'ask') return this.send('blocked', 'ask', undefined, usage);
            if (next?.stage !== 'edit' && next?.stage !== 'write') next = item;
        }
        const stage = next?.stage ?? (this.role === 'review' ? 'review' : 'work');
        // Finishing a sibling can surface this same read again. Refresh the
        // live row without pushing another copy into the bounded history.
        this.send(stage === 'wait' ? 'waiting' : 'running', stage, next?.file, usage, next?.reported);
        if (next?.stage === 'read') next.reported = true;
    }

    fail(failure: Failure) {
        this.failure = failure;
        this.send('running', failure);
    }

    // A final answer that reports a refusal or blocked delegation is not a success.
    judge(message: { stopReason?: string; content?: unknown }) {
        if (message.stopReason === 'stop') this.failure = classify(textOf(message.content)) ?? this.failure;
    }

    finishTool(id: string, failed: boolean, result?: unknown) {
        const item = this.tools.get(id);
        if (!item) return; // tool_result and tool_execution_end can describe the same call.
        this.tools.delete(id);
        let outcome: Failure | undefined;
        if (item.stage === 'delegate') {
            // Delegation succeeded only if approval was not withheld and the result does not report a block.
            outcome = item.gated ? 'denied' : classify(textOf(result), failed) ?? (failed ? 'delegation_error' : undefined);
            if (outcome) this.fail(outcome);
            else this.failure = undefined;
        } else if (failed) this.send('running', 'error');
        if (!(failed || outcome) || this.tools.size || this.approvals.size) this.show();
    }

    settle(shutdown: boolean) {
        this.tools.clear();
        this.approvals.clear();
        const error = this.reason === 'error' || (this.stage === 'error' && (!this.reason || this.reason === 'toolUse'));
        const failed: Stage | undefined = this.failure ?? (error ? 'error' : undefined);
        const stopped = this.reason === 'aborted' || this.reason === 'length' || (shutdown && this.active);
        if (!shutdown && this.role === 'lead') this.send('waiting', failed ?? (stopped ? 'stop' : 'wait'));
        else if (failed) this.send('failed', failed);
        else if (stopped) this.send('interrupted', 'stop');
        else this.send('done', 'finish');
        this.active = false;
    }

    close() {
        if (this.closed) return;
        if (this.role === 'lead') {
            for (const child of this.run.agents.values()) if (child !== this) child.close();
            if (registry.root === this) registry.root = undefined;
        }
        if (this.active || this.role === 'lead') this.settle(true);
        this.closed = true;
        this.run.agents.delete(this.runtimeId);
        if (this.role === 'lead') this.run.stream.end();
    }
}

export function observe(pi: ExtensionAPI, open: (project: string) => Writable) {
    if (registry.installed.has(pi)) return;
    registry.installed.add(pi);
    let current: Activity | undefined;
    function start(_: unknown, ctx: ExtensionContext) {
        current?.close();
        current = undefined;
        let run = registry.root?.run;
        if (ctx.agent.kind === 'main') {
            // A reloaded top-level session owns a new run, even if OMP kept its PID.
            registry.root?.close();
            if (!isAbsolute(ctx.cwd)) return;
            try {
                const stream = open(ctx.cwd);
                stream.on('error', () => stream.destroy());
                run = { id: newId(), project: ctx.cwd, stream, agents: new Map() };
            } catch { return; } // A missing bridge or removed project must not veto the session.
        }
        if (!run) return;
        run.agents.get(ctx.agent.id)?.close();
        current = new Activity(run, ctx);
        if (ctx.agent.kind === 'main') registry.root = current;
    }
    pi.on('session_start', start);
    pi.on('session_switch', start);
    pi.on('session_shutdown', () => { current?.close(); current = undefined; });
    function begin(ctx: ExtensionContext, prompt?: string) {
        if (!current) return;
        // A parked worker can revive without a fresh session_start. Its old row is terminal.
        if (current.closed) {
            const run = current.run;
            if (ctx.agent.kind !== 'sub' || registry.root?.run !== run || run.agents.has(ctx.agent.id)) return;
            current = new Activity(run, ctx);
        }
        const selected = model(ctx.model?.provider, ctx.model?.id);
        if (!current.reason && !prompt && (current.stage === 'work' || current.stage === 'review') && selected === current.model) return;
        current.active = true;
        current.reason = undefined;
        if (prompt) current.failure = undefined; // A new user prompt starts over.
        current.model = selected;
        if (!current.name && prompt) current.title = category(prompt);
        current.show();
    }
    pi.on('before_agent_start', (event, ctx) => begin(ctx, event.prompt));
    pi.on('agent_start', (_, ctx) => begin(ctx));
    pi.on('turn_start', (_, ctx) => begin(ctx));
    function startTool(ctx: ExtensionContext, id: string, name: string, input: unknown) {
        if (!current) return;
        // The two notifications share an id. Only enrich an incomplete read;
        // never replace a known path with a partial mirror or reset approval state.
        const previous = current.tools.get(id);
        if (previous && (previous.stage !== 'read' || previous.file || name !== 'read')) return;
        const item = tool(current.run.project, ctx.cwd, name, input);
        if (previous && !item.file) return;
        current.tools.set(id, item);
        current.show();
    }
    pi.on('tool_call', (event, ctx) => startTool(ctx, event.toolCallId, event.toolName, event.input));
    pi.on('tool_execution_start', (event, ctx) => startTool(ctx, event.toolCallId, event.toolName, event.args));
    pi.on('tool_result', event => current?.finishTool(event.toolCallId, event.isError, event.content));
    pi.on('tool_execution_end', event => current?.finishTool(event.toolCallId, event.isError, event.result));
    pi.on('tool_approval_requested', event => {
        if (!current) return;
        current.approvals.add(event.approvalId);
        const item = current.tools.get(event.toolCallId);
        if (item?.stage === 'delegate') item.gated = true;
        current.show();
    });
    pi.on('tool_approval_resolved', event => {
        if (!current?.approvals.delete(event.approvalId)) return;
        const item = current.tools.get(event.toolCallId);
        if (event.approved) {
            if (item) item.gated = false;
            current.show();
        } else if (item) {
            if (item.stage === 'delegate') item.gated = true;
            current.finishTool(event.toolCallId, true);
        } else if (current.approvals.size) current.show();
        else if (current.failure !== 'denied') current.send('running', 'error'); // Already reported with the tool result.
    });
    pi.on('plan_review_requested', event => {
        current?.approvals.add(event.reviewId);
        current?.show();
    });
    pi.on('plan_review_resolved', event => {
        if (current?.approvals.delete(event.reviewId)) current.show();
    });
    pi.on('message_end', ({ message }) => {
        if (!current || message.role !== 'assistant') return;
        current.reason = message.stopReason;
        current.judge(message);
        current.model = model(message.provider, message.model) || current.model;
        const usage = message.usage;
        const count = (n?: number) => typeof n === 'number' && Number.isSafeInteger(n) && n >= 0 ? n : undefined;
        const input = count(usage?.input);
        const cost = usage?.cost?.total;
        current.show({
            input: input === undefined ? undefined : count(input + (count(usage.cacheRead) ?? 0) + (count(usage.cacheWrite) ?? 0)),
            output: count(usage?.output), cost: Number.isFinite(cost) && cost >= 0 ? cost : undefined,
        });
    });
    pi.on('agent_end', event => {
        if (!current) return;
        if (event.willContinue) {
            if (event.awaitingAsyncWork) current.send('waiting', 'wait');
            return;
        }
        const last = event.messages?.findLast(m => m.role === 'assistant');
        if (last?.role === 'assistant') {
            current.reason = last.stopReason;
            current.judge(last);
        }
        current.settle(false);
        if (current.role !== 'lead') current.close();
    });
}

export default function agentActivity(pi: ExtensionAPI) {
    observe(pi, connect);
}
