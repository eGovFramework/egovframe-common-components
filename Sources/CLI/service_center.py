"""Local service controls; only an explicit backup probe can cross SSH."""
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0,str(Path(__file__).resolve().parent))
import ops
import baseline
import environment_choices
import ops_evidence
import runtime
import studio
import token_servers
import workbench as w
from workbench import require

PREFIX = w.BREW.parent.parent
WEB = {
    'tomcat@10': ('Tomcat 10',8080,'opt/tomcat@10/libexec/conf/server.xml','opt/tomcat@10/libexec/logs'),
    'tomcat@9': ('Tomcat 9',8080,'opt/tomcat@9/libexec/conf/server.xml','opt/tomcat@9/libexec/logs'),
    'nginx': ('Nginx',8080,'etc/nginx/nginx.conf','var/log/nginx'),
    'httpd': ('Apache HTTP Server',8080,'etc/httpd/httpd.conf','var/log/httpd'),
    'caddy': ('Caddy',80,'etc/Caddyfile','var/log/caddy.log'),
}
DB = {
    'postgresql@17': ('PostgreSQL 17',5432,'var/postgresql@17/postgresql.conf','var/log/postgresql@17.log'),
    'mariadb@11.4': ('MariaDB 11.4',3306,'etc/my.cnf','var/mysql'),
    'redis': ('Redis',6379,'etc/redis.conf','var/log/redis.log'),
}


def file_button(page, key, label, path, root):
    # Symlinks in opt are normal. Only resolve within the approved package tree.
    try:
        dest = path.resolve(strict=True)
        if root not in dest.parents or path.is_symlink() or not (dest.is_dir() or dest.is_file()):
            return
        if dest!=path and not (root==PREFIX and w.CELLAR in dest.parents and path.parent.is_relative_to(studio.OPT)):
            return
        flags = [] if dest.is_dir() else ['-t']
        fingerprint = w.fingerprint(dest)
    except (OSError,RuntimeError):
        return
    def show():
        require(path.resolve()==dest and w.fingerprint(dest)==fingerprint,'경로가 바뀌었습니다. 다시 확인하세요.')
        w.run('/usr/bin/open',*flags,dest)
        return '열기 요청 완료'
    page.action(key,label,'이 Mac · '+str(dest)+'\n민감한 내용이 있을 수 있습니다. 공유 전에 확인하세요.',show,str(dest))


def auto_start(name):
    label = 'homebrew.mxcl.'+name+'.plist'
    user = w.HOME/'Library/LaunchAgents'/label
    system = Path('/Library/LaunchDaemons')/label
    return ('시스템 등록' if system.exists() or system.is_symlink() else
            '로그인 등록' if user.exists() or user.is_symlink() else '등록 파일 없음')


def change(name,port,pid,verb):
    require(auto_start(name)=='등록 파일 없음','자동 시작 서비스는 변경하지 않습니다.')
    if pid:
        studio.service(name,pid)
        if verb=='stop':
            return '중지 완료'
    require(studio.owns(name) and not studio.process_id(name) and studio.listen(port)=='리스너 미감지',
            '소유권·포트 변경 감지 · 시작하지 않았습니다. 다시 점검하세요.')
    if name in DB:
        return studio.service(name,'')
    studio.brew('services','run',name)
    for _ in range(12):
        ident = studio.process_id(name)
        if ident:
            runtime.write(studio.ROOT/('service-'+name),ident)
            return '일시 실행 요청 완료 · 포트를 확인하세요.'
        time.sleep(.25)
    raise ValueError('실행 요청 후 PID 미확인 · 로그와 포트를 확인하세요.')


def formulas(page,category):
    specs = WEB if category=='services' else DB
    allowed = studio.policy().get('java' if category=='services' else 'database',[])
    kegs = {name:studio.keg(name) for name in specs}
    states = {}
    if any(kegs.values()) and w.BREW.is_file():
        try:
            states = studio.service_states()
        except (OSError,ValueError,subprocess.TimeoutExpired):
            page.row('Homebrew 상태 조회 실패','서비스 변경을 잠갔습니다. Homebrew 설정을 확인하세요.')
    bindings = {}
    for name,(title,port,config,logs) in specs.items():
        path = kegs[name]
        if not path and name not in allowed and name.startswith('tomcat'):
            continue
        auto = auto_start(name)
        state = states.get(name,'')
        if port not in bindings:
            bindings[port] = studio.listen(port)
        busy = bindings[port]
        pid = studio.process_id(name) if path else ''
        owned = bool(path and name in allowed and studio.owns(name))
        managed = bool(pid and pid==runtime.read(studio.ROOT/('service-'+name)))
        installed = ('설치 '+Path(path).name if path else 'Homebrew 설치 미확인')
        status = '실행 중 · PID '+pid.split(':')[0] if pid else {
            'none':'중지','error':'시작 오류','stopped':'중지','started':'등록 · PID 미확인'}.get(state,'실행 미확인')
        access = 'MARU 관리' if owned else '외부 관리 · 조회 전용'
        if pid and not managed:
            access = '다른 작업에서 시작 · 조회 전용'
        page.row(title,' · '.join([installed,status,access])+'\n'+f'기본 TCP {port} {busy} · 자동 시작 {auto}')
        if not path:
            continue
        verbs = []
        if auto=='등록 파일 없음' and owned and state:
            if managed:
                verbs = ['restart'] if category=='database' else ['stop','restart']
            elif category=='services' and not pid and state=='none' and busy=='리스너 미감지':
                verbs = ['start']
        for verb in verbs:
            label = {'start':'시작','stop':'중지','restart':'재시작'}[verb]
            effect = ('진행 중인 연결이 끊깁니다. ' if pid else '')
            if verb!='stop':
                effect += '자동 시작 없이 일시 실행합니다. 설정에 따라 외부 연결을 받을 수 있습니다.'
            page.action(verb+'-'+name,label,f'이 Mac · {title} {label}\n{path}\n기본 TCP {port} · {status}\n'+effect,
                        lambda n=name,p=port,i=pid,v=verb:change(n,p,i,v),[studio.identity(name),pid,auto,busy,state])
        file_button(page,'config-'+name,'설정 파일',PREFIX/config,PREFIX)
        log = PREFIX/logs
        if name.startswith('mariadb'):
            log = next((p for p in log.glob('*.err') if p.is_file()),log/'mysql.err')
        file_button(page,'log-'+name,'로그',log,PREFIX)


def restart_policies(sock):
    # Never inspect complete manifests: they can contain credentials.
    ids = studio.docker(sock,'ps','-a','--no-trunc','--format','{{.ID}}').splitlines()
    if not ids:
        return '컨테이너 없음'
    selected = ids[:64]
    require(all(re.fullmatch('[0-9a-f]{64}',v) for v in selected),'컨테이너 ID 확인 필요')
    lines = studio.docker(sock,'inspect','--type','container','--format',
                          '{{.Name}} {{.HostConfig.RestartPolicy.Name}}',*selected)
    groups = {'always':[], 'unless-stopped':[], 'on-failure':[], 'no':[]}
    for line in lines.splitlines():
        match = re.fullmatch(r'/([\w.-]+) (always|unless-stopped|on-failure|no)?',line)
        require(match,'자동 시작 정책 확인 필요')
        groups[match[2] or 'no'].append(match[1])
    labels = {'always':'항상','unless-stopped':'수동 중지 제외','on-failure':'실패 시','no':'자동 재시작 안 함'}
    parts = [labels[key]+': '+', '.join(names) for key,names in groups.items() if names]
    if len(ids)>64:
        parts.append('처음 64개만 표시')
    return '\n'.join(parts)


def containers(page):
    for name,socket,config,logs in (
        ('OrbStack','.orbstack/run/docker.sock','.orbstack/config/docker.json','.orbstack/log'),
        ('Docker','.docker/run/docker.sock','.docker/daemon.json','Library/Containers/com.docker.docker/Data/log')):
        version = '앱 설치 미확인'
        for root in (Path('/Applications'),w.HOME/'Applications'):
            info = root/(name+'.app')/'Contents/Info.plist'
            if info.is_file() and info.resolve()==info and info.stat().st_size<1048576:
                try:
                    data = plistlib.loads(info.read_bytes())
                    version = '앱 설치 · '+str(data.get('CFBundleShortVersionString','버전 미확인'))[:64]
                except (OSError,ValueError,plistlib.InvalidFileException,AttributeError):
                    version = '앱 버전 확인 필요'
                break
        sock = w.HOME/socket
        state = '로컬 소켓 미감지'
        policies = ''
        if sock.is_socket():
            try:
                server = studio.docker(sock,'version','--format','{{.Server.Version}}').strip()
                require(re.fullmatch(r'[\w.+-]{1,80}',server),'버전 확인 필요')
                state = '엔진 응답 · '+server
            except (ValueError,OSError,subprocess.TimeoutExpired):
                state = '로컬 소켓 감지 · 엔진 응답 미확인'
            else:
                try:
                    policies = restart_policies(sock)
                except (ValueError,OSError,subprocess.TimeoutExpired):
                    policies = '컨테이너 정책 조회 실패'
        page.row(name,version+' · '+state+'\nUnix 소켓 · '+socket+' · 자동 시작은 로그인 항목과 앱 설정에서 확인')
        file_button(page,'config-'+name,'설정 파일',w.HOME/config,w.HOME/config.split('/')[0])
        file_button(page,'log-'+name,'로그',w.HOME/logs,w.HOME/logs.split('/')[0])
        if policies:
            page.row(name+' · 엔진 시작 시 재시작 정책',policies)


# Same isolated read-only probe locally and on Home. Return only numeric fields,
# schedule fields and reviewed job labels, never paths, arguments or log bodies.
PROBE = r'''
import json,os,plistlib,pwd,re,subprocess,sys
from pathlib import Path
if sys.argv[1]=='home' and (os.getuid()==0 or pwd.getpwuid(os.getuid()).pw_name!='agents'):
    sys.exit(2)
def output(*cmd):
    try:
        p=subprocess.run(cmd,capture_output=True,timeout=4,stdin=subprocess.DEVNULL)
        if p.returncode==0:
            return p.stdout.decode(errors='replace').strip()
    except (OSError,subprocess.TimeoutExpired):
        pass
    return ''
latest=output('/usr/bin/tmutil','latestbackup')
match=re.search(r'(\d{4}-\d\d-\d\d-\d{6})(?:\.backup)?/?$',latest)
jobs=[]
for domain,root in [('system',Path('/Library/LaunchDaemons')),('gui/'+str(os.getuid()),Path.home()/'Library/LaunchAgents')]:
    for path in sorted(root.glob('*.plist')):
        label=path.stem
        if not re.fullmatch(r'[A-Za-z0-9_.-]{1,96}',label) or not (label.startswith('local.') or re.search('backup|restic|borg|maru',label,re.I)):
            continue
        if len(jobs)>=80: break
        try:
            if path.resolve()!=path or not path.is_file() or path.stat().st_size>262144: continue
            item=plistlib.loads(path.read_bytes())
            if not isinstance(item,dict) or item.get('Label')!=label: continue
        except (ValueError,OSError,plistlib.InvalidFileException):
            continue
        text=output('/bin/launchctl','print',domain+'/'+label)
        exitcode=re.search(r'(?m)^\s*last exit code = (-?\d+)$',text)
        interval=item.get('StartInterval')
        times=item.get('StartCalendarInterval',[])
        if isinstance(times,dict): times=[times]
        calendar=[]
        if isinstance(times,list):
            for entry in times[:16]:
                if isinstance(entry,dict):
                    calendar.append([entry.get(k) if type(entry.get(k)) is int else None for k in ('Month','Day','Weekday','Hour','Minute')])
        jobs.append([domain=='system',label,bool(text),bool(re.search(r'(?m)^\s*state = running$',text)),
                     int(exitcode[1]) if exitcode else None,interval if type(interval) is int else None,
                     calendar,bool(item.get('RunAtLoad')),bool(item.get('KeepAlive'))])
print(json.dumps([match[1] if match else None,jobs]))
'''


def diagnostics(raw):
    error = '예약 점검 응답 형식을 확인하세요.'
    require(len(raw)<=65536,error)
    latest,jobs = json.loads(raw)
    require(isinstance(jobs,list) and len(jobs)<=80,error)
    stamp = '최근 완료 미확인 · 백업 디스크와 접근 권한 확인 필요'
    if latest is not None:
        stamp = '최근 완료 · '+datetime.datetime.strptime(latest,'%Y-%m-%d-%H%M%S').strftime('%Y-%m-%d %H:%M:%S')
    rows = [dict(title='Time Machine',detail=stamp)]
    for system,label,loaded,running,code,interval,calendar,login,keep in jobs:
        require(re.fullmatch(r'[A-Za-z0-9_.-]{1,96}',label) and all(type(v) is bool for v in (system,loaded,running,login,keep))
                and all(v is None or type(v) is int and abs(v)<2**32 for v in (code,interval))
                and isinstance(calendar,list) and len(calendar)<=16,error)
        schedule = []
        if interval:
            schedule.append(str(interval)+'초 간격')
        for entry in calendar:
            require(isinstance(entry,list) and len(entry)==5 and all(v is None or type(v) is int and 0<=v<60 for v in entry),error)
            month,day,weekday,hour,minute = entry
            fields = [str(v)+unit for v,unit in ((month,'월'),(day,'일')) if v is not None]
            if weekday is not None:
                require(weekday<=7,error)
                fields.append('일월화수목금토일'[weekday]+'요일')
            fields.append(':'.join('*' if v is None else f'{v:02d}' for v in (hour,minute)))
            schedule.append(' '.join(fields))
        if login:
            schedule.append('로드 시')
        if keep:
            schedule.append('실행 유지 조건 있음')
        status = '실행 중' if running else ('등록 · 대기' if loaded else '등록 미확인')
        result = '종료 코드 미확인' if code is None else ('최근 종료 0' if code==0 else f'최근 종료 {code} · 로그 확인 필요')
        rows.append(dict(title=label,detail=' · '.join(['시스템' if system else '사용자',status,result,' / '.join(schedule) or '예약 미확인'])))
    if not jobs:
        rows.append(dict(title='예약 작업',detail='대상 작업 미감지 · launchd 등록과 접근 권한을 확인하세요.'))
    return rows


def probe(remote):
    args = ['/usr/bin/python3','-I','-B','-','mac']
    if remote:
        require(token_servers.target('home'),'원격 서비스 전용 SSH 설정과 기존 호스트 지문이 필요합니다.')
        args = token_servers.connection('home')
        require(args[1:3]==['-F','/dev/null'] and args[-5].startswith('agents@'),'전용 SSH 경로를 확인하세요.')
        args += ['home']
    result = subprocess.run(args,input=PROBE.encode(),capture_output=True,timeout=30)
    require(result.returncode==0,'원격 서비스 계정·SSH 지문·연결을 확인하세요.' if remote else '이 Mac의 예약 작업을 확인할 수 없습니다.')
    try:
        return diagnostics(result.stdout)
    except (TypeError,ValueError,RecursionError,OverflowError):
        raise ValueError('예약 작업 응답을 확인하세요.') from None


def recent_backup():
    # Verify the saved settings, without reading today's live configuration.
    for path in sorted(ops.STATE.glob('config-*.json'),reverse=True)[:20]:
        if not re.fullmatch(r'config-\d{8}-\d{6}-\d{6}',path.stem):
            continue
        try:
            if path.resolve()!=path or not path.is_file() or path.stat().st_size>=10000000:
                continue
            data = json.loads(path.read_bytes())
            files = data['files']
            if (isinstance(files,dict) and files and set(files)<=set(ops.FILES) and all(isinstance(v,str) for v in files.values())
                    and data['checksum']==ops.digest(files)):
                stamp = datetime.datetime.strptime(path.stem[7:],'%Y%m%d-%H%M%S-%f')
                return stamp.strftime('최근 무결성 확인본 · %Y-%m-%d %H:%M:%S')
        except (OSError,KeyError,TypeError,ValueError,RecursionError):
            continue
    return '최근 20개 중 무결성 확인본 없음'


def backup(page):
    page.row('MARU 터미널 설정',recent_backup()+' · 전체 Mac 백업이 아닙니다.')
    page.row('Time Machine 자동 백업',ops_evidence._time_machine()[1])
    memory = ops_evidence._local('/usr/sbin/sysctl','-n','hw.memsize')
    ram = f'{int(memory)/2**30:.1f} GiB' if memory and memory.isdigit() else '미확인'
    disk = shutil.disk_usage(w.HOME)
    page.row('자원',f'CPU {os.cpu_count()}개 · 1분 평균 부하 {os.getloadavg()[0]:.2f} · 메모리 {ram} · 디스크 여유 {disk.free/2**30:.1f} / {disk.total/2**30:.1f} GiB')
    labels = baseline.ENVIRONMENTS['public']
    groups = ['monitor','notify','logs','cert']
    try:
        checks = environment_choices.assess('public',groups,labels,None)[0]
        for key in groups:
            page.row(labels[key],checks[key][1])
    except (OSError,ValueError,KeyError,TypeError):
        page.row('운영 도구 조회 실패','운영환경에서 적용 범위와 저장한 장비 설정을 확인하세요.')
    try:
        page.rows.extend(probe(False))
    except (ValueError,OSError,subprocess.TimeoutExpired):
        page.row('백업·예약 조회 실패','Time Machine 권한 및 launchd 상태를 확인하세요.')


def main(args):
    require(len(args)>=2 and args[0] in ops.PROFILES,'환경을 확인하세요.')
    profile,category,*params = args
    require(category in ('services','database','containers') or (category=='backup' and profile=='public'),'관리 항목을 확인하세요.')
    if category=='backup' and params==['home']:
        return dict(rows=probe(True))
    require(not params or (category!='backup' and (len(params)==2 and params[0]=='plan' or len(params)==3 and params[0]=='apply')),'작업을 확인하세요.')
    page = studio.Page(profile+'-'+category)
    def collect():
        if category=='backup':
            backup(page)
        elif category=='containers':
            containers(page)
        else:
            formulas(page,category)
    if params and params[0]=='apply':
        with w.package_change():
            collect()
            return page.execute(*params[1:])
    collect()
    return page.execute(params[1]) if params else dict(rows=page.rows)


if __name__=='__main__':
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except ValueError as e:
        sys.exit(str(e))
    except (OSError,KeyError,TypeError,AttributeError,subprocess.TimeoutExpired):
        sys.exit('서비스 조회 또는 변경 실패 · 권한, 경로와 현재 상태를 다시 확인하세요.')
