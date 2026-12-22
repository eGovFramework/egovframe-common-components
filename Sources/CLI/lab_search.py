"""Bounded retrieval for a user-approved question; never run project commands."""
import json
import sys
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

if __name__=='__main__':
    sys.dont_write_bytecode = True
    sys.path.insert(0,str(Path(__file__).resolve().parent))

import ax_knowledge
import code_graph
import ops
import token_docs as docs
import token_runtime as tools
from workbench import require

PUBLIC = ops.ROOT / 'PublicTools'
LIMIT = 480


def clean(text):
    require(not ax_knowledge.SENSITIVE.search(text) and not docs.SECRET.search(text),
            '민감정보가 의심되는 입력 또는 검색 결과입니다. 비밀값을 제거하세요.')
    return ' '.join(text.split())


def keywords(question):
    words = re.findall(r'[\w][\w-]{1,55}', question)
    return list(dict.fromkeys(words))[:6]


def symbols(folder, words):
    cli = shutil.which('codegraph')
    if not cli or not (folder/'.codegraph/codegraph.db').is_file():
        return []
    require(code_graph.safe_index(folder), '연결된 CodeGraph 인덱스는 사용할 수 없습니다.')
    data = code_graph.status(cli, folder)
    require(not data.get('worktreeMismatch') and not data.get('rebuildInProgress') and
            not any((data.get('pendingChanges') or {}).values()), 'CodeGraph 인덱스를 먼저 동기화하세요.')
    names = [w for w in words if w.isascii() and w.isidentifier()]
    for word in sorted(names, key=lambda w: ('_' not in w, -len(w)))[:2]:
        result = json.loads(code_graph.run(cli,'query',word,'--json','--limit','2','--path',folder))
        hits = []
        for row in result:
            node = row['node']
            path = Path(node['filePath'])
            if path.is_absolute() or any(not docs._allowed(part) for part in path.parts):
                continue
            where = f"{path}:{node['startLine']}"
            hits.append(('CodeGraph · '+where, f"{node['kind']} {node['name']}{node.get('signature') or ''}"))
        if hits:
            return hits
    return []


def documents(folder, words):
    cli = tools.executable('qmd')
    if cli and docs.mcp_config(folder):
        root = docs._location(folder)
        state = docs._state(root)
        terms = [w for w in words if w.isascii()]
        queries = [words]
        if terms and terms != words:
            queries.append(terms)
        for query in queries:
            found = docs._search(str(cli), folder, root, state, ' '.join(query)[:150])
            if found.startswith('docs/'):
                return [('QMD · '+row.split('\n',1)[0], row.partition('\n')[2])
                        for row in found.split('\n\n')[:2]]
    if folder != PUBLIC:
        result = ax_knowledge.retrieve(folder,' '.join(words)[:150])
        return [('Markdown · '+line.partition(' · ')[0],line.partition(' · ')[2])
                for line in result.splitlines()[:2]]
    return []


def log_context(text, words):
    """Short-lived MCP store in a private directory; no URL fetch or model-supplied tool calls."""
    node = tools.ROOT/'node/bin/node'
    module = tools.ROOT/('context-mode-'+tools.VERSIONS['context-mode'])/'node_modules/context-mode/cli.mjs'
    if not (node.is_file() and module.is_file()):
        return ''
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(HOME=tmp, PATH=str(node.parent)+':/usr/bin:/bin', TMPDIR=tmp,
                   XDG_CACHE_HOME=tmp, XDG_DATA_HOME=tmp, XDG_CONFIG_HOME=tmp)
        # Drive stdio in a bounded child: the parent can time out even on a partial line.
        result = subprocess.run([sys.executable,'-I','-B',Path(__file__).resolve(),node,module],
                                input=json.dumps([text,words]),text=True,cwd=tmp,env=env,
                                capture_output=True,timeout=15)
        require(result.returncode==0, 'Context Mode 로컬 검색 실패 · 연결과 설치 버전을 확인하세요.')
        return result.stdout.strip()[:LIMIT]


def _session(node, module):
    text, words = json.load(sys.stdin)
    with subprocess.Popen([node,module,'server','--agent','omp'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL,text=True) as proc:
        def rpc(seq, method, params):
            request = dict(jsonrpc='2.0',method=method,params=params)
            if seq:
                request['id'] = seq
            print(json.dumps(request),file=proc.stdin,flush=True)
            if seq:
                for line in proc.stdout:
                    response = json.loads(line)
                    if response.get('id') == seq:
                        return response['result']
                raise ValueError('MCP 연결 종료')
        try:
            rpc(1,'initialize',dict(protocolVersion='2025-06-18',capabilities={},clientInfo=dict(name='MARU',version='1')))
            rpc(None,'notifications/initialized',{})
            for seq, name, args in [(2,'ctx_index',dict(content=text)),(3,'ctx_search',dict(queries=words[:3]))]:
                result = rpc(seq,'tools/call',dict(name=name,arguments=dict(args,source='log')))
                require(not result.get('isError'),'MCP 검색 실패')
            print(result['content'][0]['text'][:LIMIT])
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.kill()


def retrieve(folder, value):
    question, _, log = value.strip().partition('\n')
    require(0 < len(question) <= 240 and question.isprintable(), '첫 줄에 질문을 240자 이내로 입력하세요.')
    clean(value)
    words = keywords(question)
    require(words, '두 글자 이상의 검색어를 입력하세요.')
    notes = []
    if log.strip():
        rtk = tools.executable('rtk')
        if rtk:
            with tempfile.TemporaryDirectory() as tmp:
                run = subprocess.run([rtk,'log'],cwd=tmp,env={'PATH':'/usr/bin:/bin','HOME':tmp},
                                     input=log,text=True,capture_output=True,timeout=10)
                require(not run.returncode,'RTK 요약 실패')
                if run.stdout.strip() and len(run.stdout)<len(log):
                    notes.append(('RTK · 입력 로그',run.stdout))
        excerpt = log_context(log, words)
        if excerpt:
            notes.append(('Context Mode · 입력 로그',excerpt))
        if not notes:
            notes.append(('입력 로그',log))
    if folder:
        docs._location(folder)
        notes.extend(symbols(folder,words))
        notes.extend(documents(folder,words))
    elif PUBLIC.is_dir():
        notes.extend(documents(PUBLIC,words))
    combined = (question+' '+log).casefold()
    if ('context-mode' in combined or 'ctx_index' in combined) and (cli:=tools.executable('context-mode')):
        help_text = tools.run(cli,'--help',timeout=8)
        syntax = next((line.strip() for line in help_text.splitlines() if 'server [--agent' in line),None)
        if syntax:
            notes.insert(0,('Context Mode · 로컬 도움말',syntax))
    require(notes, '일치하는 근거가 없습니다. 심볼·문서 키워드를 바꾸거나 두 번째 줄부터 로그를 붙여 넣으세요.')
    return question, [(clean(source)[:140],clean(text)[:LIMIT]) for source,text in notes[:5]]


if __name__=='__main__':
    _session(*sys.argv[1:])
