"""Explicit sprint reads and reviewed, append-only GitHub publications."""
import email.utils
import http.client
import json
from pathlib import Path
import sys
import time
import uuid

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from project_tasks import network, origin, portfolio


class Failure(Exception):
    def __init__(self, code, retry=None):
        self.code, self.retry = code, retry


def check(allowed, code='scope'):
    if not allowed:
        raise Failure(code)


def repository(project):
    path = Path(project)
    profile, policy = network.read_profile()
    check(profile == 'personal' and policy['github'] and path.is_absolute()
          and path.is_dir() and path.resolve() == path and portfolio.personal_project(path)
          and any(path == candidate for _, candidate in portfolio.candidates(['personal'])))
    slug = origin(path)
    check(slug)
    return slug


def retry_time(headers):
    value = headers.get('Retry-After')
    if value:
        if value.isdigit():
            return time.time() + int(value)
        return email.utils.parsedate_to_datetime(value).timestamp()
    if headers.get('X-RateLimit-Remaining') == '0':
        return float(headers.get('X-RateLimit-Reset', time.time() + 60))
    return None


def graphql(token, query, variables):
    # Reuse one gh credential for inspection and mutation, even if the active
    # account changes concurrently. No token in argv, output, files or redirects.
    connection = http.client.HTTPSConnection('api.github.com', timeout=15)
    try:
        connection.request('POST', '/graphql', json.dumps(dict(query=query, variables=variables)), {
            'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json',
            'User-Agent': 'MARU-WorkBench'})
        response = connection.getresponse()
        if response.status in (403, 429):
            retry = retry_time(response.headers)
            if retry or response.status == 429:
                raise Failure('limit', retry or time.time() + 60)
        check(response.status not in (401, 403, 404), 'access')
        check(response.status == 200, 'offline')
        result = json.loads(response.read(4 << 20))
        for error in result.get('errors', []):
            if error.get('type') == 'RATE_LIMITED':
                raise Failure('limit', retry_time(response.headers) or time.time() + 60)
            if error.get('type') in ('FORBIDDEN', 'NOT_FOUND', 'UNAUTHORIZED'):
                raise Failure('access')
        check(not result.get('errors'), 'query')
        return result['data']
    finally:
        connection.close()


FIELDS = '__typename id number title state updatedAt'
IDENTITY = '''viewer { login id } repository(owner:$owner,name:$name) {
    id nameWithOwner owner { id } visibility isFork viewerPermission hasIssuesEnabled'''


def fetch(api, slug, operation, request):
    owner, name = slug.split('/')
    variables = dict(owner=owner, name=name)
    params, selection = '', ''
    if operation in ('inspect', 'list'):
        key = 'pullRequests' if request.get('pull') else 'issues'
        params = ',$after:String'
        variables['after'] = request.get('cursor')
        count = 1 if operation == 'inspect' else 50
        selection = (key + '(first:' + str(count) + ',after:$after,orderBy:{field:UPDATED_AT,direction:DESC})'
                     '{nodes{' + FIELDS + '} pageInfo { hasNextPage endCursor }}')
    elif request.get('number') is not None:
        params = ',$number:Int!'
        variables['number'] = request['number']
        fields = FIELDS + (' body' if operation == 'read' else '')
        if operation == 'reconcile':
            fields += ' comments(last:40) { nodes { id body author { login } } }'
        selection = 'issueOrPullRequest(number:$number){... on Issue{' + fields + '} ... on PullRequest{' + fields + '}}'
    elif operation == 'reconcile':
        selection = 'issues(first:40,orderBy:{field:CREATED_AT,direction:DESC}){nodes{id body author{login}}}'
    data = api('query($owner:String!,$name:String!' + params + '){' + IDENTITY + ' ' + selection + '}}', variables)
    repo, viewer = data['repository'], data['viewer']
    check(repo and viewer, 'access')
    check(repo['nameWithOwner'].lower() == slug.lower())
    identity = dict(account=viewer['login'], accountID=viewer['id'], workspace=repo['nameWithOwner'],
                    ownerID=repo['owner']['id'], repositoryID=repo['id'], visibility=repo['visibility'],
                    fork=repo['isFork'], permission=repo['viewerPermission'] or 'READ', issues=repo['hasIssuesEnabled'])
    if operation != 'inspect':
        check(identity == request['identity'])
    result = dict(identity=identity)
    if operation in ('inspect', 'list'):
        group = repo[key]
        result['rows'] = group['nodes']
        if group['pageInfo']['hasNextPage']:
            result['cursor'] = group['pageInfo']['endCursor']
    elif 'number' in variables:
        item = repo['issueOrPullRequest']
        check(item and item['number'] == variables['number'], 'access')
        result['item'] = item
    return result, repo


def publication(api, operation, request, result, repo):
    publication_id = str(uuid.UUID(request['publicationID'])).upper()
    marker = '<!-- maru:' + publication_id + ' -->'
    item = result.pop('item', None)
    if operation == 'reconcile':
        candidates = item['comments'] if item else repo['issues']
        for row in candidates['nodes']:
            if ((row.get('author') or {}).get('login') == result['identity']['account']
                    and row['body'].rstrip().endswith(marker)):
                result['resultID'] = row['id']
                break
        return result
    check(request['base'] == (item['id'] + ':' + item['updatedAt'] if item else repo['id']), 'conflict')
    check(request['operation'] == ('댓글' if item else '이슈 생성'), 'conflict')
    body = request['body']
    check(isinstance(body, str) and 0 < len(body.encode()) <= 60000, 'content')
    payload = dict(body=body + '\n\n' + marker, clientMutationId=str(uuid.UUID(request['approvalID'])))
    if item:
        payload['subjectId'] = item['id']
        mutation, response = 'addComment', 'commentEdge { node { id } }'
    else:
        check(repo['hasIssuesEnabled'] and 0 < len(request['title']) <= 256, 'content')
        payload.update(repositoryId=repo['id'], title=request['title'])
        mutation, response = 'createIssue', 'issue { id }'
    check(time.time() < request['expires'] <= time.time() + 901, 'expired')
    query = 'mutation($input:' + mutation[0].upper() + mutation[1:] + 'Input!){' + mutation + '(input:$input){' + response + '}}'
    result['attempted'] = True
    obj = api(query, dict(input=payload))[mutation]
    result['resultID'] = obj['commentEdge']['node']['id'] if item else obj['issue']['id']
    return result


def command(args, request):
    result = {}
    try:
        action = args[0]
        check(args == (['post', '--approve'] if action == 'post' else [action]))
        check(action in ('inspect', 'list', 'read', 'preview', 'post', 'reconcile'))
        slug = repository(request['project'])
        if action != 'inspect':
            check(slug.lower() == request['identity']['workspace'].lower())
        status, token, _ = network.run('gh', 'auth', 'token', '--hostname', 'github.com')
        check(status == 0 and token.strip(), 'access')

        def api(query, variables):
            return graphql(token.strip(), query, variables)

        # Verify the viewer before requesting any restricted body or publication history.
        if action in ('read', 'reconcile'):
            fetch(api, slug, 'verify', {'identity': request['identity']})
        result, repo = fetch(api, slug, action, request)
        if action in ('post', 'reconcile'):
            check(repository(request['project']) == slug)
            return publication(api, action, request, result, repo)
        return result
    except Failure as error:
        return dict(error=error.code, retry=error.retry, attempted=result.get('attempted', False))
    except (OSError, ValueError, KeyError, TypeError, IndexError, AttributeError, RecursionError, http.client.HTTPException):
        return dict(error='offline', attempted=result.get('attempted', False))


if __name__ == '__main__':
    try:
        print(json.dumps(command(sys.argv[1:], json.loads(sys.stdin.buffer.read(512 << 10))), ensure_ascii=False))
    except (ValueError, UnicodeError, RecursionError):
        sys.exit('GitHub 요청을 확인하세요.')
