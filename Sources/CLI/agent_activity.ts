import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { homedir } from 'node:os';
import { isAbsolute, relative, resolve } from 'node:path';
import type { Writable } from 'node:stream';
import { fileURLToPath } from 'node:url';
import type { ExtensionAPI, ExtensionContext } from '@oh-my-pi/pi-coding-agent';

type State = 'running' | 'waiting' | 'blocked' | 'done' | 'failed' | 'interrupted';
type Stage = 'start' | 'work' | 'read' | 'search' | 'edit' | 'write' | 'command' | 'ask' | 'delegate' |
    'review' | 'test' | 'wait' | 'finish' | 'error' | 'stop';
type Tool = { stage: Stage; file?: string };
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

function category(prompt: string) {
    if (/검토|리뷰|review|audit/i.test(prompt)) return '변경 사항 검토';
    if (/검증|테스트|test/i.test(prompt)) return '동작 검증';
    if (/오류|수정|fix|bug/i.test(prompt)) return '오류 수정';
    if (/검색|조사|분석|search|explore|research/i.test(prompt)) return '자료 조사';
    if (/구현|추가|implement/i.test(prompt)) return '기능 구현';
    return '프로젝트 작업';
}

function model(provider?: string, id?: string) {
    if (!provider || !id || provider.length + id.length > 159 ||
        !/^[\w-]+$/.test(provider) || !/^[\w-][\w.-]*(?:\/[\w-][\w.-]*)*$/.test(id)) return '';
    const name = `${provider}/${id}`;
    return sensitive.test(name) ? '' : name;
}

function source(project: string, cwd: string, path: unknown) {
    if (typeof path !== 'string' || path.length > 1024 || /(?:^|\/)\.\.(?:\/|$)/.test(path)) return '';
    const file = relative(project, resolve(cwd, path.replace(/:\d+(?:[-+]\d*)?(?::raw)?$/, '')));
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
        return { stage: name === 'ast_edit' ? 'edit' : name, file: source(project, cwd, path) };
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

    send(state: State, stage: Stage, file?: string, usage?: Usage) {
        const { run, id, parent, role, model, title } = this;
        const { stream } = run;
        if (this.closed || !stream.writable) return;
        // Do not let a stuck or disconnected observer hold up OMP or grow an unbounded queue.
        if (stream.writableLength > 256 * 1024) { stream.destroy(); return; }
        this.stage = stage;
        const line = JSON.stringify({ kind: 'omp', run: run.id, id, parent, role, seq: ++this.seq,
            model, title, state, stage, file, ...usage }) + '\n';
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
        this.send(stage === 'wait' ? 'waiting' : 'running', stage, next?.file, usage);
    }

    finishTool(id: string, failed: boolean) {
        if (!this.tools.delete(id)) return; // tool_result and tool_execution_end can describe the same call.
        if (failed) this.send('running', 'error');
        if (!failed || this.tools.size || this.approvals.size) this.show();
    }

    settle(shutdown: boolean) {
        this.tools.clear();
        this.approvals.clear();
        const failed = this.reason === 'error' || (this.stage === 'error' && (!this.reason || this.reason === 'toolUse'));
        const stopped = this.reason === 'aborted' || this.reason === 'length' || (shutdown && this.active);
        if (!shutdown && this.role === 'lead') this.send('waiting', failed ? 'error' : stopped ? 'stop' : 'wait');
        else if (failed) this.send('failed', 'error');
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
        current.model = selected;
        if (!current.name && prompt) current.title = category(prompt);
        current.show();
    }
    pi.on('before_agent_start', (event, ctx) => begin(ctx, event.prompt));
    pi.on('agent_start', (_, ctx) => begin(ctx));
    pi.on('turn_start', (_, ctx) => begin(ctx));
    pi.on('tool_call', (event, ctx) => {
        if (!current) return;
        current.tools.set(event.toolCallId, tool(current.run.project, ctx.cwd, event.toolName, event.input));
        current.show();
    });
    pi.on('tool_execution_start', (event, ctx) => {
        if (!current || current.tools.has(event.toolCallId)) return;
        current.tools.set(event.toolCallId, tool(current.run.project, ctx.cwd, event.toolName, event.args));
        current.show();
    });
    pi.on('tool_result', event => current?.finishTool(event.toolCallId, event.isError));
    pi.on('tool_execution_end', event => current?.finishTool(event.toolCallId, event.isError));
    pi.on('tool_approval_requested', event => {
        current?.approvals.add(event.approvalId);
        current?.show();
    });
    pi.on('tool_approval_resolved', event => {
        if (!current?.approvals.delete(event.approvalId)) return;
        if (event.approved) current.show();
        else if (current.tools.has(event.toolCallId)) current.finishTool(event.toolCallId, true);
        else if (current.approvals.size) current.show();
        else current.send('running', 'error');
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
        if (last?.role === 'assistant') current.reason = last.stopReason;
        current.settle(false);
        if (current.role !== 'lead') current.close();
    });
}

export default function agentActivity(pi: ExtensionAPI) {
    observe(pi, connect);
}
