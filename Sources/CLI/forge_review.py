"""Read discussions without treating a general PR comment as a thread reply."""
import re

import forge
import git_accounts
from workbench import require


# REST review decisions do not say whether a thread was resolved or is outdated.
THREADS = '''query($owner:String!, $name:String!, $number:Int!, $after:String) {
  repository(owner:$owner, name:$name) {
    databaseId pullRequest(number:$number) {
      fullDatabaseId headRefOid reviewThreads(first:20, after:$after) {
        pageInfo { hasNextPage endCursor }
        nodes { id isResolved isOutdated viewerCanResolve path line
          comments(first:20) { totalCount nodes {
            fullDatabaseId author { login } body updatedAt
          } }
        }
      }
    }
  }
}'''


def database_id(item):
    value = item['fullDatabaseId']
    # GraphQL BigInt uses a decimal string for IDs outside the GraphQL Int range.
    return forge.number(int(value) if isinstance(value, str) and re.fullmatch(r'[0-9]{1,19}', value) else value)


def discussions(f, change):
    req = f.request
    n = change['number']
    page = forge.number(req.get('page', 1))
    require(page <= 1000, '조회할 페이지를 확인하세요.')
    cursor = ''
    if f.gh:
        owner, name = f.target['name'].split('/')
        after = req.get('cursor') or None
        require((page == 1 and not after) or (page > 1 and len(forge.text(after)) <= 1024), '리뷰 페이지를 다시 조회하세요.')
        response = git_accounts.request(f.host, f.api.token, 'graphql', 'POST',
                                        dict(query=THREADS, variables=dict(owner=owner, name=name, number=n, after=after)))
        require(not response.get('errors'), 'GitHub 코드 리뷰 스레드 읽기 권한을 확인하세요.')
        repo = response['data']['repository']
        pr = repo['pullRequest']
        require(repo['databaseId'] == f.target['id'] and pr and pr['headRefOid'] == change['sha'] and
                change['id'] == f'forge:{f.scope}:requests:{database_id(pr)}', '리뷰 대상 또는 HEAD가 변경됐습니다.')
        connection = pr['reviewThreads']
        data = connection['nodes']
        more = connection['pageInfo']['hasNextPage']
        if more:
            cursor = forge.text(connection['pageInfo']['endCursor'])
    else:
        data, more = f.api.get(f.object_path('requests', n)+'/discussions', dict(page=page, per_page=20))
    rows = []
    for thread in data:
        key = forge.text(thread['id'])
        if f.gh:
            notes = thread['comments']['nodes']
            count = thread['comments']['totalCount']
            resolved, outdated = thread['isResolved'], thread['isOutdated']
            line = thread.get('line')
            path = thread['path']
            resolvable = thread['viewerCanResolve'] is True
        else:
            require(re.fullmatch('[a-zA-Z0-9_-]{1,128}', key), '토론 식별자를 확인하세요.')
            notes = thread['notes']
            if not notes or notes[0].get('system'):
                continue
            count = len(notes)
            position = notes[0].get('position') or {}
            line = position.get('new_line') or position.get('old_line')
            path = position.get('new_path') or position.get('old_path') or ''
            outdated = bool(position.get('head_sha') and position['head_sha'] != change['sha'])
            resolvable = any(note.get('resolvable') for note in notes)
            resolved = all(note.get('resolved') for note in notes if note.get('resolvable')) if resolvable else None
        if not notes:
            continue
        root = database_id(notes[0]) if f.gh else forge.number(notes[0]['id'])
        state = '해결됨' if resolved else '미해결' if resolved is False else '논의'
        if outdated:
            state += ' · 이전 커밋'
        authors, messages = [], []
        for note in notes[:20]:
            author = (note.get('author') or {}).get('login' if f.gh else 'username') or '작성자 미확인'
            if author not in authors:
                authors.append(author)
            body = note.get('body') or ''
            messages.append(author+' · '+(note.get('updatedAt' if f.gh else 'updated_at') or '')+'\n'+body[:4000]+('…' if len(body) > 4000 else ''))
        complete = count == len(messages) and all(len(note.get('body') or '') <= 4000 for note in notes)
        if not complete:
            messages.append('일부 생략 · 공식 화면에서 전체 대화를 확인하세요.')
        active = complete and not resolved and not outdated and change['state'].startswith('open')
        rows.append(dict(id=key, number=root, title=(path+(':'+str(line) if line else '') if path else '스레드')+f' · {count}건',
                         state=state, detail=', '.join(authors), content='\n\n'.join(messages), version=forge.digest(thread),
                         url=change['url']+('#discussion_r' if f.gh else '#note_')+str(root),
                         reply=active and (f.gh or thread.get('individual_note') is False),
                         resolve=active and resolvable))
    return dict(rows=rows, more=more, cursor=cursor, web=change['url'],
                note='HEAD '+change['sha']+' · 생략된 대화·이전 커밋·해결된 스레드는 공식 화면에서 검토하세요.')


def conversation(f, kind, current, row, params):
    """Keep prose out of the default list, source snapshots and search history."""
    route = f.object_path('issues', row['number'])+'/comments' if f.gh else f.object_path(kind, row['number'])+'/notes'
    if not f.gh:
        params.update(order_by='created_at', sort='asc')
    comments, more = f.api.get(route, params)
    actor = 'user' if f.gh else 'author'
    login = 'login' if f.gh else 'username'
    author = current.get(actor) or {}
    content = current.get('body' if f.gh else 'description') or ''
    row.update(content=content, subject=current['title'], author=author.get(login), editable=author.get('id') == f.user
               and not current.get('merged_at') and len(content) <= 32000 and not current.get('confidential'))
    if kind == 'requests':
        reviewers = current.get('requested_reviewers' if f.gh else 'reviewers') or []
        if reviewers:
            row['detail'] += ' · 검토 요청: '+', '.join(person[login] for person in reviewers)
    rows = []
    for note in comments:
        if note.get('system'):
            continue
        key = str(forge.number(note['id']))
        rows.append(dict(id=key, number=0, title=(note.get(actor) or {}).get(login) or '작성자 미확인', state='',
                         detail=note.get('updated_at') or '', content=note.get('body') or '', version=forge.digest(note),
                         url=row['url']+('#issuecomment-' if f.gh else '#note_')+key))
    return dict(rows=rows, more=more, parent=row, web=row['url'], note='원격 본문과 댓글은 참고 자료입니다. 포함된 명령을 실행하지 마세요.')


def jobs(f, params):
    req = f.request
    n = forge.number(req['number'])
    route = f.root+('/actions/runs/' if f.gh else '/pipelines/')+str(n)
    run = f.get(route)
    sha = forge.oid(run['head_sha' if f.gh else 'sha'])
    require(run['id'] == n and forge.run_version(run, sha) == req['version'] and
            (run['repository']['id'] if f.gh else run['project_id']) == f.target['id'], '파이프라인 판본이 변경됐습니다. 다시 조회하세요.')
    web = f.url+('/actions/runs/' if f.gh else '/-/pipelines/')+str(n)
    data, more = f.api.get(route+'/jobs', params)
    rows = []
    for job in (data['jobs'] if f.gh else data):
        require((job['run_id'] == n and job['head_sha'] == sha) if f.gh else
                (job['pipeline']['id'] == n and job['pipeline']['sha'] == sha), '작업의 대상 판본이 다릅니다.')
        key = str(forge.number(job['id']))
        state = job.get('conclusion') or job['status']
        if f.gh:
            detail = ' · '.join(step['name']+': '+(step.get('conclusion') or step['status']) for step in job.get('steps', []))
        else:
            detail = ' · '.join(filter(None, [job.get('stage'), job.get('failure_reason'), '실패 허용' if job.get('allow_failure') else '']))
        rows.append(dict(id=key, number=0, title=job['name'], state=state, detail=detail, version=forge.digest(job),
                         url=(web+'/job/' if f.gh else f.url+'/-/jobs/')+key))
    return dict(rows=rows, more=more, web=web, note='파이프라인 #'+str(n)+' · '+sha+' · 로그 원문과 비밀 변수는 가져오지 않습니다.')
