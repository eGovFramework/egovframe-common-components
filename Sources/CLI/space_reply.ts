import { createHash } from 'node:crypto';
import { lstatSync } from 'node:fs';
import { createConnection } from 'node:net';
import type { ExtensionAPI, ExtensionContext } from '@oh-my-pi/pi-coding-agent';
import agentActivity from './agent_activity.ts';

// Only the requesting MARU process listens. No transcripts or prompts on disk.
export default function (pi: ExtensionAPI) {
    agentActivity(pi);
    const parent = `/private/tmp/maru-omp-${process.pid}`;
    let socket = '';
    // The mobile receipt authorizes the launch selector, not a later /model change.
    const expected = process.argv[process.argv.indexOf('--model') + 1];
    function matches(ctx: ExtensionContext) {
        if (ctx.model && `${ctx.model.provider}/${ctx.model.id}` === expected) return true;
        ctx.abort();
        ctx.ui.notify('시작 모델이 변경되었습니다. 워크벤치에서 OMP를 다시 시작하세요.', 'error');
        return false;
    }
    pi.on('before_provider_request', (_event, ctx) => {
        if (!matches(ctx)) return {};
    });
    pi.on('before_subagent_spawn', (_event, ctx) => {
        if (!matches(ctx)) return {block:true, reason:'시작 모델을 확인하세요.'};
        return {model:[expected]};
    });
    // Keep the completion channel in read mode; --no-tools would also disable this extension.
    if (process.argv.includes('--tools') && process.argv.includes('read,grep,glob')) {
        pi.on('tool_call', event => {
            if (!['read','grep','glob'].includes(event.toolName)) return {block:true, reason:'읽기 전용 세션입니다.'};
        });
    }
    pi.on('before_agent_start', (event, ctx) => {
        socket = '';
        if (!matches(ctx)) return;
        try {
            const info = lstatSync(parent);
            if (info.isDirectory() && info.uid === process.getuid?.() && !(info.mode & 0o077)) {
                const hash = createHash('sha256').update(event.prompt.normalize('NFC')).digest('hex');
                const path = `${parent}/${hash.slice(0,32)}`;
                if (lstatSync(path).isSocket()) socket = path;
            }
        } catch { /* A local turn has no mobile listener. */ }
    });
    pi.on('agent_end', event => {
        if (!socket || event.willContinue) return;
        const answer = event.messages.filter(m => m.role === 'assistant').at(-1);
        const text = answer?.role === 'assistant' && answer.stopReason === 'stop'
            ? answer.content.map(c => c.type === 'text' ? c.text : '').join('').trim() : '';
        const stream = createConnection(socket);
        socket = '';
        stream.on('error', () => stream.destroy());
        stream.setTimeout(2000, () => stream.destroy());
        stream.end(JSON.stringify({text:text.slice(0,16000)}));
    });
}
