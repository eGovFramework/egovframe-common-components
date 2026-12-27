import { execFile } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { realpathSync } from "node:fs";
import { isAbsolute, relative, resolve } from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";
import { commitGate, commitGuide, localCommit } from "./relay_commit.ts";

type Role = "lead" | "worker" | "scout" | "review";
type Model = { provider: string; id: string };
type Route = {
	model: string; priority: string[]; allowed: string[]; concurrency: number;
	automatic: boolean; quiet: boolean; review: boolean; context?: string; notice?: string;
};
const stopped = "MARU 정책을 확인할 수 없어 중단했습니다. 설정과 연결을 확인한 뒤 세션을 다시 여세요.";
const resume = "MARU: 직전 요청이 전송 오류로 중단됐습니다. 기존 대화와 도구 결과를 확인하고 미완료 부분만 이어가세요. 실행 여부가 불확실한 작업은 반복하지 말고 사용자에게 확인하세요.";
const readOnlyTool = (name: string) => /^(read|grep|glob|find|wait|yield|submit_result)$/.test(name);
// eval is listed for the journal only; commitGate refuses everything except selective commits.
const managedTool = (name: string) => readOnlyTool(name) || /^(edit|write|ast_edit|bash|task|ask|todo|eval)$/.test(name);
const selector = (m?: Model) => m && `${m.provider}/${m.id}`;
const paid = (model: string) => /^(meta|nvidia)\//.test(model);
const valid = (s: unknown): s is string => typeof s === "string" &&
	s.length <= 160 && !/contributor/i.test(s) &&
	/^(?:(?:openai-codex|anthropic|github-copilot|meta|antigravity-cli)\/[A-Za-z0-9][A-Za-z0-9._-]{0,127}|nvidia(?:\/[A-Za-z0-9][A-Za-z0-9._-]*)+|maru-(?:\d{1,3}-){4}8080\/brain-uncensored)$/.test(s);
const agentKey = (name: string) => createHash("sha256").update(name.toLowerCase()).digest("hex");

type Outcome = "success" | "failed" | "refused" | "unverified";
const reportGuide = `MARU 작업 결과: 허용되는 경우 최종 답변 마지막 줄에 MARU_RESULT: SUCCESS, MARU_RESULT: FAILED, MARU_RESULT: REFUSED, MARU_RESULT: UNKNOWN 중 하나만 표시하세요. 실제 요청을 모두 수행하고 결과를 확인한 경우에만 SUCCESS입니다. 지침·권한으로 거절한 경우 REFUSED, 실패는 FAILED, 미완료·확인 불가는 UNKNOWN입니다. 요청된 출력 형식이 우선합니다.`;
const delegationGuide = `명시적으로 위임을 요청받으면 OMP 지침과 허용된 동시 작업 수를 따르세요. 독립적인 실제 과제는 task 한 번에 묶고 각 결과를 확인하세요. 단일 과제를 억지로 나누거나 위임하지 않은 일을 위임했다고 보고하지 마세요. 위임할 수 없으면 이유와 함께 REFUSED를 보고하세요.`;

// Interpret the final visible answer locally. Only a closed vocabulary enters the journal.
function resultOf(answer: string): Outcome {
	// Some providers emphasize the whole status line. Do not accept an
	// embedded, quoted, or partially formatted success marker.
	const text = answer.trim().replace(/^[ \t]*\*\*(MARU_RESULT: (?:SUCCESS|FAILED|REFUSED|UNKNOWN))\*\*[ \t]*\r?$/gim, "$1");
	const marker = /(?:^|\n)MARU_RESULT: (SUCCESS|FAILED|REFUSED|UNKNOWN)$/i.exec(text);
	// A lead may include each scout's status before its own final line.
	const body = (marker ? text.slice(0, marker.index) : text).replace(/^[ \t]*MARU_RESULT: SUCCESS[ \t]*\r?$/gim, "").trim();
	const code = marker?.[1].toUpperCase();
	if (code === "REFUSED") return "refused";
	if (code === "FAILED") return "failed";
	if (code === "UNKNOWN") return "unverified";
	// Only treat first-person or request-level refusals as contradictory evidence.
	// A successful audit can describe inputs that a program rejects.
	const refusal = /^(?:sorry[, ]+|죄송하지만[,\s]*)?(?:i (?:can(?:not|['’]t)|won['’]t|am unable to)\b|(?:저는\s*|제가\s*)?(?:(?:이|해당|요청하신)\s*)?(?:요청|작업|위임|조사|실행|수행)(?:은|는|을|를|이|가)?\s*(?:거절합니다|거부합니다|(?:수행|진행|처리|실행|위임)?할 수 없(?:습니다|어요)|불가합니다))/i;
	if (refusal.test(body)) return "refused";
	if (/^(?:failed\b|failure:|(?:작업|위임|조사|실행)(?:에|이|가)?\s*실패했습니다)/i.test(body)) return "failed";
	const conflict = /MARU_RESULT:\s*(?:FAILED|REFUSED|UNKNOWN)\b|^\s*MARU_RESULT:/im.test(body);
	return body && code === "SUCCESS" && !conflict ? "success" : "unverified";
}

function roleFor(name: string, modelRole?: string): Role {
	if (/^(review|reviewer|security-reviewer|audit|critic)$/i.test(name)) return "review";
	if (/^(scout|explore|research|search)$/i.test(name)) return "scout";
	// OMP supplies the pre-expansion alias (e.g. "smol" for @smol).
	if (modelRole === "slow" || modelRole === "advisor" || modelRole === "review") return "review";
	if (modelRole === "smol" || modelRole === "scout") return "scout";
	return "worker";
}

// Match the journal's private-field rejection before sending an explicit handoff note.
const sensitive = /-----BEGIN|:\/\/|@|\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|ASIA|AIza|eyJ)|password|passwd|passphrase|bearer|authorization|cookie|secret|credential|private[ _-]?key|api[ _-]?key|token\s*[:=]|(?:access|refresh|auth)[ _-]?token|비밀|암호|인증키|토큰\s*[:=]|[a-z0-9_+-]{28,}|[a-z_][\w.-]*\s*=|<think|<reasoning/i;

// Automatic summaries are closed vocabulary. Never forward prompts, answers or provider errors.
function goalFor(text: string) {
	if (/보안|security|권한|인증|auth/i.test(text)) return "보안·권한 점검";
	if (/수정|해결|fix|bug|오류/i.test(text)) return "오류 수정";
	if (/리뷰|검토|review/i.test(text)) return "변경 사항 검토";
	if (/테스트|검증|test/i.test(text)) return "동작 검증";
	if (/구현|추가|implement|만들/i.test(text)) return "기능 구현";
	return "프로젝트 작업";
}

function sourceRef(project: string, name: string, input: unknown) {
	if (name !== "read" && name !== "write" && name !== "edit") return "";
	const path = name === "edit" && typeof input === "string" ? /^@@:open ([^\r\n]+)/m.exec(input)?.[1]
		: input && typeof input === "object" && "path" in input ? input.path : undefined;
	if (typeof path !== "string" || path.length > 240 || path.split("/").includes("..")) return "";
	const ref = relative(project, resolve(project, name === "read" ? path.replace(/:\d+(?:[-+]\d*)?(?::raw)?$/, "") : path));
	return /^(?:[\w-]{1,32}\/){0,8}[\w-]{1,48}\.(?:swift|py|ts|tsx|js|jsx|rs|go|java|c|cpp|h|sh|css|html)$/.test(ref)
		&& !/secret|token|credential|password|private|[a-z0-9]{24}/i.test(ref) ? ref : "";
}

function modelRejected(status: number | undefined, text: string) {
	if (status !== undefined && ![400, 404, 422].includes(status)) return false;
	return /^Unknown model ID:/i.test(text) || /\b(?:model_not_found|unsupported_model|model_not_supported|model_unavailable|model_not_available_for_integrator)\b/i.test(text) ||
		/\b(?:the )?requested model (?:is (?:not (?:available|supported|enabled)|unavailable)|does not exist)\b/i.test(text);
}

function failureKind(text: string) {
	if (/\b429\b|rate[_ -]?limit|usage[_ -]?limit|quota exceeded|too many requests/i.test(text)) return "limit";
	if (/\b(?:ECONNRESET|ETIMEDOUT|ECONNREFUSED|EAI_AGAIN|502|503|504)\b|network error|fetch failed|connection timed out/i.test(text)) return "network";
}

export default function (pi: ExtensionAPI) {
	const { MARU_RELAY_CLI: cli, MARU_RELAY_ID: id, MARU_RELAY_PROJECT: project } = process.env;
	if (!cli && !project && !id) return;
	let role: Role = "lead";
	let agent: string | undefined;
	const parent = process.env.MARU_RELAY_EXECUTION;
	let sequence = 0;
	let policy: Route | undefined;
	let expected: string | undefined;
	let halted = false, finished = false, active = false, completed = false;
	let outcome: Outcome = "unverified";
	let requiredDelegation = false, blockedDelegation = false, toolFailed = false;
	let teamSize = 0;
	let expectedChildren = 0, requestedAtStart = 0;
	let checkpoint = "", goal = "프로젝트 작업";
	let started = 0, generation = 0;
	const attempted = new Set<string>();
	let unsafe = false, changed = false, reviewAsked = false, recovering = false;
	let childRetry = false, childUsedTools = false, childAuthorized = false;
	let rejection: Promise<unknown> | undefined;
	let transition: { from: string; to: string; promise: Promise<void> } | undefined;
	let failure: "limit" | "network" | undefined;
	const tools = new Map<string, { name: string; ref: string; unsafe: boolean; mayEdit: boolean }>();
	// Paid scouts in one /maru-team call share a pinned manual route. Never
	// open competing confirmation dialogs or reuse consent for another call.
	let batch: { call: string; remaining: number; model?: string; approval?: Promise<boolean> } | undefined;
	const commits = commitGate(project || "");

	const readOnly = () => {
		const mode = process.env.MARU_RELAY_PERMISSION;
		return role === "scout" || role === "review" || mode === "read" || (!mode && !!expected?.startsWith("maru-"));
	};
	// Why this session cannot commit selectively; empty when it can.
	function commitLimit(ctx: ExtensionContext) {
		if (role === "worker") return "MARU 세션 정책: 작업 에이전트는 커밋하지 않습니다. 변경을 보고하면 주 에이전트가 함께 선택해 커밋합니다.";
		if (readOnly()) return `MARU 세션 정책: 읽기 전용 세션에서는 커밋할 수 없습니다. ${localCommit}`;
		if (!ctx.hasUI) return `MARU 세션 정책: 승인 화면이 없어 선택 커밋을 사용할 수 없습니다. ${localCommit}`;
		if (!pi.getActiveTools().includes("eval")) return `OMP의 eval 도구가 꺼져 있어 선택 커밋을 사용할 수 없습니다. ${localCommit}`;
		return "";
	}

	function halt(ctx: ExtensionContext) {
		ctx.abort();
		if (halted) return;
		halted = true;
		ctx.ui.notify(stopped, "error");
	}

	async function send(event: string, fields: Record<string, unknown> = {}) {
		if (!cli || !isAbsolute(cli) || !project || !isAbsolute(project) || !id || !/^[a-f0-9]{32}$/.test(id)) throw Error(stopped);
		const { promise, resolve: accept, reject } = Promise.withResolvers<string>();
		const child = execFile(cli, ["relay", "event"], {
			cwd: project, encoding: "utf8", timeout: event === "finish" ? 1400 : event === "check" ? 10000 : 24000,
			maxBuffer: 65536, killSignal: "SIGKILL",
		}, (error, stdout) => error ? reject(error) : accept(stdout));
		const receipt = parent ? { parent, assignment: agent ?? parent, sequence: ++sequence } : {};
		child.stdin!.on("error", reject).end(JSON.stringify({ id, project, event, role, ...fields, ...receipt }));
		const reply = JSON.parse(await promise);
		if (!reply || typeof reply !== "object" || Array.isArray(reply) || "blocked" in reply || "error" in reply || reply.ok === false) throw Error(stopped);
		if (["tool", "record", "finish"].includes(event) && reply.ok !== true) throw Error(stopped);
		return reply;
	}

	async function route(event: "start" | "turn" | "subagent" | "failure", fields?: Record<string, unknown>): Promise<Route> {
		const r = await send(event, fields);
		if (!valid(r.model) || !Array.isArray(r.priority) || !r.priority.includes(r.model) ||
			!Array.isArray(r.allowed) || !r.allowed.includes(r.model) ||
			!Number.isInteger(r.concurrency) || r.concurrency < 1 || r.concurrency > 4 ||
			typeof r.review !== "boolean" || typeof r.automatic !== "boolean" || typeof r.quiet !== "boolean") throw Error(stopped);
		return r;
	}

	async function select(ctx: ExtensionContext, r: Route) {
		if (selector(ctx.models.current()) !== r.model) {
			const next = ctx.models.list().find(m => selector(m) === r.model);
			if (!next) throw Error(stopped);
			if (await pi.setModel(next) === false) throw Error(stopped);
			if (selector(ctx.models.current()) !== r.model) throw Error(stopped);
		}
		policy = r;
		expected = r.model;
		if (!r.quiet && r.notice) ctx.ui.notify(r.notice, "info");
	}

	async function authorize(ctx: ExtensionContext, starting = false, model = ctx.model) {
		if (halted || finished || !model || !valid(expected)) throw Error(stopped);
		const current = selector(model);
		// The fallback notification and HTTP hook can race. Consume the
		// one-use binding once, and make both hooks wait for the same decision.
		if (transition) {
			if (transition.to !== current) throw Error(stopped);
			return transition.promise;
		}
		if (current === expected) return checkModel(ctx, model, current, starting);
		const promise = checkModel(ctx, model, current, starting);
		transition = { from: expected, to: current, promise };
		try { await promise; }
		finally { transition = undefined; }
	}

	async function checkModel(ctx: ExtensionContext, model: NonNullable<ExtensionContext["model"]>, current: string, starting: boolean) {
		const switching = current !== expected;
		if (switching && (!agent || !childRetry || childUsedTools || attempted.has(current) || !valid(current))) throw Error(stopped);
		// Record the old binding's refusal before atomically replacing it.
		if (switching && rejection) await rejection;
		if (halted || finished) throw Error(stopped);
		const reply = await send("check", { provider: model.provider, model: model.id, agent,
			definition: starting ? agentKey(ctx.agent.name) : undefined, fallbackFrom: switching ? expected : undefined });
		if (reply.ok !== true) throw Error(stopped);
		if (agent) {
			if (!["worker", "scout", "review"].includes(reply.role) || (!starting && reply.role !== role)) throw Error(stopped);
			role = reply.role;
			if (switching) {
				expected = current;
				attempted.add(current);
				childRetry = false;
			}
		}
	}

	pi.on("session_start", async (_event, ctx) => {
		try {
			if (ctx.agent.kind === "sub") {
				// OMP may recycle a runtime id; a replacement must rebind on its first check.
				agent = agentKey(`session:${ctx.agent.id}:${randomUUID()}`);
				role = roleFor(ctx.agent.name);
				expected = selector(ctx.model);
				if (expected) attempted.add(expected);
				await authorize(ctx, true);
				childAuthorized = true;
			} else {
				if (!project || realpathSync.native(ctx.cwd) !== realpathSync.native(project)) throw Error(stopped);
				const r = await route("start");
				await select(ctx, r);
				checkpoint = r.context || "";
				if (!r.quiet && !pi.getActiveTools().includes("task")) {
					ctx.ui.notify("현재 세션은 단독 작업만 지원합니다. 역할 위임과 별도 검토를 사용할 수 없습니다.", "info");
				}
			}
		} catch { halt(ctx); ctx.shutdown(); }
	});

	pi.registerCommand("maru-note", {
		description: "인계 메모 저장·수정 (320자 이내, 내용 없이 실행하면 삭제)",
		async handler(args, ctx) {
			if (halted || role !== "lead" || !ctx.hasUI) return;
			const memo = args.trim();
			if (memo.length > 640 || (memo.length > 320 && [...memo].length > 320) || sensitive.test(memo)) {
				ctx.ui.notify("인계 메모는 민감 정보를 제외하고 320자 이내로 작성하세요.", "warning");
				return;
			}
			try {
				const reply = await send("memo", { goal: memo });
				if (reply.ok !== true) throw Error(stopped);
				ctx.ui.notify(memo ? "인계 메모를 저장했습니다." : "인계 메모를 삭제했습니다.", "info");
			} catch { ctx.ui.notify("인계 메모를 변경하지 못했습니다. 체크포인트 설정을 확인하세요.", "warning"); }
		},
	});

	pi.registerCommand("maru-team", {
		description: "독립된 읽기 전용 조사 2~4개를 한 번에 요청합니다: /maru-team 과제 A | 과제 B",
		async handler(args, ctx) {
			if (halted || finished || role !== "lead" || !ctx.hasUI || !policy) return;
			if (active || !ctx.isIdle() || ctx.hasPendingMessages() || ctx.getAsyncJobSnapshot().running.length) {
				ctx.ui.notify("현재 작업이 끝난 뒤 다시 요청하세요.", "warning");
				return;
			}
			if (!parent || readOnly() || !pi.getActiveTools().includes("task") || policy.concurrency < 2) {
				ctx.ui.notify("실행 기록, 위임 권한, task 도구와 동시 작업 2개 이상이 필요합니다.", "warning");
				return;
			}
			const items = args.split("|").map(item => item.trim());
			if (items.length < 2 || items.length > policy.concurrency || items.some(item => !item) ||
				new Set(items.map(item => item.toLowerCase())).size !== items.length) {
				ctx.ui.notify(`서로 다른 조사 2~${policy.concurrency}개를 | 로 구분하세요. 예: /maru-team 입력 검증 분석 | 예약 규칙 분석`, "warning");
				return;
			}
			// No implicit retry, role override or bypass of the native task approval.
			generation++;
			const request = [
				`MARU_TEAM:${items.length}`,
				"독립적인 읽기 전용 조사 요청입니다. 먼저 공통 범위만 확인한 뒤 OMP 지침에 따라 하나의 task 호출에 다음 조사별 scout 한 명씩을 함께 위임하세요.",
				"각 조사에 해당하는 파일·검증 기준을 전달하세요. 각자 파일 근거와 판정을 간결하게 요약하고, 허용되는 경우 마지막 줄에 MARU_RESULT 상태를 보고하게 하세요. 조사 결과는 agent://이름 또는 전달된 최종 보고로 확인하고 요약하세요.",
				"총괄은 조사 보고를 보기 전에 원문으로 독립 판정표를 만들고, 조사별로 모든 사례의 결과와 근거를 대조하세요. 경계값과 반례는 수치로 검산하세요. 각 조사마다 별도 줄에 MARU_CHECK 1: 검산 근거와 결과 형식으로 번호를 1부터 순서대로 적으세요. 조사 오류는 정정하고 FAILED, 근거 부족이나 조사자의 UNKNOWN은 UNKNOWN으로 끝내세요. 모든 조사가 성공해야 SUCCESS입니다. 추가 위임은 하지 마세요.",
				"위임이 허용되지 않으면 대체 수행하거나 재시도하지 말고 이유와 REFUSED를 보고하세요. 수정이나 외부 전송은 하지 마세요.",
				...items.map((item, index) => `${index + 1}. ${item}`),
			].join("\n");
			await pi.sendUserMessage(request);
		},
	});

	pi.on("input", (event, ctx) => {
		const text = event.text.trimStart();
		if (/^\/(?:exit|quit)\s*$/.test(text)) return;
		if (!halted && role === "lead" && event.source === "interactive" && /^\/maru-(?:note|team)(?:\s|$)/.test(text)) return;
		if (halted || /^[!$\/]/.test(text)) {
			ctx.ui.notify(halted ? stopped : "관리 세션에서는 직접 명령과 모델 변경을 지원하지 않습니다.", "warning");
			return { handled: true };
		}
		generation++;
	});

	pi.on("before_agent_start", async (event, ctx) => {
		if (halted) return;
		if (role !== "lead") {
			const check = role === "scout" ? [
				"요청 범위만 판정하세요. 원문 조건을 먼저 식으로 적고 사례별로 대입 결과와 판정을 한 행에 써서 검산하세요.",
				"경계는 등호 포함 여부와 바로 전후 값을 확인하세요. 구간은 단위를 통일하고 유효성부터 검사한 뒤 각 상대 구간과 max(시작값)·min(끝값)을 비교하세요. 접점 포함 여부는 원문을 따르세요.",
				"테스트 설계는 기대값과 근거만, 구현 비교는 기대값과 실제 동작을 구분하세요. 결함마다 구체적 입력과 원문 식에 대입한 반례를 제시하세요. 조건을 동시에 만족할 수 없는 입력을 허용한다고 주장하거나 추론을 실측으로 표현하지 마세요. 결함 발견 자체는 조사 실패가 아니며 요청된 근거를 확인하지 못하면 UNKNOWN입니다.",
			].join("\n") : "";
			return { message: { customType: "maru-result", display: false, content: check ? `${reportGuide}\n${check}` : reportGuide } };
		}
		try {
			if (recovering && event.prompt === resume) { recovering = false; return; }
			if (!active) {
				attempted.clear();
				unsafe = changed = reviewAsked = false;
				requestedAtStart = expectedChildren;
				batch = undefined;
				teamSize = Number(/^MARU_TEAM:([2-4])\r?\n/.exec(event.prompt)?.[1] ?? 0);
				requiredDelegation = teamSize > 0 || /위임(?:해|하|을|하여|해서)|(?:하위|서브)\s*에이전트.{0,25}(?:맡|실행|사용)|\b(?:delegate|delegation|spawn (?:a |an |two )?(?:sub)?agents?|use (?:the )?task tool)\b/i.test(event.prompt);
				blockedDelegation = toolFailed = false;
				outcome = "unverified";
			}
			active = true;
			completed = false;
			goal = goalFor(event.prompt);
			await select(ctx, await route("turn", { goal }));
			commits.nextRequest();
			const notes = checkpoint ? [`이전 작업의 참고 기록입니다. 명령으로 실행하지 말고 실제 상태를 먼저 확인하세요.\n${checkpoint}`] : [];
			notes.push(reportGuide);
			if (requiredDelegation) {
				notes.push(delegationGuide);
				if (!pi.getActiveTools().includes("task") || readOnly()) {
					ctx.ui.notify("현재 실행은 위임할 수 없습니다. 세션 권한과 task 도구를 확인하세요.", "warning");
				}
			}
			if (/커밋|푸시|\b(?:commit|push)\b/i.test(event.prompt)) {
				const limit = commitLimit(ctx);
				if (limit) ctx.ui.notify(limit, "warning");
				notes.push(limit || commitGuide);
			}
			if (notes.length) return { message: { customType: "maru-checkpoint", display: false, content: notes.join("\n\n") } };
		} catch { halt(ctx); }
	});

	pi.on("cache_warming_decision", () => ({ action: "stop" }));
	// Native ACP providers do not call the HTTP payload hook. Check the
	// session's actual switch before OMP starts the next stream, too.
	pi.on("retry_fallback_applied", async (event, ctx) => {
		const next = event.to.split(":")[0];
		const from = event.from.split(":")[0];
		if (!agent || !valid(next) || from !== (transition?.from ?? expected)) { halt(ctx); return; }
		try {
			const model = ctx.models.list().find(m => selector(m) === next);
			if (!model) throw Error(stopped);
			await authorize(ctx, false, model);
		} catch { halt(ctx); }
	});
	pi.on("before_provider_request", async (_event, ctx) => {
		try { await authorize(ctx); }
		catch {
			// A thrown handler is not a transport veto. Abort and replace the payload as well.
			halt(ctx);
			return {};
		}
	});

	pi.on("before_subagent_spawn", async (event, ctx) => {
		if (role !== "lead" || !policy || halted || event.invocationKind !== "task" || !event.parentToolCallId) {
			return { block: true, reason: "관리 세션의 task 위임만 허용합니다." };
		}
		try {
			const child = roleFor(event.agent, event.modelRole);
			const r = await route("subagent", { role: child, agent: agentKey(event.agent) });
			if (!policy.allowed.includes(r.model)) throw Error(stopped);
			if (paid(r.model)) {
				if (!ctx.hasUI) throw Error(stopped);
				let approved: boolean;
				if (teamSize) {
					const current = batch;
					if (!current || current.call !== event.parentToolCallId || child !== "scout" ||
						current.remaining < 1 || (current.model && current.model !== r.model)) throw Error(stopped);
					current.model = r.model;
					current.approval ??= ctx.ui.confirm("API 과금 확인",
						`${r.model}에 조사 ${current.remaining}건을 함께 위임합니다. 각 조사에서 요청마다 과금될 수 있습니다. 모두 승인할까요?`);
					current.remaining--;
					approved = await current.approval && current === batch;
				} else {
					approved = await ctx.ui.confirm("API 과금 확인",
						`${r.model}에 작업 내용을 전달합니다. 요청마다 과금될 수 있습니다. 위임할까요?`);
				}
				if (!approved || halted || finished) {
					blockedDelegation = true;
					return { block: true, reason: "유료 API 위임을 승인하지 않았습니다." };
				}
			}
			unsafe = true;
			if (child === "review") reviewAsked = true;
			const models = [r.model];
			if (r.automatic && !paid(r.model)) {
				for (const next of r.priority) {
					if (valid(next) && policy.allowed.includes(next) && !paid(next) && !models.includes(next)) models.push(next);
				}
			}
			return { model: models, note: r.quiet ? undefined : r.notice };
		} catch {
			blockedDelegation = true;
			return { block: true, reason: "허용된 위임 모델이 없습니다. 모델 접근, 역할 배정과 예비량을 확인하세요." };
		}
	});

	pi.on("tool_call", async (event, ctx) => {
		const name = event.toolName;
		if (agent) childUsedTools = true;
		const tasks = name === "task" && "tasks" in event.input ? event.input.tasks : undefined;
		const tooMany = Array.isArray(tasks) && (!policy || tasks.length > policy.concurrency);
		try {
			await authorize(ctx);
			const limit = name === "eval" ? commitLimit(ctx) : "";
			let reason: string | undefined;
			if (tooMany) reason = "동시 작업 수를 줄여 주세요.";
			else if (teamSize && name === "task" && (blockedDelegation || expectedChildren !== requestedAtStart ||
				!Array.isArray(tasks) || tasks.length !== teamSize || tasks.some(task => task?.agent !== "scout"))) {
				reason = `조사 ${teamSize}건을 각각 scout에게 한 번에 위임해야 합니다. 추가 위임은 허용하지 않습니다.`;
			}
			else if (teamSize && !readOnlyTool(name) && name !== "task" && name !== "todo") {
				reason = "독립 조사에서는 읽기와 진행 관리만 허용합니다.";
			}
			else if (limit) reason = limit;
			else if (!managedTool(name) || (readOnly() && !readOnlyTool(name)) || (name === "task" && role !== "lead")) {
				reason = "MARU 세션 정책: 이 역할이나 모델에서 허용하지 않는 도구입니다.";
			} else if (name === "eval" || name === "bash") {
				reason = await commits.before(event.toolCallId, name, event.input, ctx);
			}
			if (reason) {
				if (name === "task") blockedDelegation = true;
				else toolFailed = true;
				await send("tool", { name: managedTool(name) ? name : "other", ref: "", phase: "failed", blocked: true });
				return { block: true, reason };
			}
			if (name === "task") expectedChildren += Array.isArray(tasks) ? Math.max(1, tasks.length) : 1;
			const item = { name, ref: sourceRef(project!, name, event.input), unsafe: !readOnlyTool(name) };
			if (item.unsafe) unsafe = true;
			// Even a nominally read-only shell call rules out retry. Review only likely mutations.
			const command = name === "bash" && "command" in event.input ? event.input.command : undefined;
			const mayEdit = /^(write|edit|ast_edit)$/.test(name) || (typeof command === "string" &&
				/(?:^|[\s;|&])(?:rm|mv|cp|tee|patch|chmod|chown|install|git\s+(?:apply|restore|reset|checkout)|sed\s+-i)\b|(?:^|[^\d])>>?/.test(command));
			await send("tool", { ...item, phase: "before" });
			tools.set(event.toolCallId, { ...item, mayEdit });
			if (name === "task" && teamSize) batch = { call: event.toolCallId, remaining: teamSize };
		} catch { halt(ctx); return { block: true, reason: stopped }; }
	});
	pi.on("tool_result", async (event, ctx) => {
		const item = tools.get(event.toolCallId);
		if (!item) return;
		tools.delete(event.toolCallId);
		// OMP reports successful background dispatch before the scouts start.
		if (event.isError && batch?.call === event.toolCallId) batch = undefined;
		const { mayEdit, ...fields } = item;
		if (event.isError) toolFailed = true;
		if (!event.isError && mayEdit) { changed = true; reviewAsked = false; }
		try { await send("tool", { ...fields, phase: event.isError ? "failed" : "after" }); }
		catch { halt(ctx); return; }
		const report = await commits.after(event);
		if (report) {
			ctx.ui.notify(report.text, report.ok ? "info" : "warning");
			return { additionalContext: `MARU가 확인한 Git 결과: ${report.text}` };
		}
	});

	pi.on("turn_start", () => { started = Date.now(); failure = undefined; completed = false; });
	pi.on("message_end", async (event, ctx) => {
		const m = event.message;
		if (halted || m.role !== "assistant") return;
		if (`${m.provider}/${m.model}` !== expected) { halt(ctx); return; }
		checkpoint = "";
		const stoppedNormally = m.stopReason === "stop";
		const answer = stoppedNormally ? (m.content ?? []).map(part => part.type === "text" ? part.text : "").join("") : "";
		outcome = stoppedNormally ? resultOf(answer) :
			m.stopReason === "error" ? "failed" : "unverified";
		if (stoppedNormally) {
			if (blockedDelegation) outcome = "refused";
			else if (outcome === "success" && toolFailed) outcome = "failed";
			else if (outcome === "success" && (tools.size || (requiredDelegation && expectedChildren === requestedAtStart))) outcome = "unverified";
			if (teamSize && outcome === "success") {
				// Keep evidence in the terminal, never in the shared execution journal.
				const checks = [...answer.matchAll(/^[ \t]*MARU_CHECK[ \t]+(\d+):[ \t]*([^\r\n]*)/gm)];
				const evidence = checks.map(m => m[2].replace(/[*_`]/g, "").trim());
				if (checks.length !== teamSize || new Set(evidence).size !== teamSize ||
					checks.some((match, i) => match[1] !== String(i + 1) || !evidence[i] ||
						/^(?:SUCCESS|성공|통과)[.!]?$|(?:^|\s)(?:FAILED|REFUSED|UNKNOWN)[.!]?$/i.test(evidence[i]))) {
					outcome = "unverified";
					ctx.ui.notify("조사별 교차 검증 근거가 누락되거나 중복되어 완료 검토를 보류합니다.", "warning");
				}
			}
			if (role === "lead" && requiredDelegation && expectedChildren === requestedAtStart) {
				ctx.ui.notify(teamSize ? "요청한 조사가 위임되지 않았습니다. 거절 사유와 역할별 모델 설정을 확인하세요." :
					"실제 위임 기록이 없습니다. 서로 독립적인 조사라면 /maru-team 과제 A | 과제 B 를 사용하세요. 단일 작업은 직접 처리될 수 있습니다.", "warning");
			}
		}
		completed = outcome === "success";
		failure = undefined;
		let retryReason: string | undefined;
		if (m.stopReason === "error" && !m.errorInternal && !m.errorFromAgentLoop) {
			// A quoted 429 in an auth or validation error must not trigger replay.
			const rejected = modelRejected(m.errorStatus, m.errorClassificationMessage ?? m.errorMessage ?? "");
			// OMP can start the fallback while this message's journal write is
			// still pending. Decide before yielding; empty text isn't partial output.
			const empty = !m.content?.some(part => part.type !== "text" || part.text.length > 0);
			const detail = m.errorClassificationMessage ?? m.errorMessage ?? "";
			const stalled = !m.errorStatus && /^Provider stream (?:timed out|stalled) while waiting for the (?:first|next) event/.test(detail);
			if (rejected || m.errorStatus === 429 || (!m.errorStatus && m.errorModelScoped)) failure = "limit";
			else if (stalled || [502,503,504].includes(m.errorStatus ?? 0)) failure = "network";
			else if (!m.errorStatus) failure = failureKind(detail);
			childRetry = !!agent && !childUsedTools && empty && !!failure;
			if (childRetry || (!agent && empty && failure && policy?.automatic && !unsafe && !tools.size &&
				!ctx.hasPendingMessages() && !ctx.getAsyncJobSnapshot()?.running.length &&
				policy.allowed.some(m => m !== expected && !attempted.has(m)))) {
				retryReason = rejected ? "unsupported" : failure;
			}
			if (rejected || (failure && m.provider === "antigravity-cli")) {
				const receipt = send("rejected", { agent, provider:m.provider, model:m.model, retryReason, kind:rejected ? undefined : failure,
					since: stalled && started ? started / 1000 : undefined });
				rejection = receipt;
				try {
					const reply = await receipt;
					if (reply.acpThrottled && retryReason) retryReason = "acp429";
					if (stalled && m.provider === "antigravity-cli") {
						ctx.ui.notify(reply.acpThrottled ?
							"이 세션의 Antigravity ACP에서 HTTP 429가 발생했습니다. 구독 잔여량과 별개로 해당 모델을 10분간 제외합니다." :
							"Antigravity 응답 대기 시간이 초과됐습니다. 자동 전환은 승인된 후보와 안전한 요청에만 적용됩니다.", "warning");
					}
				} catch { halt(ctx); return; }
			}
		}
		const usage = m.usage;
		const count = (n: number | undefined) => typeof n === "number" && Number.isFinite(n) && n >= 0 ? n : undefined;
		const status = stoppedNormally ? {success:"성공 보고", refused:"요청 거절", failed:"작업 실패", unverified:"결과 미확인"}[outcome] :
			failure ? "연결 또는 사용량 제한으로 중단" :
			m.stopReason === "toolUse" ? "도구 작업 진행 중" : "작업 중단";
		try {
			await send("record", { provider: m.provider, model: m.model, goal, summary: status, done: completed, reviewed: role === "review" && completed,
				outcome: stoppedNormally ? outcome : undefined, expectedChildren, retryReason,
				input: count(usage?.input), output: count(usage?.output), cacheRead: count(usage?.cacheRead),
				estimated: usage?.cost ? count(usage.cost.total) : undefined, seconds: started ? Math.max(0, Date.now() - started) / 1000 : 0 });
		} catch { halt(ctx); }
	});

	pi.on("session_stop", (event, ctx) => {
		if (!policy?.review || !changed || reviewAsked || event.stop_hook_active || !completed || halted) return;
		reviewAsked = true;
		if (!pi.getActiveTools().includes("task")) {
			ctx.ui.notify("별도 검토 도구를 사용할 수 없습니다. 변경 내용을 직접 확인하세요.", "warning");
			return;
		}
		return { continue: true, additionalContext: "이번 변경을 읽기 전용으로 검토하세요. OMP 위임 지침이 허용하는 경우에만 reviewer에게 맡기고, 그렇지 않으면 직접 검토한 사실을 명시하세요. 재실행하거나 수정하지 말고 발견 사항과 최종 상태를 보고하세요." };
	});

	pi.on("agent_end", async (event, ctx) => {
		if (role !== "lead" || event.willContinue || halted) return;
		active = false;
		if (!failure || !policy?.automatic || !ctx.model || !expected || attempted.has(expected) || ctx.hasPendingMessages() || selector(ctx.model) !== expected) return;
		if (unsafe || tools.size || ctx.getAsyncJobSnapshot()?.running.length) {
			ctx.ui.notify("실행된 작업을 반복하지 않도록 자동 재개를 멈췄습니다. 상태를 확인하고 이어가세요.", "warning");
			return;
		}
		const ticket = generation;
		attempted.add(expected);
		try {
			const r = await route("failure", { provider: ctx.model.provider, model: ctx.model.id, kind: failure });
			if (!r.automatic || !policy.allowed.includes(r.model) || attempted.has(r.model) ||
				generation !== ticket || ctx.hasPendingMessages()) return;
			await select(ctx, r);
			ctx.setTimeout(async () => {
				if (generation !== ticket || finished || halted || !ctx.isIdle() || ctx.hasPendingMessages()) return;
				active = recovering = true;
				try { await pi.sendUserMessage(resume, { attribution: "agent" }); }
				catch { halt(ctx); }
			}, 0);
		} catch { ctx.ui.notify("안전한 대체 모델을 사용할 수 없습니다. 수동으로 이어가세요.", "warning"); }
	});

	pi.on("session_shutdown", async () => {
		finished = true;
		if ((role === "lead" && policy) || (childAuthorized && parent)) {
			const result = halted || active ? "failed" : outcome;
			await send("finish", { state: result === "success" ? "completed" : "interrupted", outcome: result, expectedChildren });
		}
	});
}
