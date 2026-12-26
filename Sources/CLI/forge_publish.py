"""One approval, one operation. Only a content fingerprint survives a lost response."""
import fcntl
import json
import os
import re
import time
from urllib.parse import quote
import uuid

import forge
import git_accounts
import runtime
import workbench
from workbench import require

STALE = '대상·계정·권한·브랜치 또는 원문 판본이 변경됐습니다. 다시 조회하세요.'
PENDING = '발행 확인 필요 · 같은 요청을 재전송하지 않습니다. 공식 화면에서 원격 결과를 확인하세요.'


def draft(req):
    title, body = req.get('title', '').strip(), req.get('body', '')
    if req.get('operation') != 'wiki':
        body = body.strip()
    require(body.strip() and len(body) <= 32000 and len(title) <= 200 and not re.search(r'[\x00-\x1f\x7f]', title), '제목은 한 줄 200자, 본문은 1~32,000자로 입력하세요.')
    value = title+'\n'+body
    require(not re.search(r'(?i)(?:\b(?:glpat-|gh[pousr]_|github_pat_|AKIA|sk-)[\w-]{12,}|-----BEGIN [\w ]*PRIVATE KEY|://[^/\s]+:[^/\s]+@|(?:password|token|secret|api[_-]?key)\s*[:=]\s*\S+|/(?:Users|home)/[^/\s]+/)', value),
            '키·인증 정보·개인 경로를 제거하세요.')
    require(not re.search(r'(?im)^\s*/[a-z]+\b', value), '슬래시 명령은 공식 화면에서 별도로 검토하세요.')
    require(req.get('close') is True or not re.search(r'(?i)\b(?:clos(?:e[sd]?|ing)|fix(?:es|ed|ing)?|resolv(?:e[sd]?|ing)|implement(?:s|ed|ing)?)\s*:?\s*(?:\S*#|https?://)', value), '이슈 자동 종료 문구를 별도로 승인하세요.')
    return title, body


def plan(f):
    req, gh = f.request, f.gh
    op = req['operation']
    target, source = f.target, f.source
    require(f.info['revision'] == req['revision'], STALE)
    require(f.base and not target['readOnly'] and target['visibility'] in ('public','internal','private'), '기준 브랜치·공개 범위·보관 또는 미러 상태를 확인하세요.')
    require(target['level'] >= 10 or (op == 'draft' and source['level'] >= 30 and target['visibility'] == 'public'), '게시 권한 미확인 · 서비스에서 역할과 인증 범위를 확인하세요.')
    title, body = ('','') if op == 'retry' else draft(req)
    method = 'POST'
    path = f.root
    before = ''
    guard = None
    if op == 'issue':
        require(title and target['issues'], '제목과 이슈 사용 권한을 확인하세요.')
        path += '/issues'
        payload = dict(title=title, body=body) if gh else dict(title=title, description=body)
    elif op == 'draft':
        branch = f.tree['branch']
        require(title and branch and source['level'] >= 30 and not source['readOnly'] and not (source == target and branch == target['branch']), '제목과 게시 가능한 작업 브랜치가 필요합니다.')
        guard = f.branch(f.route(source['name']), branch)
        require(guard['sha'] == f.tree['sha'] and guard['sha'] != f.info['base'], '로컬 변경을 검토하고 해당 브랜치를 먼저 게시하세요.')
        if gh:
            path += '/pulls'
            head = source['name'].split('/')[0]+':'+branch if source != target else branch
            payload = dict(title=title, body=body, head=head, base=target['branch'], draft=True)
        else:
            path = f.route(source['name'])+'/merge_requests'
            payload = dict(title='Draft: '+title, description=body, source_branch=branch,
                           target_branch=target['branch'], target_project_id=target['id'], remove_source_branch=False)
    elif op in ('comment','label'):
        kind = req['section']
        require(kind in ('issues','requests'), '이슈 또는 변경 요청을 선택하세요.')
        obj = f.object_path(kind, req['number'])
        current = f.get(obj)
        row = f.object(kind, current)
        require(row['id'] == req['object'] and row['version'] == req['version'] and 'pull_request' not in current, STALE)
        guard = row['version']
        before = row['title']+' · '+row['detail']
        if op == 'comment':
            path = f.object_path('issues', req['number'])+'/comments' if gh else obj+'/notes'
            payload = dict(body=body)
        else:
            require(not gh and kind == 'issues' and target['level'] >= 30, 'GitLab 프로젝트 보드 권한을 확인하세요.')
            require(title != body and not re.search(r'[,\n\r]', title+body) and body not in current['labels'] and
                    (not title or title in current['labels']), '현재 라벨과 이동할 라벨을 각각 확인하세요.')
            boards, more = f.api.get(f.root+'/boards', {'per_page': 100})
            candidates = [{col['label']['name'] for col in board.get('lists', []) if col.get('label')} for board in boards]
            require(not more and len([cols for cols in candidates if body in cols and (not title or title in cols)
                                      and set(current['labels']) & cols == ({title} if title else set())]) == 1,
                    '보드·컬럼이 없거나 매핑이 모호합니다. 공식 화면에서 비교하세요.')
            guard = [guard, boards]
            path, method = obj, 'PUT'
            payload = dict(add_labels=body)
            if title:
                payload['remove_labels'] = title
    elif op == 'wiki':
        require(not gh and target['level'] >= 30, 'GitLab Wiki 편집 권한을 확인하세요.')
        page = f.wiki(req['slug'])
        guard = page['version']
        require(req['version'] == guard, 'Wiki 원문이 변경됐습니다. 최초 원문·현재 원문·내 초안을 비교하세요.')
        before = page['content']
        require(body != before, '변경 내용이 없습니다.')
        method = 'PUT'
        path += '/wikis/'+quote(req['slug'], safe='')
        payload = dict(content=body, format='markdown')
    elif op == 'release':
        require(gh and target['level'] >= 30 and re.fullmatch(r'[\w.-]{1,120}', title), 'GitHub 릴리즈 권한과 기존 태그명을 확인하세요.')
        guard = f.get(path+'/git/ref/tags/'+quote(title, safe=''))['object']
        path += '/releases'
        payload = dict(tag_name=title, body=body, draft=True)
        before = title+' · '+forge.oid(guard['sha'])
    elif op == 'retry':
        require(source == target and target['level'] >= 30, 'Fork 또는 권한 미확인 파이프라인은 재실행하지 않습니다.')
        path += ('/actions/runs/' if gh else '/pipelines/')+str(forge.number(req['number']))
        item = f.get(path)
        sha = forge.oid(item['head_sha' if gh else 'sha'])
        state = item.get('conclusion') or item['status']
        guard = forge.digest([item['id'], sha, state, sha+' · '+(item.get('updated_at') or ''), item.get('run_attempt')])
        require(item['id'] == req['number'] and guard == req['version'] and state in ('failed','failure') and
                sha == f.tree['sha'] and (item.get('head_repository', {}).get('id') == target['id'] and item.get('event') == 'push'
                if gh else item.get('project_id') == target['id'] and item.get('source') == 'push'), STALE)
        before = f'#{item["id"]} · {sha} · {state}'
        path += '/rerun-failed-jobs' if gh else '/retry'
        payload = {} if gh else None
    else:
        raise ValueError('지원되는 게시 종류를 선택하세요.')
    return dict(method=method, route=path[1:], payload=payload, before=before, guard=forge.digest(guard))


def reconcile(f, change):
    """Only positive remote evidence settles an ambiguous POST; absence never permits retry."""
    op = f.request['operation']
    if op not in ('issue', 'draft', 'comment'):
        return None
    gh = f.gh
    route = '/'+change['route']
    params = dict(per_page=50)
    if op != 'comment':
        params.update(dict(state='all', sort='created', direction='desc') if gh else
                      dict(scope='all', order_by='created_at', sort='desc'))
        if op == 'draft' and not gh:
            route = f.root+'/merge_requests'
    expected = change['payload']
    for row in f.get(route, params):
        author = row.get('user' if gh else 'author') or {}
        if author.get('id') != f.user or 'pull_request' in row:
            continue
        if not all(row.get(key) == expected[key] for key in ('title', 'body', 'description') if key in expected):
            continue
        if op == 'draft':
            if gh:
                if (row['head']['repo']['id'] != f.source['id'] or row['head']['ref'] != f.tree['branch']
                        or row['base']['ref'] != f.target['branch']):
                    continue
            elif (row['source_project_id'] != f.source['id'] or row['source_branch'] != f.tree['branch']
                  or row['target_branch'] != f.target['branch']):
                continue
        return forge.number(row.get('number') or row.get('iid') or row['id'])
    return None


def run(f, publish):
    req = f.request
    require(req.get('reviewed') is True, '공개 범위·민감정보와 실행 영향을 먼저 검토하세요.')
    change = plan(f)
    # A new preview never releases an ambiguous or already submitted write.
    fingerprint = forge.digest([f.scope, change['method'], change['route'], change['payload'],
                                change['guard'] if req['operation'] == 'retry' else None])
    version = forge.digest([req['revision'], req.get('close'), change])
    directory = workbench.STATE.parent/'forge'
    require(directory.resolve() == directory, '게시 기록 경로를 확인하세요.')
    directory.mkdir(mode=0o700, exist_ok=True, parents=True)
    info = directory.stat()
    require(info.st_uid == os.getuid() and not info.st_mode & 0o077, '게시 기록 폴더 권한을 확인하세요.')
    record = directory/fingerprint
    with os.fdopen(os.open(directory/'.lock', os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600), 'w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        require(not record.is_symlink(), '게시 기록 경로를 확인하세요.')
        saved = json.loads(record.read_bytes()) if record.exists() else {}
        if saved.get('state') == 'pending':
            require(not publish, PENDING)
            # Do not hold the directory lock during a remote read.
            fcntl.flock(lock, fcntl.LOCK_UN)
            found = reconcile(f, change)
            require(found, PENDING)
            runtime.write(record, json.dumps(dict(state='sent')))
            raise ValueError(f'원격에서 일치하는 게시물 #{found}을 확인했습니다. 재전송하지 않았습니다.')
        require(saved.get('state') != 'sent', '이미 제출한 내용입니다. 원격 결과를 조회하세요.')
        if not publish:
            ticket = uuid.uuid4().hex
            runtime.write(record, json.dumps(dict(state='preview', version=version, ticket=ticket, expires=time.time()+300)))
            return dict(ticket=ticket, before=change['before'], route=change['route'], method=change['method'],
                        preview=json.dumps(change['payload'], ensure_ascii=False, indent=2))
        require(saved.get('state') == 'preview' and saved['version'] == version and saved['expires'] > time.time()
                and saved['ticket'] == req.get('ticket'), '게시 승인이 만료됐거나 내용이 다릅니다. 다시 검토하세요.')
        forge.allowed()
        require(f.remote in forge.remotes(f.folder) and forge.local(f.folder, req['path']) == f.tree and
                git_accounts.token(f.host) == f.api.token, STALE)
        if req['operation'] == 'wiki':
            require(f.wiki(req['slug'])['version'] == req['version'], STALE)
        runtime.write(record, json.dumps(dict(state='pending')))
    try:
        result = git_accounts.request(f.host, f.api.token, change['route'], change['method'], change['payload'])
    except (ValueError, OSError):
        raise ValueError(PENDING) from None
    runtime.write(record, json.dumps(dict(state='sent')))
    value = result.get('number') or result.get('iid') or result.get('id') if isinstance(result, dict) else None
    return dict(message='서비스가 요청을 수락했습니다. 원격 목록에서 결과를 확인하세요.' + (' · '+str(value) if type(value) is int else ''))
