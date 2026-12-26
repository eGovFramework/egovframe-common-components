"""Public publisher metadata only. No host or inventory identifiers go upstream."""
import datetime as dt
import hashlib
import json
import re
import time
from urllib.parse import urlsplit, urlencode
from urllib.request import build_opener, HTTPRedirectHandler, Request
from urllib.error import HTTPError
from xml.etree import ElementTree as ET

HOUR = 3600
SOURCES = {
    'KISA': ('https://www.boho.or.kr/kr/rss.do?bbsId=B0000133', 'boho.or.kr'),
    'NCSC': ('', 'ncsc.go.kr'),
    'JVN': ('https://jvn.jp/en/rss/jvn.rdf', 'jvn.jp'),
    'CERT/CC': ('https://www.kb.cert.org/vuls/atomfeed/', 'kb.cert.org'),
    'CISA': ('https://www.cisa.gov/cybersecurity-advisories/all.xml', 'cisa.gov'),
    'KEV': ('https://raw.githubusercontent.com/cisagov/kev-data/main/known_exploited_vulnerabilities.json', 'cisa.gov'),
    'NVD': ('https://services.nvd.nist.gov/rest/json/cves/2.0', 'nvd.nist.gov'),
    'CVE': ('https://raw.githubusercontent.com/CVEProject/cvelistV5/main/cves/delta.json', 'cve.org'),
    'The Hacker News': ('', 'thehackernews.com'),
    'Apple': ('', 'support.apple.com'), 'GitLab': ('https://docs.gitlab.com/releases/releases.xml','docs.gitlab.com'),
}
CVE = re.compile(r'\bCVE-\d{4}-\d{4,19}\b', re.I)


def schema(db):
    db.executescript('''
    CREATE TABLE IF NOT EXISTS notices(id TEXT PRIMARY KEY,source TEXT NOT NULL,revision TEXT NOT NULL,
      title TEXT NOT NULL,url TEXT NOT NULL,stamp TEXT,seen INTEGER NOT NULL,refs TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS versions(id TEXT, revision TEXT,body TEXT,seen INTEGER);
    CREATE TABLE IF NOT EXISTS reviews(id TEXT PRIMARY KEY,revision TEXT,verdict TEXT,note TEXT);
    CREATE TABLE IF NOT EXISTS feeds(source TEXT PRIMARY KEY,success INTEGER,due INTEGER,error TEXT,cursor TEXT);
    ''')


def normalize(source, title, url, stamp='', description='', key=''):
    title = ' '.join(title.split())[:400]
    url = url.strip()
    parsed = urlsplit(url)
    host = parsed.hostname or ''
    domain = SOURCES[source][1]
    if (not title or parsed.scheme!='https' or not (host==domain or host.endswith('.'+domain)) or
            parsed.username is not None or parsed.port not in (None,443) or len(url)>1800 or
            re.search(r'[\s\\\x00-\x1f]',url) or re.search(r'(?i)(token|password|secret|api_key)=',url)):
        raise ValueError('공식 출처의 로그인 정보 없는 HTTPS 원문 주소와 제목을 확인하세요.')
    if source=='KISA':
        match = re.search(r'[?&]nttId=(\d+)',url)
        if match:
            key=match.group(1)
    text = re.sub(r'<[^>]{0,512}>', ' ',description[:64000])
    refs = ' '.join(sorted({x.upper() for x in CVE.findall(title+' '+text)}))[:4096]
    identity = hashlib.sha256((source+'\n'+(key or url)).encode()).hexdigest()
    revision = hashlib.sha256(json.dumps([title,stamp,text,refs],ensure_ascii=False).encode()).hexdigest()
    return (identity,source,revision,title,url,str(stamp)[:80],int(time.time()),refs)


def parse(source, data):
    if source in ('KEV','CVE','NVD'):
        body=json.loads(data)
        if source=='KEV':
            for item in body['vulnerabilities']:
                key=item['cveID']
                if CVE.fullmatch(key):
                    yield normalize(source,key+' · '+item['vulnerabilityName'],
                        'https://www.cisa.gov/known-exploited-vulnerabilities-catalog?search_api_fulltext='+key,
                        item['dateAdded'],item['requiredAction'],key)
        elif source=='CVE':
            for item in body['new']+body['updated']:
                key=item['cveId']
                if CVE.fullmatch(key):
                    yield normalize(source,key,'https://www.cve.org/CVERecord?id='+key,item.get('dateUpdated',body['fetchTime']),key=key)
        else:
            for entry in body['vulnerabilities']:
                item=entry['cve']; key=item['id']
                description=next((x['value'] for x in item.get('descriptions',[]) if x['lang']=='en'),'')
                if CVE.fullmatch(key):
                    yield normalize(source,key+' · '+item['vulnStatus'],'https://nvd.nist.gov/vuln/detail/'+key,
                                    item['lastModified'],description,key)
        return
    if b'<!DOCTYPE' in data.upper() or b'<!ENTITY' in data.upper() or b'\0' in data:
        raise ValueError('허용되지 않는 피드 형식입니다.')
    root=ET.fromstring(data)
    for entry in root.iter():
        if entry.tag.split('}')[-1] not in ('item','entry'):
            continue
        parts={}
        for child in entry:
            k=child.tag.split('}')[-1]
            if k=='link' and child.get('rel','alternate')!='alternate':
                continue
            parts[k]=child.get('href') or ''.join(child.itertext())
        url=parts.get('link','')
        if url.startswith('http://'):
            url='https://'+url[7:]
        yield normalize(source,parts['title'],url,parts.get('updated') or parts.get('pubDate') or parts.get('date',''),
                        parts.get('description') or parts.get('summary') or parts.get('content',''),parts.get('guid') or parts.get('id',''))


def store(db, items):
    count=0
    for row in items:
        old=db.execute('SELECT revision FROM notices WHERE id=?',(row[0],)).fetchone()
        if old and old[0]==row[2]:
            continue
        db.execute('INSERT OR REPLACE INTO notices VALUES(?,?,?,?,?,?,?,?)',row)
        db.execute('INSERT INTO versions VALUES(?,?,?,?)',(row[0],row[2],json.dumps(row[3:6]+row[7:],ensure_ascii=False),row[6]))
        count+=1
    return count


class FixedRoute(HTTPRedirectHandler):
    def redirect_request(self,*args):
        return None


def fetch(url):
    with build_opener(FixedRoute).open(Request(url,headers={'User-Agent':'MARU-Workbench/1.0'}),timeout=12) as response:
        data=response.read(12*1024*1024+1)
        if len(data)>12*1024*1024:
            raise ValueError('공개 피드 크기 제한 초과')
        return data


def sync(db,source):
    url=SOURCES[source][0]
    if not url:
        raise ValueError('이 출처는 공개 원문 링크를 직접 등록하세요.')
    now=int(time.time())
    success,due,_,cursor=db.execute('SELECT success,due,error,cursor FROM feeds WHERE source=?',(source,)).fetchone() or (0,0,'','')
    if now<due:
        raise ValueError('출처별 조회 간격이 남아 있습니다.')
    delay=2*HOUR if source in ('CVE','NVD') else HOUR
    retry=delay if source=='NVD' else 600
    try:
        newcursor=''
        if source=='NVD':
            # A bounded initial window; never infer complete historical coverage.
            start,end,index=json.loads(cursor) if cursor else (success or now-2*HOUR,0,0)
            end=end or min(now,start+86400)
            def stamp(seconds):
                return dt.datetime.fromtimestamp(seconds,dt.timezone.utc).isoformat(timespec='milliseconds')
            url+='?'+urlencode(dict(lastModStartDate=stamp(start),lastModEndDate=stamp(end),startIndex=index,resultsPerPage=200))
        data=fetch(url)
        rows=list(parse(source,data))
        if not rows and source not in ('NVD','CVE'):
            raise ValueError('공개 자료를 찾지 못했습니다.')
        if source=='NVD':
            total=json.loads(data)['totalResults']
            if total>index and not rows:
                raise ValueError('페이지 누락')
            newcursor=json.dumps([start,end,index+len(rows)] if index+len(rows)<total else [end,0,0])
        with db:
            changed=store(db,rows)
            db.execute('INSERT OR REPLACE INTO feeds VALUES(?,?,?,?,?)',(source,now,now+delay,'',newcursor))
        return f'{source} · {len(rows)}건 확인 · 신규·변경 {changed}건'
    except (OSError,ValueError,KeyError,TypeError,AttributeError,ET.ParseError) as exc:
        if isinstance(exc,HTTPError) and exc.code==429:
            after=exc.headers.get('Retry-After','')
            retry=max(retry,int(after) if after.isdigit() else delay)
        with db:
            db.execute('INSERT OR REPLACE INTO feeds VALUES(?,?,?,?,?)',(source,success,now+retry,'조회 실패 · 이전 자료 보존',cursor))
        raise ValueError('피드 연결·형식을 확인하세요. 이전 자료와 변경 시점은 유지됩니다.') from exc


def listing(db,request):
    term=request.get('term','')[:100].strip().lower()
    source=request.get('filter','')
    rows=[]
    for key,src,rev,title,url,stamp,seen,refs,reviewed,verdict,note in db.execute('''
        SELECT n.*,r.revision,r.verdict,r.note FROM notices n LEFT JOIN reviews r USING(id)
        WHERE (?='' OR n.source=?) AND instr(lower(n.title||' '||n.refs),?)>0
        ORDER BY n.seen DESC,n.stamp DESC,n.id LIMIT 100''',(source,source,term)):
        state='정정 · 재검토' if reviewed and reviewed!=rev else verdict or '미검토'
        rows.append(dict(id=key,title=title,status=state,revision=rev,url=url,warning=state=='정정 · 재검토' or src=='KEV',
                         detail=' · '.join(filter(None,(src,stamp,refs[:160],note)))))
    return rows
