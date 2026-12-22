"""Studio token tools: offline inspection, opt-in installs, local measurements."""
import json
from pathlib import Path
import re
import subprocess
import tempfile

import code_graph
import select
import token_agents
import token_docs
import token_runtime as tools
import token_servers
import local_ai
import workbench as w
from workbench import require

LABELS={'rtk':'RTK · 명령 출력 요약','context-mode':'Context Mode · 대용량 결과 검색','qmd':'QMD · Markdown 문서 검색'}


def install(key):
    local_ai.allowed('http://127.0.0.1:8080/v1')
    path=tools.install(key)
    return f'{key} {tools.version(path)} 설치 확인 · {path}'


def latest():
    local_ai.allowed('http://127.0.0.1:8080/v1')
    results=[]
    for key in tools.LOCAL:
        url=('https://api.github.com/repos/rtk-ai/rtk/releases/latest' if key=='rtk' else
             'https://registry.npmjs.org/'+tools.NPM[key][0]+'/latest')
        try:
            obj=json.loads(tools.run('/usr/bin/curl','-q','-fsS','--max-time','8',url))
            tag=obj['tag_name' if key=='rtk' else 'version'].lstrip('v')
            require(re.fullmatch(r'\d+\.\d+\.\d+',tag),'정식 버전 확인 필요')
            detail=tag+(' · 검증판과 동일' if tag==tools.VERSIONS[key] else ' · 검증판과 다름')
        except (OSError,ValueError,KeyError,subprocess.TimeoutExpired):
            detail='조회 실패'
        results.append(key+' · '+detail)
    return '\n'.join(results)


def measurements(cli):
    try:
        stats=json.loads(tools.run(cli,'gain','--format','json'))['summary']
        count,before,after=(int(stats[k]) for k in ('total_commands','total_input','total_output'))
        if not before:
            return '아직 집계된 명령이 없습니다.'
        return f'{count:,}회 · 추정 {before:,} → {after:,} 토큰 · {(before-after)/before:.1%} 절감\nRTK 자체 추정치로 실제 모델 과금과 다릅니다.'
    except (ValueError,KeyError,TypeError,OSError,subprocess.TimeoutExpired):
        return 'RTK 통계 형식 또는 실행 경로 확인 필요'


def sample(cli):
    raw=('INFO response cached\n'*200+'ERROR failed to load specimen\n').encode()
    with tempfile.TemporaryDirectory() as folder:
        p=subprocess.run([cli,'log'],input=raw,capture_output=True,cwd=folder,timeout=15,
                         env={'PATH':'/usr/bin:/bin','HOME':folder,'RTK_TELEMETRY_DISABLED':'1'})
    require(not p.returncode and b'specimen' in p.stdout,'오류 항목 유지 여부를 확인하지 못했습니다.')
    return f'반복 로그 예시 · {len(raw):,} → {len(p.stdout):,}바이트 · {1-len(p.stdout)/len(raw):.1%} 감소 · 오류 문구 유지. 실제 세션 절감률은 다릅니다.'


def context_probe(cli):
    # Query only the action list. Never execute a command from a project or agent.
    payload=[dict(id=1,method='initialize',params=dict(protocolVersion='2025-06-18',capabilities={},
             clientInfo=dict(name='MARU',version='1'))),dict(method='notifications/initialized'),
             dict(id=2,method='tools/list',params={})]
    # Keep stdin open until both replies arrive. Early EOF can interrupt a large tools/list.
    with tempfile.TemporaryDirectory() as folder, subprocess.Popen(
            [cli,'server','--agent','omp'],cwd=folder,stdin=subprocess.PIPE,stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,text=True) as proc:
        try:
            for request in payload:
                print(json.dumps(dict(jsonrpc='2.0',**request)),file=proc.stdin,flush=True)
                if 'id' not in request:
                    continue
                require(select.select([proc.stdout],[],[],10)[0],'Context Mode 응답 시간 초과')
                reply=json.loads(proc.stdout.readline())
                require(reply.get('id')==request['id'] and 'result' in reply,'Context Mode 응답 확인 필요')
            names={t['name'] for t in reply['result'].get('tools',[])}
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
    require({'ctx_index','ctx_search'}<=names,'Context Mode 검색 도구 응답 확인 필요')
    return 'Context Mode · ctx_index 및 ctx_search 응답 확인. 에이전트 연결은 별도입니다.'


def overview(page,bins):
    page.row('이 Mac · Apple Silicon','설치는 사용자 전용 경로에만 적용합니다. 외부 관리 도구와 실행 중인 에이전트는 변경하지 않습니다.')
    page.action('token-latest','최신 버전 조회','GitHub와 npm에서 정식 버전만 확인합니다. 프로젝트나 설정은 보내지 않습니다.',latest)
    for key in tools.LOCAL:
        expected=tools.VERSIONS[key]
        path=bins.get(key)
        if not path:
            page.row(LABELS[key],'미설치 · 검증판 '+expected)
            page.action('token-install-'+key,'설치',f'{key} {expected} · {tools.BIN}\n공식 배포 파일을 내려받아 해시를 확인합니다.'+
                        (' 전용 Node와 npm 의존성을 포함합니다.' if key in tools.NPM else ''),lambda k=key:install(k),expected)
            continue
        try:
            version=tools.version(Path(path))
        except (OSError,ValueError,subprocess.TimeoutExpired):
            page.row(LABELS[key],'실행 또는 버전 확인 실패 · '+path)
            continue
        source='MARU' if Path(path).parent==tools.BIN else '외부'
        page.row(LABELS[key],f'{source} 관리 · {version} · 검증판 {expected}\n{path}')
        if source=='MARU' and tools.upgradeable(key,version):
            page.action('token-update-'+key,'검증판으로 업데이트',f'{key} {version} → {expected} · 이전 폴더를 유지하고 실행 링크만 전환합니다.',
                        lambda k=key:install(k),[version,w.fingerprint(Path(path))])
        if key=='context-mode':
            page.action('token-context-check','MCP 응답 확인','로컬 서버의 도구 목록만 확인합니다.',lambda:context_probe(bins['context-mode']))
    page.row('자료 보호','에이전트 연결은 선택 사항입니다. 전체 로그·비밀·개인 자료는 넣지 마세요. 로컬 검색 결과도 대화에 포함되면 모델에 전송됩니다.')


def panel(page):
    if page.tab=='history':
        import lab_history
        return lab_history.panel(page)
    if page.tab=='stats':
        path=tools.executable('rtk')
        page.row('RTK 누적 통계',measurements(str(path)) if path else '도구 관리에서 RTK를 설치하세요.')
        if path:
            page.action('token-sample','압축 예시 측정','임시 폴더에서 합성 로그를 요약합니다. 사용 기록에는 합산하지 않습니다.',lambda:sample(str(path)))
        page.row('통계 범위','RTK가 집계한 명령만 포함합니다. Context Mode와 QMD의 실제 토큰 절감량은 미확인입니다.')
        return
    if page.tab=='repair':
        import lab_repair
        return lab_repair.panel(page)
    if page.tab in ('lab','solve'):
        import lab
        return lab.panel(page)
    if page.tab=='servers':
        token_servers.panel(page)
        return
    bins={k:str(path) for k in tools.LOCAL if (path:=tools.executable(k))}
    if page.tab=='agents':
        token_agents.panel(page,bins)
    elif page.tab=='index':
        code_graph.panel(page)
        token_docs.panel(page,bins)
    else:
        overview(page,bins)
