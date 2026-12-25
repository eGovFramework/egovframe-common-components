"""Single-object connectors. No crawling, redirects, credential persistence or silent retries."""
from hashlib import sha256
from pathlib import Path
from urllib.parse import quote, urlencode
import http.client
import json
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import network
import portfolio
from workbench import require


# (service, pinned host, resource ID syntax, supported write action)
SERVICES = {
    'GitLab': ('gitlab.com', '프로젝트 숫자 ID / 이슈 번호', '이슈 댓글'),
    'Jira': ('api.atlassian.com', 'Cloud ID / 이슈 키', '이슈 댓글'),
    'Linear': ('api.linear.app', '팀 키 / 이슈 번호', '이슈 댓글'),
    'Confluence': ('api.atlassian.com', 'Cloud ID / 페이지 ID', '페이지 하단 댓글'),
    'Notion': ('api.notion.com', '페이지 ID / 블록 ID', '상위 페이지 댓글'),
    'Google Drive': ('www.googleapis.com', '문서 ID / Docs', '문서 댓글'),
    'OneDrive': ('graph.microsoft.com', '드라이브 ID / 파일 ID (설명·링크)', ''),
    'Slack': ('slack.com', '채널 ID / 메시지 ts', '스레드 답글'),
    'Teams': ('graph.microsoft.com', '팀 ID / 채널 ID,메시지 ID', '스레드 답글'),
    'Outlook': ('graph.microsoft.com', '메일 폴더 ID / 메시지 ID', ''),
    'Google Calendar': ('www.googleapis.com', '캘린더 ID / 이벤트 ID', ''),
    'Microsoft Calendar': ('graph.microsoft.com', '캘린더 ID / 이벤트 ID', ''),
}


class RemoteProblem(Exception):
    def __init__(self, reason, retry=0):
        self.reason, self.retry = reason, retry


def identifier(value):
    require(isinstance(value,str) and re.fullmatch(r'[a-zA-Z0-9_!@+:-][a-zA-Z0-9_.!@=+,:-]{0,511}',value),
            '대상 ID를 확인하세요. URL이나 경로는 입력하지 않습니다.')
    return quote(value, safe='')


def request(host, token, path, body=None, headers=None):
    require(host in {s[0] for s in SERVICES.values()} | {'docs.googleapis.com','openidconnect.googleapis.com'}, '허용된 서비스가 아닙니다.')
    conn = http.client.HTTPSConnection(host, timeout=12)
    try:
        auth = {'Authorization':'Bearer '+token,'Accept':'application/json','Content-Type':'application/json'}
        if headers:
            auth.update(headers)
        conn.request('GET' if body is None else 'POST',path,None if body is None else json.dumps(body),auth)
        response = conn.getresponse()
        if response.status in (401,403,404,410):
            raise RemoteProblem('access')
        if response.status == 429:
            retry = response.getheader('Retry-After','')
            raise RemoteProblem('limit', max(1,int(retry)) if re.fullmatch(r'[0-9]{1,8}',retry) else 60)
        if not 200 <= response.status < 300:
            raise RemoteProblem('service')
        data = response.read(2_000_001)
        require(len(data) <= 2_000_000, '원본이 너무 큽니다. 필요한 부분만 가져오세요.')
        result = json.loads(data)
        require(isinstance(result,dict), '응답 형식이 다릅니다.')
        if result.get('errors') or result.get('ok') is False:
            raise RemoteProblem('access')
        return result
    finally:
        conn.close()


def text_nodes(tree, field='text'):
    if isinstance(tree,dict):
        if isinstance(tree.get(field),str):
            yield tree[field]
        else:
            for value in tree.values():
                yield from text_nodes(value,field)
    elif isinstance(tree,list):
        for value in tree:
            yield from text_nodes(value,field)


def account_id(service, api):
    if service == 'GitLab':
        return api('/api/v4/user')['id']
    if service in ('Jira','Confluence'):
        return api('/me')['account_id']
    if service == 'Notion':
        return api('/v1/users/me')['id']
    if service == 'Slack':
        auth = api('/api/auth.test')
        return auth['team_id']+':'+auth['user_id']
    if service == 'Linear':
        return api('/graphql',{'query':'{ viewer { id } }'})['data']['viewer']['id']
    if service.startswith('Google'):
        return api('/v1/userinfo',host='openidconnect.googleapis.com')['sub']
    return api('/v1.0/me?$select=id')['id']


def retrieve(service, scope, target, api):
    """Return an immutable object ID, title, text, native version and canonical link."""
    a, b = identifier(scope), identifier(target)
    if service == 'GitLab':
        require(scope.isdecimal() and target.isdecimal(), '프로젝트 ID와 이슈 번호는 숫자여야 합니다.')
        x = api(f'/api/v4/projects/{a}/issues/{b}')
        body = '\n'.join([x['state'], ', '.join(user['name'] for user in x.get('assignees', [])), x.get('description') or ''])
        return x['id'], x['title'], body, x['updated_at'], x['web_url']
    if service == 'Jira':
        x = api(f'/ex/jira/{a}/rest/api/3/issue/{b}?fields=summary,description,updated,status,assignee')
        f = x['fields']
        body = [f['status']['name'], (f.get('assignee') or {}).get('displayName',''),*text_nodes(f.get('description'))]
        return x['id'], f['summary'], '\n'.join(body), f['updated'], ''
    if service == 'Linear':
        q = 'query($id:String!){issue(id:$id){id title description updatedAt url state{name} assignee{name}}}'
        x = api('/graphql', {'query':q, 'variables':{'id':scope+'-'+target}})['data']['issue']
        body = '\n'.join([x['state']['name'],(x.get('assignee') or {}).get('name',''),x.get('description') or ''])
        return x['id'], x['title'], body, x['updatedAt'], x['url']
    if service == 'Confluence':
        x = api(f'/ex/confluence/{a}/wiki/api/v2/pages/{b}?body-format=atlas_doc_format')
        doc = json.loads(x['body']['atlas_doc_format']['value'])
        return x['id'],x['title'],'\n'.join(text_nodes(doc)),x['version']['number'],''
    if service == 'Notion':
        x = api('/v1/blocks/'+b)
        require(x['parent'].get('page_id','').replace('-','')==scope.replace('-',''), '페이지 바로 아래의 블록을 선택하세요.')
        body = ''.join(t['plain_text'] for t in x[x['type']]['rich_text'])
        return x['id'], x['type'], body, x['last_edited_time'], 'https://www.notion.so/'+a.replace('-','')+'#'+b.replace('-','')
    if service == 'Google Drive':
        require(target == 'Docs','Google 문서의 대상에는 Docs를 입력하세요.')
        x = api('/v1/documents/'+a,host='docs.googleapis.com')
        return x['documentId'], x['title'], ''.join(text_nodes(x['body'],'content')),x.get('revisionId',''),'https://docs.google.com/document/d/'+a+'/edit'
    if service == 'OneDrive':
        x = api(f'/v1.0/drives/{a}/items/{b}?$select=id,name,description,eTag,webUrl')
        return x['id'],x['name'],x.get('description') or x['webUrl'],x['eTag'],x['webUrl']
    if service == 'Slack':
        q = urlencode(dict(channel=scope,oldest=target,latest=target,inclusive='true',limit=1))
        x = api('/api/conversations.history?'+q)['messages'][0]
        require(x['ts']==target, '원본 메시지가 변경됐습니다.')
        return x['ts'], 'Slack · '+scope, x['text'], x.get('edited',{}).get('ts',target),''
    if service == 'Teams':
        channel, msg = target.split(',')
        x = api(f'/v1.0/teams/{a}/channels/{identifier(channel)}/messages/{identifier(msg)}')
        return x['id'],x.get('subject') or 'Teams',x['body']['content'],x['lastModifiedDateTime'],x.get('webUrl','')
    if service == 'Outlook':
        x = api(f'/v1.0/me/mailFolders/{a}/messages/{b}?$select=id,subject,bodyPreview,changeKey,webLink')
        return x['id'],x['subject'],x['bodyPreview'],x['changeKey'],x['webLink']
    if service == 'Google Calendar':
        x = api(f'/calendar/v3/calendars/{a}/events/{b}')
        return x.get('iCalUID',x['id']),x.get('summary','일정'),str(x['start'])+' – '+str(x['end'])+'\n'+x.get('description',''),x['etag'],x.get('htmlLink','')
    if service == 'Microsoft Calendar':
        x = api(f'/v1.0/me/calendars/{a}/events/{b}?$select=id,iCalUId,subject,start,end,bodyPreview,changeKey,webLink')
        return x.get('iCalUId',x['id']),x['subject'],str(x['start'])+' – '+str(x['end'])+'\n'+x['bodyPreview'],x['changeKey'],x['webLink']
    raise ValueError('지원하지 않는 서비스입니다.')


def publish(service,scope,target,object_id,body,approval,api):
    a,b = identifier(scope), identifier(target)
    if service == 'GitLab':
        return api(f'/api/v4/projects/{a}/issues/{b}/notes',{'body':body})['id']
    doc = {'type':'doc','version':1,'content':[{'type':'paragraph','content':[{'type':'text','text':body}]}]}
    if service == 'Jira':
        return api(f'/ex/jira/{a}/rest/api/3/issue/{b}/comment',{'body':doc})['id']
    if service == 'Confluence':
        return api(f'/ex/confluence/{a}/wiki/api/v2/footer-comments',{'pageId':target,'body':{'representation':'atlas_doc_format','value':json.dumps(doc)}})['id']
    if service == 'Linear':
        q = 'mutation($input:CommentCreateInput!){commentCreate(input:$input){success comment{id}}}'
        return api('/graphql',{'query':q,'variables':{'input':{'issueId':object_id,'body':body,'id':approval}}})['data']['commentCreate']['comment']['id']
    if service == 'Notion':
        return api('/v1/comments',{'parent':{'page_id':scope},'rich_text':[{'type':'text','text':{'content':body}}]})['id']
    if service == 'Google Drive':
        return api(f'/drive/v3/files/{a}/comments?fields=id',{'content':body})['id']
    if service == 'Slack':
        return api('/api/chat.postMessage',{'channel':scope,'thread_ts':target,'text':body,'mrkdwn':False,'unfurl_links':False,'unfurl_media':False,'client_msg_id':approval})['ts']
    if service == 'Teams':
        channel,msg = target.split(',')
        return api(f'/v1.0/teams/{a}/channels/{identifier(channel)}/messages/{identifier(msg)}/replies',{'body':{'contentType':'text','content':body}})['id']
    raise ValueError('읽기 전용 연결입니다.')


def run(q):
    service = q['service']
    host, _, action = SERVICES[service]
    require(q['host']==host and network.read_profile()[0]=='personal', '개발환경에서 허용된 서비스만 사용하세요.')
    project = Path(q['project'])
    require(project.is_dir() and project.resolve()==project and portfolio.personal_project(project)
            and any(p==project for _,p in portfolio.candidates(['personal'])), '등록된 개인 프로젝트를 선택하세요.')
    token=q['token']
    require(re.fullmatch(r'[!-~]{1,4096}',token), '인증 정보를 확인하세요.')
    def api(path, body=None, host=host):
        return request(host,token,path,body,{'Notion-Version':'2022-06-28'} if service=='Notion' else None)
    account = str(account_id(service,api))
    if q.get('account') and q['account'] != account:
        raise RemoteProblem('access')
    scope, target = q['workspace'],q['target']
    obj,title,text,rev,link = retrieve(service,scope,target,api)
    require(isinstance(text,str) and isinstance(title,str), '텍스트 자료만 가져올 수 있습니다.')
    digest=sha256(json.dumps([service,host,account,scope,target,obj,title,text,rev],ensure_ascii=False).encode()).hexdigest()
    if q['action']=='preview':
        return dict(account=account, title=title[:300],body=text[:32000],truncated=len(text)>32000,version=digest,link=link or '',object=str(obj))
    require(q['action']=='publish' and action and q['account']==account and q['version']==digest, '원본이 변경되었습니다. 다시 검토하세요.')
    require(re.fullmatch(r'[A-Fa-f0-9-]{36}',q['approval']) and 0<len(q['text'].strip())<=2000, '승인과 발행 내용을 확인하세요.')
    result=publish(service,scope,target,obj,q['text'],q['approval'],api)
    return dict(result=str(result))


if __name__=='__main__':
    try:
        if sys.argv[1:]==['services']:
            print(json.dumps(SERVICES))
        else:
            print(json.dumps(run(json.load(sys.stdin))))
    except RemoteProblem as error:
        print(json.dumps(dict(problem=error.reason,retry=error.retry)))
    except (OSError, http.client.HTTPException, KeyError, IndexError, ValueError, TypeError, RecursionError):
        sys.exit('연결 실패 · 개발환경 프로필, 개인 프로젝트, 대상 ID 및 계정 권한을 확인하세요. 발행 중이었다면 원본을 확인하세요.')
