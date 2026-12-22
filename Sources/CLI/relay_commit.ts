// Selective commits for managed sessions. OMP attributes the lines; this gate admits only its
// commit calls, asks the user, and reports what Git actually did.
import { execFile } from "node:child_process";
import type { ExtensionContext } from "@oh-my-pi/pi-coding-agent";

type State = { root: string; branch: string; head: string };
type Call = { kind: "select" | "show" | "commit" | "push"; message?: string };
type Result = { toolCallId: string; isError?: boolean; content?: unknown };
type Report = { text: string; ok: boolean };

export const commitGuide = `MARU 세션의 선택 커밋은 eval(language "py")의 아래 형식만 허용됩니다. 한 줄에 한 호출만, 문자열에는 역슬래시 없이 작성하세요.
1) 셀 하나에서 선택: d = await commit.draft()
   필요하면 다음 줄에: await d.only("경로", …) / await d.drop("경로", "2a") / await d.show()
2) 별도 셀에서 커밋: await d.commit("제목", ["- 설명"])
사용자가 저장소·브랜치·선택 내용을 승인해야 커밋됩니다. take, repo, amend, no_verify 등 다른 옵션과 일반 코드는 차단됩니다. 푸시는 커밋 확인 후 bash의 git push로 따로 실행하세요.`;
export const localCommit = "변경은 작업 폴더에 그대로 있습니다. 이 Mac의 터미널에서 git status로 확인하고 git add -p, git commit으로 직접 커밋하세요.";

const quoted = String.raw`(?:"[^"\\\r\n\u2028\u2029]*"|'[^'\\\r\n\u2028\u2029]*')`;
const list = String.raw`${quoted}(?:\s*,\s*${quoted})*`;
const selectCall = new RegExp(String.raw`^(?:d = await commit\.draft\((?:"self"|'self')?\)|await d\.(?:only|drop)\(${list}\))$`);
const showCall = new RegExp(String.raw`^await d\.(?:show\(${quoted}?\)|diff\(\))$`);
const commitCall = new RegExp(String.raw`^await d\.commit\(\s*(${quoted})\s*(?:,\s*(?:body\s*=\s*)?(${quoted}|\[\s*${list}\s*,?\s*\])\s*)?,?\s*\)$`);
const gitWrite = /\bgit\b[^;&|\n]*?\s(?:commit|push)\b/;
const gitPush = /\bgit\b[^;&|\n]*?\spush\b/;

export function parseCell(input: Record<string, unknown>): Call | undefined {
	const { language, code } = input;
	if (language !== "py" || typeof code !== "string") return;
	const text = code.trim();
	const commit = commitCall.exec(text);
	if (commit) {
		const strings = [...text.matchAll(new RegExp(quoted, "g"))].map(m => m[0].slice(1, -1));
		return strings[0].trim() ? { kind: "commit", message: strings.join("\n") } : undefined;
	}
	const lines = text.split(/\r?\n/).map(line => line.trimEnd()).filter(Boolean);
	if (!lines.length || !lines.every(line => selectCall.test(line) || showCall.test(line))) return;
	return { kind: lines.some(line => selectCall.test(line)) ? "select" : "show" };
}

function resultText(content: unknown) {
	return Array.isArray(content) ? content.map(part => typeof part?.text === "string" ? part.text : "").join("\n") : "";
}

// The last summary in the cell is what a following commit would publish.
function selection(output: string) {
	const lines = output.split("\n");
	const at = lines.lastIndexOf("Selected:");
	if (at < 0 || lines.lastIndexOf("Selected: nothing") > at) return [];
	const rows = lines.slice(at + 1);
	const end = rows.findIndex(line => !line.startsWith("  "));
	return end < 0 ? rows : rows.slice(0, end);
}

function git(cwd: string, ...args: string[]) {
	const { promise, resolve } = Promise.withResolvers<{ ok: boolean; out: string }>();
	execFile("/usr/bin/git", ["-c", "core.fsmonitor=false", "-c", "core.quotePath=false", ...args], {
		cwd, encoding: "utf8", timeout: 12000, maxBuffer: 8 << 20,
		env: { ...process.env, GIT_OPTIONAL_LOCKS: "0", GIT_TERMINAL_PROMPT: "0" },
	}, (error, stdout, stderr) => resolve({ ok: !error, out: error ? stderr : stdout.trimEnd() })).stdin?.end();
	return promise;
}

async function repository(project: string): Promise<State | undefined> {
	const [root, branch, head] = await Promise.all([
		git(project, "rev-parse", "--show-toplevel"),
		git(project, "symbolic-ref", "--short", "-q", "HEAD"),
		git(project, "rev-parse", "-q", "--verify", "HEAD"),
	]);
	if (root.ok) return { root: root.out, branch: branch.ok ? branch.out : "", head: head.ok ? head.out : "" };
}

const same = (a: State, b?: State) => !!b && a.root === b.root && a.branch === b.branch && a.head === b.head;

async function leftover(project: string) {
	const status = await git(project, "status", "--porcelain", "--untracked-files=all");
	if (!status.ok) return "로컬 변경 확인 실패";
	const count = status.out ? status.out.split("\n").length : 0;
	return count ? `커밋하지 않은 파일 ${count}개는 이 Mac에만 있습니다` : "커밋하지 않은 변경 없음";
}

const authFailure = /authentication failed|permission denied|could not read (?:username|password)|invalid (?:username|credentials)|host key verification|repository not found|\b40[13]\b/i;
const refused = /\[(?:remote )?rejected\]|non-fast-forward|fetch first|hook declined|protected branch/i;

async function pushed(project: string, state: State, output: string): Promise<Report> {
	const now = await repository(project);
	if (!now?.branch || !now.head) return { ok: false, text: "푸시 결과 미확인 · 현재 브랜치와 커밋을 확인하세요." };
	const target = await git(project, "for-each-ref", "--format=%(push:remotename)%09%(push:remoteref)", `refs/heads/${now.branch}`);
	const [remote, ref] = target.ok ? target.out.split("\t") : [];
	const seen = await git(project, "ls-remote", remote || "origin", ref || `refs/heads/${now.branch}`);
	const short = now.head.slice(0, 10);
	const rest = await leftover(project);
	if (seen.ok && seen.out.split(/\s/)[0] === now.head) {
		return { ok: true, text: `원격 일치 확인 · ${now.branch} ${short} · ${rest}` };
	}
	const why = authFailure.test(output) || (!seen.ok && authFailure.test(seen.out)) ? "Git 인증 실패 · 로그인과 저장소 접근 권한을 확인하세요"
		: refused.test(output) ? "원격이 푸시를 거절함 · 원격 변경과 브랜치 보호 설정을 확인하세요"
		: !seen.ok ? "원격 확인 실패 · 연결을 확인한 뒤 원격 커밋을 다시 대조하세요"
		: "원격 푸시 미반영 · 원격과 로컬 커밋이 다릅니다";
	return { ok: false, text: `${why} · ${now.branch} ${short}${now.head === state.head ? "" : " (푸시 중 로컬 커밋 변경)"} · ${rest}` };
}

async function committed(project: string, before: State, result: Result): Promise<Report> {
	const now = await repository(project);
	const text = resultText(result.content);
	if (!now || now.branch !== before.branch) return { ok: false, text: "커밋 결과 미확인 · 저장소 또는 브랜치가 바뀌었습니다." };
	if (now.head !== before.head) {
		const parent = await git(project, "rev-parse", "-q", "--verify", `${now.head}^`);
		if ((parent.ok ? parent.out : "") !== before.head) return { ok: false, text: "커밋 결과 미확인 · 승인한 커밋 외의 이력 변경이 있습니다. git log를 확인하세요." };
		return { ok: true, text: `새 커밋 확인 · ${now.branch} ${now.head.slice(0, 10)} · 아직 원격에 푸시하지 않음 · ${await leftover(project)}` };
	}
	const why = /nothing selected/i.test(text) ? "선택한 변경이 없습니다"
		: /tell me who you are|user\.(?:name|email)|empty ident/i.test(text) ? "Git 작성자 이름과 이메일을 설정하세요"
		: result.isError ? "Git 또는 커밋 훅 오류를 확인하고 새 초안으로 다시 시도하세요"
		: "아직 완료되지 않았습니다. 작업이 끝난 뒤 git log를 확인하세요";
	return { ok: false, text: `새 커밋 없음 · ${why}` };
}

export function commitGate(project: string) {
	let draft: { state: State; rows: string[] } | undefined;
	let declined = false;
	const calls = new Map<string, Call & { state: State }>();
	const cancelled = "사용자가 커밋을 취소했습니다. 이번 요청에서는 커밋과 푸시를 하지 않습니다. 사용자의 다음 지시를 기다리세요.";

	async function approve(ctx: ExtensionContext, message: string, state: State): Promise<string | undefined> {
		const chosen = draft;
		draft = undefined;
		if (!chosen) return `커밋 전에 선택 초안을 먼저 확인해야 합니다.\n${commitGuide}`;
		if (!chosen.rows.length) return "커밋할 변경 없음 · 이번 작업분으로 선택된 줄이 없습니다. 직접 편집한 내용은 사용자가 커밋해야 합니다.";
		const moved = "초안 이후 브랜치나 커밋이 바뀌었습니다. commit.draft()로 다시 선택하세요.";
		if (!same(chosen.state, state)) return moved;
		if (!ctx.hasUI) return `승인 화면이 없는 세션입니다. ${localCommit}`;
		const accepted = await ctx.ui.confirm("선택 커밋 승인", [
			`저장소 · ${state.root}`, `브랜치 · ${state.branch}`, `기준 커밋 · ${state.head.slice(0, 10) || "없음"}`,
			"", message, "", "포함할 변경", ...chosen.rows, "",
			"목록에 없는 변경과 기존 스테이징은 그대로 둡니다. 저장소의 커밋 훅이 실행될 수 있습니다. 푸시는 하지 않습니다.",
		].join("\n")).catch(() => false);
		if (!accepted) {
			declined = true;
			return cancelled;
		}
		if (!same(state, await repository(project))) return moved;
	}

	return {
		nextRequest() { declined = false; },
		/** Returns the refusal reason, or undefined to let the call run. */
		async before(id: string, name: string, input: Record<string, unknown>, ctx: ExtensionContext): Promise<string | undefined> {
			const command = typeof input.command === "string" ? input.command : "";
			if (name === "bash" && !gitWrite.test(command)) return;
			if (declined) return cancelled;
			const call: Call | undefined = name === "eval" ? parseCell(input) : gitPush.test(command) ? { kind: "push" } : undefined;
			if (!call) return name === "eval" ? `MARU 세션 정책이 차단했습니다. Git이나 GitHub 인증 문제가 아닙니다.\n${commitGuide}` : undefined;
			const state = await repository(project);
			if (!state) return call.kind === "push" ? undefined : "Git 저장소를 확인할 수 없습니다. 프로젝트 폴더를 확인하세요.";
			if (call.kind === "select" || call.kind === "commit") {
				if (!state.branch) return "분리된 HEAD에서는 커밋할 수 없습니다. 브랜치를 먼저 선택하세요.";
				const status = await git(project, "status", "--porcelain", "--untracked-files=all");
				if (!status.ok) return "Git 상태 조회 실패 · 저장소를 확인하세요.";
				if (!status.out) return "커밋할 변경 없음 · 작업 폴더가 마지막 커밋과 같습니다.";
			}
			if (call.kind === "commit") {
				const refusal = await approve(ctx, call.message!, state);
				if (refusal) return refusal;
			}
			calls.set(id, { ...call, state });
		},
		async after(result: Result): Promise<Report | undefined> {
			const call = calls.get(result.toolCallId);
			if (!call) return;
			calls.delete(result.toolCallId);
			if (call.kind === "select") draft = result.isError ? undefined : { state: call.state, rows: selection(resultText(result.content)) };
			if (call.kind === "commit") return committed(project, call.state, result);
			if (call.kind === "push") return pushed(project, call.state, resultText(result.content));
		},
	};
}
