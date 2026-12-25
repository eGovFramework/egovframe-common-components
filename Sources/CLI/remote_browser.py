"""Read-only GitHub/GitLab browser. Never follow links supplied by a server."""
import http.client
import json
import re
import sys
from pathlib import Path
from urllib.parse import quote, urlencode

sys.path.insert(0, str(Path(__file__).resolve().parent))

PAGE = 30
PREVIEW = 96 * 1024
MAX_JSON = 6 * 1024 * 1024


class BrowserError(Exception):
    pass


class _NotFound(BrowserError):
    pass


def segment(value):
    if not value or value in ('.', '..') or '/' in value or '\\' in value or any(ord(c) < 32 for c in value):
        raise BrowserError('잘못된 원격 경로입니다.')
    return quote(value, safe='')


def repository(name, github):
    parts = name.split('/')
    if len(parts) < 2 or (github and len(parts) != 2) or not all(re.fullmatch(r'[\w.+-]+', p) for p in parts):
        raise BrowserError('저장소 주소를 확인하세요.')
    return '/'.join(map(segment, parts))


def preview(data):
    cut = len(data) > PREVIEW
    data = data[:PREVIEW]
    try:
        text = data.decode('utf-8')
    except UnicodeDecodeError as error:
        if not cut or error.reason != 'unexpected end of data':
            raise BrowserError('바이너리 또는 UTF-8이 아닌 파일입니다.')
        text = data[:error.start].decode('utf-8')
    if '\x00' in text:
        raise BrowserError('바이너리 파일은 미리 볼 수 없습니다.')
    return {'text': text, 'notice': '처음 96 KiB만 표시합니다.' if cut else ''}


def _oid(value):
    if not re.fullmatch('[a-f0-9]{40}|[a-f0-9]{64}', value):
        raise BrowserError('Git 객체 ID가 올바르지 않습니다.')
    return value


class Browser:
    def __init__(self, host, token):
        self.host = host
        self.github = host == 'github.com'
        self.token = token
        self.viewer = None

    def get(self, endpoint, params=None, raw=None):
        host = 'api.github.com' if self.github else self.host
        url = ('' if self.github else '/api/v4') + endpoint
        if params:
            url += '?' + urlencode(params)
        headers = {'Accept': raw or 'application/json', 'User-Agent': 'MARU-WorkBench',
                   'Authorization': 'Bearer ' + self.token}
        conn = http.client.HTTPSConnection(host, timeout=12)
        try:
            conn.request('GET', url, headers=headers)
            response = conn.getresponse()
            if response.status == 404:
                raise _NotFound('대상이 없거나 읽기 권한이 없습니다.')
            if response.status != 200:
                raise BrowserError({401: '로그인을 갱신하세요.', 403: '접근 권한 또는 API 호출 한도를 확인하세요.',
                                    429: '호출 한도에 도달했습니다. 잠시 후 다시 시도하세요.'}
                                   .get(response.status, '원격 조회 실패 (HTTP %d)' % response.status))
            if raw:
                return preview(response.read(PREVIEW + 1))
            data = response.read(MAX_JSON + 1)
            if len(data) > MAX_JSON:
                raise BrowserError('응답이 너무 큽니다. 웹에서 확인하세요.')
            result = json.loads(data)
            link = response.getheader('Link')
            page = response.getheader('X-Next-Page')
            more = bool(page) if page is not None else ('rel="next"' in link if link else isinstance(result, list) and len(result) == PAGE)
            return result, more
        finally:
            conn.close()

    def repo_row(self, item):
        gh = self.github
        name = item['full_name' if gh else 'path_with_namespace']
        repository(name, gh)
        group = item['owner']['type'] == 'Organization' if gh else item['namespace']['kind'] == 'group'
        fork = bool(item.get('fork') or item.get('forked_from_project'))
        owned = not group and name.rsplit('/',1)[0].casefold() == self.viewer.casefold()
        category = 'public' if fork else 'personal' if owned else 'si'
        return dict(id=name, detail=(item.get('description') or '')[:400], category=category,
                    visibility=item.get('visibility') or ('private' if item.get('private') else 'public'),
                    fork=fork, archived=bool(item.get('archived')),
                    branch=item.get('default_branch') or '', language=item.get('language') or '',
                    date=item.get('pushed_at' if gh else 'last_activity_at') or '')

    def classified(self, items):
        import portfolio
        if not items:
            return []
        if self.viewer is None:
            profile, _ = self.get('/user')
            self.viewer = profile['login' if self.github else 'username']
            if not isinstance(self.viewer,str) or not self.viewer:
                raise BrowserError('로그인 계정을 확인하세요.')
        rows = [self.repo_row(item) for item in items]
        for row in rows:
            portfolio.remember_category(self.host,row['id'],row['category'])
        return rows

    def _resolve(self, root, args):
        kind, name = args.get('kind', 'branch'), args['ref']
        if kind not in ('branch', 'tag'):
            raise BrowserError('브랜치나 태그를 다시 선택하세요.')
        path = '%2F'.join(map(segment, name.split('/')))
        if self.github:
            namespace = 'heads' if kind == 'branch' else 'tags'
            ref, _ = self.get(root + '/git/ref/' + namespace + '/' + path)
            if ref['ref'] != 'refs/' + namespace + '/' + name:
                raise BrowserError('선택한 브랜치나 태그가 없습니다.')
            obj = ref['object']
            for _ in range(8):
                if obj['type'] != 'tag':
                    break
                tag, _ = self.get(root + '/git/tags/' + _oid(obj['sha']))
                obj = tag['object']
            if obj['type'] != 'commit':
                raise BrowserError('커밋을 가리키는 태그를 선택하세요.')
            sha = _oid(obj['sha'])
        else:
            ref, _ = self.get(root + ('/branches/' if kind == 'branch' else '/tags/') + path)
            if ref['name'] != name:
                raise BrowserError('선택한 브랜치나 태그가 없습니다.')
            sha = _oid(ref['commit']['id'])
        result = dict(selection=dict(id=name, kind=kind, sha=sha), folders=[])
        # GitHub addresses directories by tree ID. Rebuild each breadcrumb
        # from the new commit so going up cannot restore a stale tree.
        if self.github and args.get('path') and sha != args.get('previous'):
            tree_id = sha
            for part in args['path'].split('/'):
                tree, _ = self.get(root + '/git/trees/' + tree_id)
                entry = next((x for x in tree['tree'] if x['type'] == 'tree' and x['path'] == part), None)
                if not entry:
                    result['notice'] = '새 커밋에서 폴더를 찾을 수 없어 상위 폴더를 표시합니다.'
                    break
                tree_id = _oid(entry['sha'])
                result['folders'].append(dict(id=part, kind='tree', sha=tree_id))
        return result

    def browse(self, action, args):
        gh = self.github
        page = int(args.get('page', 1))
        if page < 1:
            raise BrowserError('페이지 번호를 확인하세요.')
        params = dict(page=page, per_page=PAGE)
        if action == 'sync-groups':
            total = 0
            while True:
                result = self.browse('repos',dict(page=page))
                total += len(result['rows'])
                if not result['more'] or not result['rows']:
                    return dict(notice=f'{self.host} · 저장소 {total}개의 분류를 확인했습니다. 로컬 폴더는 이동하지 않았습니다.')
                page += 1
                if page > 500:
                    raise BrowserError('목록이 너무 큽니다. 처음 500페이지까지 분류했습니다.')
        if action == 'repos':
            if gh:
                params.update(sort='pushed', direction='desc', affiliation='owner,collaborator,organization_member')
            else:
                params.update(membership='true', order_by='last_activity_at', sort='desc')
            items, more = self.get('/user/repos' if gh else '/projects', params)
            return dict(rows=self.classified(items), more=more)
        name = repository(args['repo'], gh)
        base = '/repos/' + name if gh else '/projects/' + name.replace('/', '%2F')
        root = base if gh else base + '/repository'
        if action == 'category':
            item, _ = self.get(base)
            row = self.classified([item])[0]
            if row['id'].casefold() != args['repo'].casefold():
                raise BrowserError('저장소 주소가 변경되었습니다. 원격 목록에서 다시 선택하세요.')
            return dict(category=row['category'])
        ref = args.get('ref') or 'HEAD'
        sha = args.get('sha', '')
        if sha and not re.fullmatch('[a-fA-F0-9]{40}|[a-fA-F0-9]{64}', sha):
            raise BrowserError('Git 객체 ID가 올바르지 않습니다.')
        if action == 'info':
            import git_clone
            local = git_clone.existing('https://' + self.host + '/' + args['repo'] + '.git')
            result = dict(local=local)
            if not gh:
                try:
                    languages, _ = self.get(base + '/languages')
                    result['language'] = max(languages, key=languages.get, default='')
                except (BrowserError, OSError, http.client.HTTPException, ValueError):
                    result['notice'] = '주요 언어를 가져올 수 없습니다.'
            return result
        if action == 'resolve':
            return self._resolve(root, args)
        if action in ('branches', 'tags'):
            items, more = self.get(root + '/' + action, params)
            kind = 'branch' if action == 'branches' else 'tag'
            return dict(rows=[dict(id=x['name'], kind=kind, sha=_oid(x['commit']['sha' if gh else 'id'])) for x in items], more=more)
        if action == 'tree':
            if gh:
                tree, more = self.get(root + '/git/trees/' + (sha or '%2F'.join(map(segment, ref.split('/')))))
                items = tree['tree']
            else:
                params.update(path=args.get('path', ''), ref=ref)
                try:
                    items, more = self.get(root + '/tree', params)
                except _NotFound:
                    if not params['path']:
                        raise
                    items, more = [], False
                # Older GitLab versions return an empty list instead of 404.
                if params['path'] and not items and page == 1:
                    raise BrowserError('현재 커밋에서 폴더를 찾을 수 없습니다. 상위 폴더로 이동하거나 읽기 권한을 확인하세요.')
            rows = [dict(id=x['path' if gh else 'name'], kind=x['type'], sha=x['sha' if gh else 'id']) for x in items]
            rows.sort(key=lambda x: (x['kind'] != 'tree', x['id'].casefold()))
            return dict(rows=rows, more=more, notice='목록이 잘렸습니다. 웹에서 전체를 확인하세요.' if gh and tree.get('truncated') else '')
        if action == 'blob' and sha:
            if gh:
                return self.get(root + '/git/blobs/' + sha, raw='application/vnd.github.raw+json')
            return self.get(root + '/blobs/' + sha + '/raw', raw='application/octet-stream')
        if action == 'commits':
            params['sha' if gh else 'ref_name'] = ref
            items, more = self.get(root + '/commits', params)
            rows = []
            for item in items:
                commit = item['commit'] if gh else item
                rows.append(dict(id=item['sha' if gh else 'id'], detail=commit['message'].split('\n', 1)[0][:400],
                                 author=commit['author']['name'] if gh else commit['author_name'],
                                 date=commit['committer']['date'] if gh else commit['committed_date'],
                                 parents=[p['sha'] for p in item['parents']] if gh else item['parent_ids']))
            return dict(rows=rows, more=more)
        if action == 'diff' and sha:
            endpoint = root + '/commits/' + sha
            if gh:
                return self.get(endpoint, raw='application/vnd.github.diff')
            files, more = self.get(endpoint + '/diff', params)
            chunks = []
            size = 0
            for item in files:
                chunk = ('--- a/%s\n+++ b/%s\n%s\n' % (item['old_path'], item['new_path'], item.get('diff') or '(내용 없음 · 바이너리 또는 서버 제한)')).encode()
                chunks.append(chunk)
                size += len(chunk)
                if size > PREVIEW:
                    break
            return dict(preview(b''.join(chunks)), more=more)
        if action in ('issues', 'pulls'):
            path = 'merge_requests' if not gh and action == 'pulls' else action
            params.update(state='all', sort='updated' if gh else 'desc')
            if not gh:
                params.update(order_by='updated_at', scope='all')
            items, more = self.get(base + '/' + path, params)
            rows = [dict(id=str(x['number' if gh else 'iid']), detail=x['title'][:400], kind=x['state'], date=x['updated_at'])
                    for x in items if not (gh and action == 'issues' and 'pull_request' in x)]
            return dict(rows=rows, more=more)
        raise BrowserError('지원하지 않는 조회입니다.')


def run(action, args):
    import git_accounts
    hosts = git_accounts.hosts()
    if action == 'hosts':
        return json.dumps(dict(hosts=hosts))
    if action == 'category':
        import git_clone
        _,host,args['repo'] = git_clone.remote(args['url'])
    else:
        host = args['host']
    if host not in hosts or not re.fullmatch(r'[a-z0-9.-]+', host):
        raise BrowserError('Git 계정에서 호스트를 연결하세요.')
    token = git_accounts.token(host)
    if not token:
        raise BrowserError('Git 계정에서 로그인하세요.')
    result = Browser(host, token).browse(action, args)
    return json.dumps(result, ensure_ascii=False).replace(token, '[비공개]')


if __name__ == '__main__':
    try:
        print(run(sys.argv[1], json.load(sys.stdin)))
    except BrowserError as error:
        print(json.dumps({'error': str(error)}))
    except (OSError, http.client.HTTPException):
        print(json.dumps({'error': '원격 연결에 실패했습니다. 네트워크와 인증서를 확인하세요.'}))
    except (ValueError, KeyError, AttributeError, TypeError, IndexError, RuntimeError):
        print(json.dumps({'error': '계정 설정 또는 서버 응답을 확인하세요.'}))
