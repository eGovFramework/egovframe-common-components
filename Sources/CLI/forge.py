"""Explicit repository-scoped contribution reads. No credentials in requests or results."""
import hashlib
import http.client
import json
import re
import subprocess
from pathlib import Path
from urllib.parse import quote

import git_accounts
import git_clone
import network
import portfolio
import project_trees
import remote_browser as browser
import runtime
from workbench import require


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def remotes(folder):
    config = folder/'.git/config'
    if config.parent.is_symlink() or config.is_symlink():
        return []
    hosts = git_accounts.hosts()
    alias = ''
    found = {}
    for line in runtime.read(config).splitlines():
        line = line.strip()
        if line.startswith('['):
            match = re.fullmatch(r'\[remote\s+"([\w./-]+)"\]', line, re.I)
            alias = match[1] if match else ''
        elif alias and (match := re.fullmatch(r'url\s*=\s*(.+)', line, re.I)):
            try:
                _, host, name = git_clone.remote(match[1].removeprefix('"').removesuffix('"'))
                browser.repository(name, host == 'github.com')
            except (ValueError, browser.BrowserError):
                continue
            if host in hosts:
                key = digest([alias, host, name])
                found[key] = dict(id=key, name=name, host=host, alias=alias)
    return list(found.values())


def allowed():
    key, profile = network.read_profile()
    require(key == 'personal' and profile.get('github') is True,
            '개발환경의 Git 서비스 외부 연결 허용 설정을 확인하세요.')


def number(value):
    require(type(value) is int and value > 0, '원격 객체 번호를 확인하세요.')
    return value


def text(value):
    require(isinstance(value, str) and value.strip() and not re.search(r'[\x00-\x1f\x7f]', value), '원격 식별자를 확인하세요.')
    return value


def local(folder, path):
    row = next((r for r in portfolio.worktrees(folder) if r['path'] == path), None)
    require(row, '워크트리가 변경되었습니다.')
    tree = project_trees.checkout(folder, row)
    branch = project_trees.git(tree, 'branch', '--show-current')
    sha = project_trees.git(tree, 'rev-parse', '--verify', 'HEAD') if row['commit'] else ''
    return dict(key=project_trees.registration(folder, tree), branch=branch, sha=sha, path=path)


def oid(value):
    require(isinstance(value, str) and re.fullmatch('[0-9a-f]{40}|[0-9a-f]{64}', value), '커밋 SHA를 확인하세요.')
    return value


def run_version(item, sha):
    return digest([item['id'], sha, item.get('conclusion') or item['status'], sha+' · '+(item.get('updated_at') or ''), item.get('run_attempt')])


class Forge:
    def __init__(self, folder, request):
        self.folder = folder
        self.request = request
        self.remote = next((r for r in remotes(folder) if r['id'] == request['remote']), None)
        require(self.remote, '등록된 원격 주소를 다시 선택하세요.')
        self.host = self.remote['host']
        self.gh = self.host == 'github.com'
        self.tree = local(folder, request['path'])
        allowed()
        _, active, secret = git_accounts.credentials(self.host)
        require(active and secret, 'Git 계정에서 이 호스트의 키체인 로그인을 확인하세요.')
        self.api = browser.Browser(self.host, secret)
        user = self.get('/user')
        login = text(user['login' if self.gh else 'username'])
        require(login.casefold() == active.casefold(), '활성 계정이 다릅니다. 로그인을 확인하세요.')
        self.user = number(user['id'])
        self.source = self.repo(self.remote['name'])
        parent = self.source.pop('parent')
        self.target = self.source
        if parent:
            self.target = self.repo(parent['name'])
            require(self.target['id'] == parent['id'] and self.target['id'] != self.source['id'], 'Fork 원본이 변경됐습니다.')
            self.target.pop('parent')
        self.root = self.route(self.target['name'])
        self.url = 'https://' + self.host + '/' + browser.repository(self.target['name'], self.gh)
        self.base = self.branch(self.root, self.target['branch']) if self.target['branch'] else None
        self.scope = f'{self.host}:{self.user}:{self.target["id"]}'
        self.info = dict(host=self.host, account=login, user=self.user, source=self.source, target=self.target,
                         base=self.base['sha'] if self.base else '', tree=self.tree, url=self.url,
                         protected=self.base.get('protected') if self.base else None)
        self.info['revision'] = digest([self.remote, self.info, self.base])

    def get(self, path, params=None):
        return self.api.get(path, params)[0]

    def route(self, name):
        encoded = browser.repository(name, self.gh)
        return '/repos/' + encoded if self.gh else '/projects/' + quote(name, safe='')

    def repo(self, name):
        data = self.get(self.route(name))
        field = 'full_name' if self.gh else 'path_with_namespace'
        require(text(data[field]).casefold() == name.casefold(), '저장소 이전·개명 여부를 확인하세요.')
        parent = data.get('parent' if self.gh else 'forked_from_project')
        require(not data.get('fork') or parent, 'Fork 원본을 확인할 수 없습니다.')
        if parent:
            parent = dict(id=number(parent['id']), name=text(parent[field]))
        permissions = data.get('permissions') or {}
        if self.gh:
            level = next((i for i, k in [(50,'admin'), (40,'maintain'), (30,'push'), (20,'triage'), (10,'pull')]
                          if permissions.get(k) is True), 0)
        else:
            level = max((permissions.get(k) or {}).get('access_level', 0) for k in ('project_access','group_access'))
        return dict(id=number(data['id']), name=data[field], branch=data.get('default_branch') or '', parent=parent,
                    visibility=data.get('visibility') or 'unknown', level=level, permissions=digest(permissions),
                    readOnly=bool(data.get('archived') or data.get('disabled') or data.get('mirror') or data.get('mirror_url')),
                    issues=data.get('has_issues' if self.gh else 'issues_enabled') is True)

    def branch(self, root, name):
        row = self.get(root + ('/branches/' if self.gh else '/repository/branches/') + quote(text(name), safe=''))
        require(row['name'] == name, '원격 브랜치가 변경되었습니다.')
        protection = row.get('protection') or {}
        checks = protection.get('required_status_checks') or {}
        return dict(sha=oid(row['commit']['sha' if self.gh else 'id']), protected=row.get('protected'),
                    protection=digest(protection), contexts=checks.get('contexts') or [])

    def object_path(self, kind, n):
        return self.root + ('/issues/' if kind == 'issues' else '/pulls/' if self.gh else '/merge_requests/') + str(number(n))

    def object(self, kind, row):
        n = number(row['number' if self.gh else 'iid'])
        issue = kind == 'issues'
        tag = '#' if issue or self.gh else '!'
        route = ('issues/' if issue else 'pull/' if self.gh else 'merge_requests/') + str(n)
        labels = [v['name'] if isinstance(v, dict) else v for v in row.get('labels', [])]
        people = [v['login' if self.gh else 'username'] for v in row.get('assignees', [])]
        head = '' if issue else (row['head']['sha'] if self.gh else row['sha'])
        state = row['state'] + (' · 초안' if row.get('draft') else '')
        if row.get('merged_at'):
            state = 'merged'
        detail = ' · '.join(filter(None, [row.get('updated_at'), ', '.join(labels), ', '.join(people), head,
                                           row.get('mergeable_state') or row.get('detailed_merge_status')]))
        direction = None
        if not issue:
            if self.gh:
                head_repo = row['head'].get('repo') or {}
                base = row.get('base') or {}
                direction = [head_repo.get('id'), row['head'].get('ref'), (base.get('repo') or {}).get('id'), base.get('ref')]
                origin = head_repo.get('full_name') or '원격 미확인'
            else:
                direction = [row.get(k) for k in ('source_project_id', 'source_branch', 'target_project_id', 'target_branch')]
                origin = '프로젝트 '+str(direction[0] or '미확인')
            if direction[1] and direction[3]:
                detail += f' · {origin}:{direction[1]} → {self.target["name"]}:{direction[3]}'
            if row.get('mergeable') is False or row.get('has_conflicts'):
                detail += ' · 충돌 확인 필요'
        if row.get('confidential'):
            detail += ' · 비공개 이슈'
        return dict(id=f'forge:{self.scope}:{kind}:{number(row["id"])}', number=n, title=f'{tag}{n} '+row['title'],
                    state=state, detail=detail, sha=head, url=self.url+('' if self.gh else '/-')+'/'+route,
                    version=digest([row['id'], row.get('updated_at'), row['state'], row['title'], head, labels, people,
                                    row.get('body' if self.gh else 'description'), direction, row.get('draft'),
                                    row.get('confidential'), row.get('merged_at'), (row.get('user' if self.gh else 'author') or {}).get('id')]))

    def selected(self, kind, *, resume=False):
        req = self.request
        require(kind in ('issues', 'requests'), '이슈 또는 변경 요청을 선택하세요.')
        require(req['object'].startswith(f'forge:{self.scope}:{kind}:'), '계정·원격 저장소 또는 객체 종류가 다릅니다.')
        current = self.get(self.object_path(kind, req['number']))
        row = self.object(kind, current)
        require(row['number'] == req['number'] and row['id'] == req['object'] and 'pull_request' not in current and
                (resume or row['version'] == req['version']), '이슈 또는 변경 요청이 갱신됐습니다. 목록에서 다시 선택하세요.')
        return current, row

    def wiki(self, slug):
        require(not self.gh and self.info['revision'] == self.request['revision'], 'Wiki 대상을 다시 확인하세요.')
        require(all(part not in ('', '.', '..') for part in text(slug).split('/')), 'Wiki 경로를 확인하세요.')
        page = self.get(self.root+'/wikis/'+quote(slug, safe=''))
        require(page['slug'] == slug and page['format'] == 'markdown' and isinstance(page['content'], str)
                and len(page['content']) <= 32000, '원본 경로 또는 형식을 확인하세요. 32,000자 이하 Markdown만 편집할 수 있습니다.')
        return dict(version=digest(page), content=page['content'], title=text(page['title']))

    def listing(self):
        req = self.request
        kind = req['section']
        page = number(req.get('page', 1))
        require(page <= 1000, '조회할 페이지를 확인하세요.')
        params = dict(page=page, per_page=20)
        gh = self.gh
        note = ''
        web = self.url + ('/' if gh else '/-/')
        if kind in ('issues', 'requests'):
            if req.get('object'):
                _, item = self.selected(kind, resume=True)
                return dict(rows=[item], more=False, web=item['url'], note='연결한 작업의 현재 원격 판본 · 로컬 기록은 승인할 때만 갱신됩니다.')
            suffix = '/issues' if kind == 'issues' else '/pulls' if gh else '/merge_requests'
            params.update(dict(state='all', sort='updated', direction='desc') if gh else dict(order_by='updated_at', sort='desc', scope='all'))
            data, more = self.api.get(self.root+suffix, params)
            rows = [self.object(kind, row) for row in data if 'pull_request' not in row]
            return dict(rows=rows, more=more, web=web+suffix[1:], note='목록 기준 · 다음 페이지에 다른 결과가 있을 수 있습니다.')
        if kind == 'projectFields':
            import forge_board
            return forge_board.fields(self)
        import forge_review
        if kind in ('issueDetail', 'requestDetail'):
            parent = 'issues' if kind == 'issueDetail' else 'requests'
            current, row = self.selected(parent)
            return forge_review.conversation(self, parent, current, row, params)
        if kind == 'jobs':
            return forge_review.jobs(self, params)
        if kind in ('reviews', 'threads', 'checks', 'statuses'):
            n = number(req['number'])
            _, change = self.selected('requests')
            sha = oid(change['sha'])
            web = change['url']
            note = 'HEAD '+sha+' · 필수 검사 전체와 병합 권한은 공식 화면에서 별도 확인하세요.'
            if kind in ('checks', 'statuses') and self.base and self.base['contexts']:
                note += ' · 기본 브랜치 공개 필수 검사: '+', '.join(self.base['contexts'])
            if kind == 'threads' or (kind == 'reviews' and not gh):
                return forge_review.discussions(self, change)
            if kind == 'reviews':
                suffix = f'/pulls/{n}/reviews'
            elif kind == 'statuses':
                require(gh, 'GitLab 파이프라인에서 확인하세요.')
                suffix = '/commits/'+sha+'/statuses'
                note += ' · 상태 이력은 같은 이름의 과거 결과를 포함합니다.'
            else:
                suffix = '/commits/'+sha+'/check-runs' if gh else f'/merge_requests/{n}/pipelines'
        elif kind == 'pipelines':
            suffix = '/actions/runs' if gh else '/pipelines'
            web += 'actions' if gh else 'pipelines'
        elif kind == 'releases':
            suffix = '/releases'
            web += 'releases'
        elif kind in ('boards','wiki'):
            web += ('projects' if gh else 'boards') if kind == 'boards' else ('wiki' if gh else 'wikis/home')
            if gh and kind == 'wiki':
                return dict(rows=[], more=False, web=web, note='웹 전용 · 별도 Wiki Git 저장소의 쓰기 권한과 이력을 확인하세요.')
            if gh:
                owner, name = self.target['name'].split('/')
                query = '''query($owner:String!, $name:String!) {
                  repository(owner:$owner, name:$name) {
                    projectsV2(first:50) { pageInfo { hasNextPage }
                      nodes { id title number closed url fields(first:30) { nodes {
                        ... on ProjectV2FieldCommon { name }
                      } } }
                    }
                  }
                }'''
                response = git_accounts.request(self.host, self.api.token, 'graphql', 'POST',
                                                dict(query=query, variables=dict(owner=owner, name=name)))
                require(not response.get('errors'), 'GitHub Projects 읽기 권한 또는 조직 정책을 확인하세요.')
                projects = response['data']['repository']['projectsV2']
                rows = []
                for project in projects['nodes']:
                    link = project['url']
                    require(re.fullmatch(r'https://github\.com/(?:orgs|users)/[\w.-]+/projects/[0-9]+', link),
                            'GitHub 프로젝트 주소를 확인하세요.')
                    rows.append(dict(id=project['id'], number=number(project['number']), title=project['title'],
                                     detail=' · '.join(field['name'] for field in project['fields']['nodes'] if field),
                                     state='종료' if project['closed'] else '진행', url=link, version=digest(project)))
                note = 'Projects v2 · 이슈 조회에서 연결된 프로젝트의 단일 선택 필드를 비교·변경할 수 있습니다.'
                if projects['pageInfo']['hasNextPage']:
                    note += ' · 처음 50개만 표시'
                return dict(rows=rows, more=False, web=web, note=note)
            suffix = '/boards' if kind == 'boards' else '/wikis'
        elif kind == 'rules':
            sha = oid(self.info['base'])
            suffix = '/git/trees/'+sha if gh else '/repository/tree'
            if gh:
                params = {'recursive': 1}
            else:
                params.update(ref=sha, recursive='true')
            note = '기준 '+sha+' · 조직 정책·DCO·CLA·필수 서명은 별도 확인하세요.'
            web += 'tree/'+sha
        else:
            raise ValueError('원격 조회 영역을 선택하세요.')
        data, more = self.api.get(self.root+suffix, params)
        if gh and kind in ('rules','checks','pipelines'):
            if kind == 'rules':
                more = False
                if data.get('truncated'):
                    note += ' · 일부 경로 생략'
            data = data[{'rules':'tree','checks':'check_runs','pipelines':'workflow_runs'}[kind]]
        rows = []
        for item in data:
            state = item.get('conclusion') or item.get('status') or item.get('state') or ''
            title = item.get('name') or item.get('title') or str(item.get('id', ''))
            detail = item.get('updated_at') or ''
            version = ''
            link = web
            downloads = []
            content = None
            if kind == 'rules':
                title = item['path']
                if item['type'] != 'blob' or not re.search(r'(^|/)(CONTRIBUTING|CODE_OF_CONDUCT|SECURITY|LICENSE|CODEOWNERS|CHANGELOG|DCO|CLA|issue_template|pull_request_template|merge_request_template|development)(?:s)?(?:[./]|$)', title, re.I):
                    continue
                link = self.url+('/blob/' if gh else '/-/blob/')+sha+'/'+quote(title)
                detail = item.get('sha') or item['id']
            elif kind == 'reviews':
                title = (item.get('user') or {}).get('login') or title
                detail = ' · '.join(filter(None, [item.get('submitted_at'), item.get('commit_id'), '이전 커밋' if item.get('commit_id') != sha else '현재 HEAD']))
                content = item.get('body') or ''
                link += '#pullrequestreview-'+str(number(item['id']))
            elif kind == 'statuses':
                title = item['context']
                detail = ' · '.join(filter(None, [detail, item.get('description')]))
                link += '/checks'
            elif kind in ('checks','pipelines'):
                head = oid(item['head_sha' if gh else 'sha'])
                if kind == 'checks' and head != sha:
                    continue
                title = f'#{number(item["id"])} '+title
                detail = head+' · '+detail
                version = run_version(item, head)
                if kind == 'pipelines':
                    link = web+('/runs/' if gh else '/')+str(item['id'])
                elif gh:
                    link = self.url+'/runs/'+str(item['id'])
                else:
                    link = self.url+'/-/pipelines/'+str(item['id'])
            elif kind == 'boards':
                detail = ' → '.join((col.get('label') or {}).get('name', '') for col in item.get('lists', []))
                link += '/'+str(number(item['id']))
            elif kind == 'wiki':
                detail = text(item['slug'])
                link = self.url+'/-/wikis/'+quote(detail)
            elif kind == 'releases':
                title = item['tag_name']+' · '+title
                state = '초안' if item.get('draft') else '게시'
                assets = item.get('assets') or ([] if gh else {})
                if gh:
                    downloads = [dict(name=a['name'], size=a['size'], digest=a['digest']) for a in assets[:20]
                                 if re.fullmatch('sha256:[0-9a-f]{64}', a.get('digest') or '')]
                detail = ' · '.join(a['name']+' '+(a.get('digest') or '체크섬 미확인') for a in (assets if gh else assets.get('links', []))[:20])
                link += '/'+('tag/' if gh else '')+quote(item['tag_name'], safe='')
            rows.append(dict(id=digest([kind, item.get('id'), title, detail]), number=item.get('id') if kind == 'pipelines' else 0,
                             title=title, detail=detail, state=state, url=link, version=version, assets=downloads, content=content))
        return dict(rows=rows, more=more, web=web, note=note)


def command(folder, action, req):
    require(isinstance(req, dict), '원격 요청을 확인하세요.')
    if action == 'forge-local':
        return dict(remotes=remotes(folder))
    if action == 'forge-templates':
        from forge_templates import templates
        remote = next((r for r in remotes(folder) if r['id'] == req.get('remote')), None)
        require(remote and req.get('operation') in ('issue','draft'), '원격 저장소와 양식 종류를 확인하세요.')
        tree = local(folder, req.get('path'))
        require(tree['sha'] == req.get('treeSHA') and tree['key'] == req.get('treeKey'), '워크트리 판본을 다시 확인하세요.')
        return templates(Path(tree['path']), remote['host'] == 'github.com', req['operation'] == 'draft')
    require(action in ('forge-read','forge-preview','forge-publish','forge-wiki'), '원격 작업을 확인하세요.')
    try:
        forge = Forge(folder, req)
        if action == 'forge-read':
            result = forge.listing()
            result['info'] = forge.info
        elif action == 'forge-wiki':
            result = forge.wiki(req['slug'])
        else:
            import forge_publish
            result = forge_publish.run(forge, action == 'forge-publish')
        require(forge.api.token not in json.dumps(result, ensure_ascii=False), '비공개 인증 정보가 포함된 응답입니다.')
        return result
    except browser.BrowserError as error:
        raise ValueError(str(error)) from None
    except (OSError, http.client.HTTPException, subprocess.TimeoutExpired):
        raise ValueError('연결·인증서·워크트리를 확인하세요. 게시 중이었다면 원격에서 결과를 대조하세요.') from None
