#!/usr/bin/python3
"""User-approved, non-destructive storage operations. CLI inputs are JSON on stdin."""
import configparser
import contextlib
import ctypes
import datetime
import fcntl
import fnmatch
import hashlib
import http.client
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import select
import shutil
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata
import urllib.parse
import uuid
import xml.etree.ElementTree as ET

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
HOME = Path.home()
ROOT = HOME / 'Library/Application Support/MARU WorkBench/volume-desk'
TOOLS = '/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin'
CLOUD = {'drive':'Google Drive','onedrive':'OneDrive','dropbox':'Dropbox','protondrive':'Proton Drive',
         's3':'S3','sftp':'SFTP','smb':'SMB','webdav':'WebDAV'}
CHANGED = '원본 ID·권한 또는 양쪽 판본이 바뀌었습니다. 다시 미리 보고 승인하세요.'
OFFLINE = '연결 해제 또는 접근 권한 철회 · 같은 원본을 연결한 뒤 다시 확인하세요.'
SPACE = '여유 공간이 부족합니다. 공간 확보 후 다시 계획하세요.'
LOCKED = '같은 저장소에서 다른 작업이 진행 중입니다.'
BAD = '입력과 선택한 항목을 확인하세요.'
NOKEY = 'Restic 키체인 키 접근 실패 · 정리 중단'
CORRUPT = '저장소 검사 또는 내용 대조 실패 · 원본 보존, 정리 중단'
CLOUD_ERROR = '클라우드 인증 만료·접근 제한 또는 연결 오류 · 보호된 rclone 설정을 확인하세요.'
MOUNT_ERROR = 'SSH 호스트 키·접속 또는 macFUSE 호환성 오류 · 기존 SMB나 SFTP를 이용하세요.'
SYNC_ERROR = 'Syncthing 연결 실패 · 로컬 기본 GUI와 승인된 기기 연결 상태를 확인하세요.'
PAUSED = '사용자가 일시 중지했습니다. 양쪽 판본을 다시 확인하고 재개하세요.'
TRANSFERS = ('copy','rsync','scp','rclone','apply','resolve')


class DeskError(ValueError):
    """Only messages built from static operation labels are suitable for the journal."""


def require(condition, message=BAD):
    if not condition:
        raise DeskError(message)


def digest(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def new_id():
    return uuid.uuid4().hex


def now():
    return datetime.datetime.now().isoformat(timespec='seconds')


def safe_text(text, limit=1024):
    require(isinstance(text, str) and text and text.isprintable() and len(text) <= limit)
    return text


def relative(name):
    safe_text(name, 4096)
    require(all(part not in ('', '.', '..') for part in name.split('/')) and not name.startswith('/'),
            '루트 범위 밖의 경로는 허용하지 않습니다.')
    return name


def fold(path):
    return unicodedata.normalize('NFC', str(path)).casefold()


def overlaps(a, b):
    a, b = fold(a).rstrip('/'), fold(b).rstrip('/')
    return a == b or a.startswith(b + '/') or b.startswith(a + '/')


def db_open():
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    require(ROOT.resolve() == ROOT and ROOT.stat().st_uid == os.getuid() and not ROOT.stat().st_mode & 0o077)
    db = sqlite3.connect(ROOT / 'desk.sqlite', timeout=5)
    db.execute('CREATE TABLE IF NOT EXISTS desk (kind TEXT, id TEXT, body TEXT, PRIMARY KEY(kind,id))')
    return db


def fetch(db, kind, key, default=None):
    row = db.execute('SELECT body FROM desk WHERE kind=? AND id=?', (kind, key)).fetchone()
    return json.loads(row[0]) if row else default


def rows(db, kind, limit=-1):
    return [json.loads(r[0]) for r in db.execute('SELECT body FROM desk WHERE kind=? ORDER BY rowid DESC LIMIT ?', (kind,limit))]


def save(db, kind, key, value):
    with db:
        db.execute('INSERT OR REPLACE INTO desk VALUES(?,?,?)', (kind,key,json.dumps(value)))


def remove(db, kind, key):
    with db:
        db.execute('DELETE FROM desk WHERE kind=? AND id=?', (kind,key))


@contextlib.contextmanager
def locked(*keys):
    with contextlib.ExitStack() as stack:
        for key in sorted(set(keys)):
            file = stack.enter_context(open(ROOT / (digest(key) + '.lock'), 'a'))
            try:
                fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise DeskError(LOCKED) from None
        yield


def tool(name):
    path = shutil.which(name, path=TOOLS)
    require(path, name + ' 미설치 · 도구 안내에서 지원 환경과 권한을 확인하세요.')
    return path


def command(args, error=OFFLINE, timeout=30, env=None):
    result = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            timeout=timeout, env=env or {'HOME':str(HOME),'PATH':TOOLS,'LANG':'en_US.UTF-8'})
    if result.returncode:
        msg = result.stderr.lower()
        if any(word in msg for word in (b'quota', b'no space', b'insufficient storage')):
            raise DeskError(SPACE)
        raise DeskError(error)
    return result.stdout


def transfer_command(args, error, progress, stage=None, env=None):
    """Observe tool-native byte counts, or the size of the private SCP/rsync staging file."""
    count = 0
    summary = None
    pending = b''
    with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          start_new_session=True, env=env or {'HOME':str(HOME),'PATH':TOOLS,'LANG':'en_US.UTF-8'}) as proc:
        try:
            while True:
                readable,_,_ = select.select([proc.stdout],[],[],0.4)
                if readable:
                    block = os.read(proc.stdout.fileno(),65536)
                    if not block:
                        break
                    if any(word in block.lower() for word in (b'quota',b'no space',b'insufficient storage')):
                        error = SPACE
                    lines = (pending+block).split(b'\n')
                    pending = lines.pop()
                    if len(pending)>1024*1024:
                        pending = b''
                    for line in lines:
                        if not line.startswith(b'{'):
                            continue
                        try:
                            status = json.loads(line)
                        except ValueError:
                            continue
                        if status.get('message_type')=='summary':
                            summary = status
                        elif status.get('message_type')=='status':
                            count = status.get('bytes_done',0)
                        elif 'stats' in status:
                            count = status['stats'].get('bytes',0)
                if stage:
                    for file in stage.parent.iterdir():
                        if file.name==stage.name or file.name.startswith('.'+stage.name+'.'):
                            with contextlib.suppress(FileNotFoundError):
                                count = max(count,file.lstat().st_size)
                progress(count)
            require(proc.wait()==0,error)
        finally:
            if proc.poll() is None:
                # rsync commits its partial-dir basis on SIGINT. Stop only this job's process group.
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(proc.pid,signal.SIGINT)
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    with contextlib.suppress(ProcessLookupError):
                        os.killpg(proc.pid,signal.SIGKILL)
                    proc.wait()
    return summary


def stream_hash(args, error, env=None):
    with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          env=env or {'HOME':str(HOME),'PATH':TOOLS}) as proc:
        checksum = read_hash(proc.stdout)
        require(proc.wait() == 0, error)
        return checksum


def read_hash(file):
    h = hashlib.sha256()
    for block in iter(lambda: file.read(1024*1024), b''):
        h.update(block)
    return h.hexdigest()


def local_identity(path, kind):
    require(path.is_absolute() and path.resolve(strict=True) == path and path.is_dir() and os.access(path, os.R_OK|os.X_OK), OFFLINE)
    info = path.stat()
    label = ''
    if kind in ('smb','sshfs'):
        mount = path
        while not mount.is_mount() and mount != mount.parent:
            mount = mount.parent
        fs = 'smbfs' if kind == 'smb' else 'macfuse'
        mounted = command(['/sbin/mount']).decode().splitlines()
        marker = ' on ' + str(mount) + ' ('
        lines = [line for line in mounted if marker in line and fs in line.split(marker)[-1]]
        require(len(lines) == 1 and mount != Path('/'), OFFLINE)
        label = lines[0].split(marker)[0]
        require(not re.search(r'//[^/@]*:[^/@]*@',label), BAD)
        identity = [label, str(mount), info.st_ino]
    else:
        if sys.platform == 'darwin':
            if str(path).startswith('/Volumes/'):
                require(info.st_dev != Path('/Volumes').stat().st_dev, OFFLINE)
            # getattrlist(2): attrlist, ATTR_VOL_INFO | ATTR_VOL_UUID. Revalidate on every file
            # without launching diskutil (and without caching a stale mount after reconnect).
            attrs = (ctypes.c_uint32*6)(5,0,0x80040000,0,0,0)
            reply = ctypes.create_string_buffer(20)
            result = ctypes.CDLL(None).getattrlist(os.fsencode(path),attrs,reply,20,0)
            require(result == 0 and any(reply.raw[4:]), '안정적인 로컬 볼륨 ID가 없습니다. 네트워크는 SMB·SSHFS로 등록하세요.')
            identity = [reply.raw[4:].hex(),info.st_ino]
        else:
            identity = [info.st_dev,info.st_ino]
    return digest(identity), label


def cloud_config(alias):
    require(re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}',alias))
    config = HOME / '.config/rclone/rclone.conf'
    require(config.resolve() == config and config.is_file() and not config.stat().st_mode & 0o077 and config.stat().st_uid == os.getuid(), CLOUD_ERROR)
    parser = configparser.RawConfigParser()
    parser.read(config)
    require(parser.has_section(alias), CLOUD_ERROR)
    section = parser[alias]
    provider = section.get('type')
    require(provider in CLOUD, '지원되지 않는 rclone 저장소입니다.')
    require(not any(section.get(k) for k in ('pass_command','ssh','socks_proxy','shell_type_command','password_command')), CLOUD_ERROR)
    if provider == 'sftp':
        require(section.get('known_hosts_file') and not section.get('disable_hashcheck'), 'SFTP known_hosts_file과 호스트 신뢰 설정을 확인하세요.')
    # Credentials never leave the protected configuration. Binding changes fail closed, including account rotation.
    return provider, digest(dict(section))


def rargs(v, *args):
    require(cloud_config(v['alias'])[1] == v['identity'], CHANGED)
    return [tool('rclone'),'--config',str(HOME / '.config/rclone/rclone.conf'),'--ask-password=false',
            '--retries','1','--low-level-retries','1','--timeout','30s',*args]


def remote(v, name=''):
    return v['alias'] + ':' + '/'.join(s for s in (v['path'],name) if s)


def cloud_stat(v):
    root = remote(v)
    features = json.loads(command(rargs(v,'backend','features',root), CLOUD_ERROR))
    listing = json.loads(command(rargs(v,'lsjson','--max-depth','1',root), CLOUD_ERROR))
    free = -1
    if features.get('Features',{}).get('About'):
        free = json.loads(command(rargs(v,'about',root,'--json'), CLOUD_ERROR)).get('free',-1)
    hashes = ', '.join(features.get('Hashes') or []) or '공통 체크섬 없음 · 실제 재읽기'
    return free, f"{CLOUD[v['provider']]} · 항목 {len(listing)} · {hashes} · 변경 감지: " + ('이벤트' if features.get('Features',{}).get('ChangeNotify') else '목록 재비교')


def check(v, write=False):
    require(v and not v.get('revoked'), OFFLINE)
    if write:
        require(v['writable'] and v['kind'] != 'sshfs', '대상 쓰기를 먼저 별도로 승인하세요.')
    if v['kind'] == 'cloud':
        require(cloud_config(v['alias'])[1] == v['identity'], CHANGED)
    else:
        if v.get('restoreRoot'):
            require(local_identity(Path(v['restoreRoot']),v['kind'])[0] == v['rootIdentity'], CHANGED)
        path = Path(v['path'])
        require(local_identity(path,v['kind'])[0] == v['identity'], CHANGED)
        if v['kind'] == 'sshfs':
            require(host_key(v['host']) == v['pin'], MOUNT_ERROR)
        if write:
            require(os.access(path,os.W_OK | os.X_OK) and not os.statvfs(path).f_flag & os.ST_RDONLY, OFFLINE)


def assert_available(path, db=None):
    if not (ROOT/'desk.sqlite').exists():
        return
    if db is None:
        with contextlib.closing(db_open()) as database:
            return assert_available(path, database)
    requested = Path(path)
    require(requested.is_absolute(), BAD)
    for v in rows(db,'volume'):
        if v['kind'] == 'cloud':
            continue
        root = Path(v['path'])
        if not (overlaps(requested,root) or overlaps(requested.resolve(),root)):
            continue
        check(v)
        require(requested.resolve(strict=True) == requested and os.access(requested,os.R_OK), OFFLINE)
        check_vault(db,v,requested)


def check_vault(db, volume, requested, destination=None):
    active = db.execute("""SELECT 1 FROM desk a JOIN desk j ON a.id=j.id
        WHERE a.kind='approval' AND j.kind='job' AND json_extract(j.body,'$.state')='진행'
        AND json_extract(a.body,'$.options.purpose')='vault'
        AND json_extract(a.body,'$.options.target')=? LIMIT 1""",(volume['id'],)).fetchone()
    require(not active,'Vault 전송 검증이 끝난 뒤 다시 이용하세요.')
    bindings = db.execute("SELECT body FROM desk WHERE kind='vault' AND json_extract(body,'$.target')=?",(volume['id'],))
    for row in bindings:
        binding = json.loads(row[0])
        if not overlaps(requested,Path(volume['path'])/binding['name']):
            continue
        checksum = binding['hash']
        require(local_file(child(volume,binding['name']))['hash']==checksum,CHANGED)
        # A copy of a cache remains bound to the original, not just the nearest local folder.
        seen = {volume['id']}
        while binding:
            source = fetch(db,'volume',binding['source'])
            check(source)
            require(source['id'] not in seen and source['id']!=destination and binding['hash']==checksum,CHANGED)
            seen.add(source['id'])
            name = binding['sourceName']
            if source['kind']=='cloud':
                require(stream_hash(rargs(source,'cat',remote(source,name)),CLOUD_ERROR)==checksum,CHANGED)
                break
            require(local_file(child(source,name))['hash']==checksum,CHANGED)
            binding = fetch(db,'vault',digest([source['id'],name]))


def local_file(file):
    with os.fdopen(os.open(file,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as src:
        info = os.fstat(src.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1,'일반 파일만 지원합니다. 링크는 제외하세요.')
        checksum = read_hash(src)
        after = os.fstat(src.fileno())
        require(os.path.samestat(info,file.lstat()) and (info.st_size,info.st_mtime_ns,info.st_ctime_ns) ==
                (after.st_size,after.st_mtime_ns,after.st_ctime_ns), CHANGED)
        return dict(hash=checksum,size=info.st_size,mtime=info.st_mtime_ns,mode=stat.S_IMODE(info.st_mode))


def selected(name, options):
    if options.get('item'):
        return name==options['item']
    return (not options.get('include') or fnmatch.fnmatchcase(name, options['include'])) and not (
            options.get('exclude') and fnmatch.fnmatchcase(name, options['exclude']))


def inventory(v, options=None):
    files, names = {}, {}
    def add(name, directory):
        relative(name)
        key = fold(name)
        require(key not in names, '대소문자·한글 정규화 또는 중복 경로 충돌입니다.')
        names[key] = [name, directory]
        return not directory and (options is None or selected(name,options))
    if v['kind'] == 'cloud':
        listing = json.loads(command(rargs(v,'lsjson','-R',remote(v)), CLOUD_ERROR, None))
        for entry in listing:
            name = entry['Path']
            if add(name,entry['IsDir']):
                require(entry['Size'] >= 0, CLOUD_ERROR)
                files[name] = dict(size=entry['Size'],mtime=entry['ModTime'],hash=stream_hash(rargs(v,'cat',remote(v,name)), CLOUD_ERROR))
    else:
        root = Path(v['path'])
        device = root.stat().st_dev
        def walk(folder):
            with os.scandir(folder) as entries:
                for entry in entries:
                    path = Path(entry.path)
                    name = str(path.relative_to(root))
                    info = entry.stat(follow_symlinks=False)
                    require(info.st_dev == device and not entry.is_symlink(), '심볼릭 링크·중첩 마운트는 전송할 수 없습니다.')
                    directory = entry.is_dir(follow_symlinks=False)
                    if add(name,directory):
                        files[name] = local_file(path)
                    if directory:
                        walk(path)
        walk(root)
    return files, names


def protected(path):
    return any(overlaps(path,folder) for folder in (HOME/'Library/CloudStorage', HOME/'Library/Mobile Documents',
               HOME/'Dropbox',HOME/'OneDrive',HOME/'Google Drive',ROOT,HOME/'.ssh',HOME/'.config/rclone'))


def check_managed(path, previous=False):
    root = Path(path)
    folders = root.parents if previous else (root,*root.parents)
    require(not protected(path) and not any(os.path.lexists(folder/'.stfolder') for folder in folders),
            '공식 클라이언트·기존 동기화·보호 경로와 중복됩니다.')


def check_syncable(v, names, sharing=False):
    previous = sharing and v.get('unshared')
    check_managed(v['path'],previous)
    root = Path(v['path'])
    require(not any(os.path.lexists(folder/'.git') for folder in (root,*root.parents)),
            '활성 Git 작업 트리 대신 별도 입력 사본을 이용하세요.')
    for name, directory in names.values():
        if previous and directory and name=='.stfolder':
            continue
        require(Path(name).name not in ('.git','.stfolder') and not name.lower().endswith(('.sqlite','.sqlite3','.db','-wal','-shm','-journal')),
                '활성 Git·DB·기존 동기화 경로입니다. Git 또는 일관된 백업 사본을 이용하세요.')
        if not directory:
            with open(Path(v['path']) / name,'rb') as file:
                require(file.read(16) != b'SQLite format 3\0', '열린 DB 대신 일관된 백업 사본을 이용하세요.')


def host_key(host):
    require(re.fullmatch(r'[a-zA-Z0-9_][\w.-]*@[A-Za-z0-9][A-Za-z0-9.-]*',host))
    known = HOME / '.ssh/known_hosts'
    lines = command(['/usr/bin/ssh-keygen','-F',host.split('@')[1],'-f',str(known)], MOUNT_ERROR).decode().splitlines()
    keys = sorted(line for line in lines if line and not line.startswith('#'))
    require(keys, MOUNT_ERROR)
    return digest(keys)


def ssh_options():
    return ['-F','/dev/null','-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o','UpdateHostKeys=no',
            '-o','GlobalKnownHostsFile=/dev/null','-o','UserKnownHostsFile='+str(HOME/'.ssh/known_hosts')]


def fuse_support():
    binary = tool('sshfs')
    fuse = Path('/Library/Filesystems/macfuse.fs/Contents/Info.plist')
    require(fuse.is_file(), MOUNT_ERROR)
    version = plistlib.loads(fuse.read_bytes())['CFBundleShortVersionString']
    arch = platform.machine()
    require(arch in ('arm64','x86_64') and arch in command(['/usr/bin/lipo','-archs',binary],MOUNT_ERROR).decode().split(), MOUNT_ERROR)
    require(int(platform.mac_ver()[0].split('.')[0]) >= 14 and int(version.split('.')[0]) >= 4, MOUNT_ERROR)
    help_text = subprocess.run([binary,'-h'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=10).stdout
    fskit = b'fskit' in help_text.lower() and int(version.split('.')[0]) >= 5 and int(platform.mac_ver()[0].split('.')[0]) >= 15
    return f'{arch} · macFUSE {version} · FSKit ' + ('지원 옵션 확인' if fskit else '미확인 · 기본 드라이버만 사용')


def register(db, body):
    kind = body['kind']
    v = dict(id=new_id(),kind=kind,name=safe_text(body['name'],80),writable=False)
    require(kind in ('local','external','smb','cloud','sshfs'))
    if kind == 'cloud':
        v.update(alias=body['alias'],path=relative(body['path']) if body['path'] else '')
        v['provider'],v['identity'] = cloud_config(v['alias'])
        v['free'],v['detail'] = cloud_stat(v)
    else:
        path = Path(safe_text(body['path'],4096))
        require(path.is_absolute() and path == path.resolve(strict=True) and path.is_dir() and not overlaps(path,ROOT), BAD)
        v['path'] = str(path)
        if kind == 'sshfs':
            host = body['host']
            remote_path = body['remotePath']
            require(re.fullmatch(r'/[A-Za-z0-9_./-]+',remote_path) and relative(remote_path[1:]))
            pin = host_key(host)
            support = fuse_support()
            require(not path.is_mount() and not any(path.iterdir()), '비어 있는 전용 마운트 폴더가 필요합니다.')
            if body.get('pin') != pin:
                return dict(pin=pin,message=f'{support}\nknown_hosts SHA-256: {pin}\n{host}:{remote_path} · 읽기 전용 연결을 승인하세요.')
            require(not any(item['kind']!='cloud' and not item.get('revoked') and overlaps(path,item['path'])
                            for item in rows(db,'volume')), '등록된 원본 또는 중첩 경로입니다.')
            command([tool('sshfs'),host+':'+remote_path,str(path),*ssh_options(),'-o','ro,nosuid,nodev,noexec'],MOUNT_ERROR)
            v.update(host=host,remotePath=remote_path,pin=pin)
        v['identity'],v['detail'] = local_identity(path, kind)
        if kind in ('local','external') and sys.platform == 'darwin':
            dev = command(['/bin/df','-P',str(path)]).decode().splitlines()[-1].split()[0]
            require(dev.startswith('/dev/disk'), '네트워크 공유는 SMB·SSHFS로 등록하세요.')
            if kind == 'external':
                volume = plistlib.loads(command(['/usr/sbin/diskutil','info','-plist',dev]))
                require(volume.get('Internal') is False, '외장 볼륨을 선택하세요.')
    with locked('registration'):
        for item in rows(db,'volume'):
            if item.get('revoked'):
                continue
            if kind == 'cloud' or item['kind'] == 'cloud':
                duplicate = item['identity'] == v['identity'] and (
                    not v['path'] or not item['path'] or overlaps(v['path'],item['path']))
            else:
                duplicate = item['identity'] == v['identity'] or overlaps(item['path'],v['path'])
            require(not duplicate, '등록된 원본 또는 중첩 경로입니다.')
        save(db,'volume',v['id'],v)
    return dict(message='읽기 전용 등록 완료 · 모델·프로젝트 접근 권한은 부여하지 않았습니다.')


def restic_env():
    password = command(['/usr/bin/security','find-generic-password','-s','MARU Restic','-a','volume-desk','-w'],NOKEY).rstrip(b'\n')
    require(password and b'\0' not in password,NOKEY)
    return {'HOME':str(HOME),'PATH':TOOLS,'RESTIC_PASSWORD':password.decode()}


def restic(repo, *args, timeout=None, progress=None):
    check(repo)
    require(repo['kind'] in ('external','local','smb'), BAD)
    flags = [] if repo['writable'] else ['--no-lock']
    argv = [tool('restic'),'-r',repo['path'],'--no-cache',*flags,*args]
    if progress:
        return transfer_command(argv,CORRUPT,progress,env=restic_env())
    return command(argv,CORRUPT,timeout,restic_env())


def snapshots(repo):
    return sorted(json.loads(restic(repo,'snapshots','--json')),key=lambda s:restic_time(s['time']), reverse=True)


def snapshot_tree(repo, key, item=''):
    require(re.fullmatch('[a-f0-9]{64}',key))
    snap = next((s for s in snapshots(repo) if s['id'] == key),None)
    require(snap and len(snap['paths']) == 1, CHANGED)
    root = Path(snap['paths'][0])
    require(root.is_absolute() and root != Path('/'), BAD)
    relative(str(root)[1:])
    nodes = {}
    for line in restic(repo,'ls','--json',key).splitlines():
        entry = json.loads(line)
        if entry.get('message_type',entry.get('struct_type')) != 'node':
            continue
        path = Path(entry['path'])
        if path == root or path in root.parents:
            require(entry['type'] == 'dir', BAD)
            continue
        name = relative(str(path.relative_to(root)))
        require(entry['type'] in ('file','dir'), '링크가 있는 스냅샷입니다. 다른 시점을 선택하세요.')
        if entry['type'] == 'file' and (not item or item == name):
            require(fold(name) not in nodes, CHANGED)
            nodes[fold(name)] = dict(name=name,size=entry.get('size',0),mode=entry['mode'] & 0o777,
                                     mtime=entry['mtime'],path=str(path))
    require(nodes, '선택한 복원 파일이 없습니다.')
    return root, list(nodes.values())


def retention(repo, keep):
    require(1 <= keep <= 1000)
    report = json.loads(restic(repo,'forget','--dry-run','--json','--keep-last',str(keep)))
    return sorted(s['id'] for group in report for s in group.get('remove') or [])


def restic_time(value):
    # Go RFC3339Nano omits trailing zeroes; Python 3.9 accepts only 3 or 6 fractional digits.
    normalized = re.sub(r'\.(\d{1,9})(?=Z|[+-])',lambda match:'.'+match[1].ljust(6,'0')[:6],value)
    return datetime.datetime.fromisoformat(normalized.replace('Z','+00:00')).timestamp()


def restore(repo, target, key, item, destination):
    root, nodes = snapshot_tree(repo,key,item)
    args = ['restore',key,'--verify']
    if item:
        require(not any(c in nodes[0]['path'] for c in '*?[]\\'), '패턴 문자가 있는 경로는 전체 복원으로 시험하세요.')
        args += ['--include',nodes[0]['path']]
    with tempfile.TemporaryDirectory(dir=target['path'],prefix='.maru-restore-') as folder:
        restic(repo,*args,'--target',folder)
        for entry in nodes:
            path = Path(folder) / entry['path'][1:]
            require(path.resolve(strict=True) == path, CORRUPT)
            actual = local_file(path)
            expected = stream_hash([tool('restic'),'-r',repo['path'],'--no-cache','--no-lock','dump',key,entry['path']],CORRUPT,restic_env())
            stamp = restic_time(entry['mtime'])
            require(actual['hash'] == expected and actual['size'] == entry['size'] and
                    actual['mode'] & 0o777 == entry['mode'] and abs(actual['mtime']/1e9-stamp) < 0.00001, CORRUPT)
        check(target,True)
        exclusive_move(Path(folder)/str(root)[1:],Path(target['path'])/destination)


def syncthing(endpoint, body=None, method=None):
    gui = ET.parse(HOME/'Library/Application Support/Syncthing/config.xml').getroot().find('gui')
    require(gui is not None and gui.findtext('apikey') and gui.findtext('address') in ('127.0.0.1:8384','localhost:8384'),SYNC_ERROR)
    connection = http.client.HTTPConnection('127.0.0.1',8384,timeout=10)
    try:
        connection.request(method or ('POST' if body else 'GET'),'/rest/'+endpoint,
                           body=json.dumps(body) if body else None,
                           headers={'X-API-Key':gui.findtext('apikey'),'Content-Type':'application/json'})
        response = connection.getresponse()
        require(200 <= response.status < 300,SYNC_ERROR)
        return json.loads(response.read() or b'{}')
    finally:
        connection.close()


def sync_plan(v, options):
    folder = safe_text(options['share'],64)
    device = options['device']
    require(re.fullmatch('[a-zA-Z0-9_-]+',folder) and re.fullmatch('[A-Z2-7]{7}(-[A-Z2-7]{7}){7}',device))
    require(options['direction'] in ('sendonly','receiveonly','sendreceive'))
    config = syncthing('config')
    require(all(f['id'] != folder and not overlaps(Path(f['path']).expanduser().resolve(),v['path']) for f in config['folders']),
            '기존 Syncthing 공유와 충돌합니다.')
    own = syncthing('system/status')['myID']
    require(device != own)
    known = any(d['deviceID'] == device for d in config['devices'])
    require(known or device in syncthing('cluster/pending/devices'), '승인 대기 중이거나 등록된 상대 기기만 선택하세요.')
    return dict(known=known,own=own,config=digest(config))


def share(db, v, options, state):
    require(state == sync_plan(v,options), CHANGED)
    device = options['device']
    if not state['known']:
        dev = syncthing('config/defaults/device')
        dev.update(deviceID=device,autoAcceptFolders=False,introducer=False)
        syncthing('config/devices',dev)
    body = syncthing('config/defaults/folder')
    body.update(id=options['share'],label=v['name'],path=v['path'],type=options['direction'],
                devices=[{'deviceID':d} for d in (state['own'], device)],maxConflicts=-1,
                versioning={'type':'staggered','params':{'maxAge':'31536000','cleanInterval':'3600'}},
                paused=True,ignoreDelete=False)
    syncthing('config/folders',body)
    v.update(share=options['share'],device=device,direction=options['direction'],paused=True,
             recovery=options['recovery'],owner=state['own'])
    # Keep a handle to the paused folder if verification or activation fails.
    save(db,'volume',v['id'],v)
    set_sync_paused(db,v,False,options['recovery'])


def sync_folder(v, strict=True):
    require(v.get('share'))
    folder = syncthing('config/folders/'+v['share'])
    require(folder['id']==v['share'] and Path(folder['path']).expanduser()==Path(v['path']), CHANGED)
    if strict:
        own = syncthing('system/status')['myID']
        require(own==v.get('owner',own) and folder['type']==v['direction'] and
                {d['deviceID'] for d in folder['devices']}-{own}=={v['device']} and
                folder.get('maxConflicts')==-1 and folder.get('versioning',{}).get('type')=='staggered' and
                not folder.get('ignoreDelete'), CHANGED)
    return folder


def set_sync_paused(db, v, paused, recovery):
    folder = sync_folder(v,strict=not paused)
    if not paused:
        check(v,True)
        checkpoint = fetch(db,'checkpoint',v['id'])
        require(checkpoint and checkpoint['id']==recovery, '검증한 복원 시점이 바뀌었습니다. 새로고침 후 다시 승인하세요.')
        verified_checkpoint(db,checkpoint)
        v['recovery'] = recovery
    if folder['paused']!=paused:
        syncthing('config/folders/'+v['share'],{'paused':paused},method='PATCH')
        require(sync_folder(v,strict=not paused)['paused']==paused, SYNC_ERROR)
    v['paused'] = paused
    save(db,'volume',v['id'],v)


def verified_checkpoint(db, checkpoint):
    repo = fetch(db,'volume',checkpoint['repo'])
    require(repo and repo.get('tested')==checkpoint['id'],
            '삭제 전파 전에 해당 백업을 새 위치에 전체 복원하고 검증하세요.')
    require(any(s['id']==checkpoint['id'] for s in snapshots(repo)),CORRUPT)


def sync_observation(v):
    check(v)
    if sync_folder(v)['paused']:
        return dict(message='동기화 일시 중지 · 충돌 양본 비교 가능',paused=True)
    status = syncthing('db/status?folder='+v['share'])
    connection = syncthing('system/connections')['connections'].get(v['device'],{})
    online = bool(connection.get('connected'))
    message = ('연결됨' if online else '재연결 대기') + ' · ' + status['state'] + f" · 남은 파일 {status['needFiles']}"
    return dict(message=message,paused=False,online=online,sequence=status.get('sequence'))


def file_names(v, conflicts=False):
    _,names = inventory(v,{'exclude':'*'})
    return sorted(name for name,directory in names.values() if not directory and (not conflicts or conflict_original(name)))


def monitor_share(db, v):
    key = v['id']
    previous = fetch(db,'sync',key,{})
    try:
        current = sync_observation(v)
        if not current['paused']:
            if current['sequence'] is not None and current['sequence']==previous.get('sequence'):
                current['conflicts'] = previous.get('conflicts','')
            else:
                names = file_names(v,conflicts=True)
                current['conflicts'] = digest(names) if names else ''
                if names and current['conflicts']!=previous.get('conflicts'):
                    event(digest([key,names]),'동기화 충돌 · 양본 비교 및 선택 필요')
    except (ValueError,OSError,KeyError,TypeError,http.client.HTTPException,ET.ParseError,subprocess.SubprocessError) as error:
        current = dict(message=error_message(error),online=False)
    if current.get('online') is False and previous.get('online') is not False:
        event(key,'동기화 연결 해제 또는 권한 변경 · 기기와 공유 범위 확인')
    if current!=previous:
        save(db,'sync',key,current)
    return current['message']


def conflict_original(name):
    path = Path(relative(name))
    match = re.fullmatch(r'(.+)\.sync-conflict-\d{8}-\d{6}-[a-zA-Z0-9]{7}(\.[^.]*)?',path.name)
    if not match or any(p in ('.stfolder','.stversions','.git') for p in path.parts):
        return None
    return relative(str(path.with_name(match[1]+(match[2] or ''))))


def conflict_plan(v, o):
    check(v,True)
    require(not (o['purpose'] or o['target'] or o['include'] or o['exclude'] or o['rate']))
    require(sync_folder(v)['paused'], '동기화를 일시 중지한 뒤 선택하세요.')
    name = o['item']
    original = conflict_original(name)
    require(original, '비교할 Syncthing 충돌 파일을 선택하세요.')
    meta = local_file(child(v,name))
    current = child(v,original)
    old = local_file(current) if os.path.lexists(current) else None
    dest = original
    changes = []
    for label, file, info in (('현재',original,old),('충돌본',name,meta)):
        if info:
            stamp = datetime.datetime.fromtimestamp(info['mtime']/1e9).isoformat(timespec='seconds')
            changes.append(f"{label} · {file} · {info['size']} B · {stamp} · SHA-256 {info['hash']}")
        else:
            changes.append(label+' · '+file+' · 없음')
    if o['suffix']:
        require(not o['overwrite'])
        dest = str(Path(original).with_name(current.stem+'-'+o['suffix']+current.suffix))
        require(not any(fold(entry.name)==fold(Path(dest).name) for entry in current.parent.iterdir()), '다른 보존 이름을 입력하세요.')
        old = None
    blocked = bool(old and not o['overwrite'])
    changes.append(('충돌 · 접미사 또는 덮어쓰기 승인 필요' if blocked else '기존 파일 별도 보존 후 교체' if old else '사본 추가')+' · '+dest)
    require(shutil.disk_usage(v['path']).free>=meta['size'],SPACE)
    return dict(source=v['identity'],target=v['identity'],revision=digest(changes),changes=changes,
                detail='선택한 충돌본을 복사합니다. 양본은 보존되며 동기화 재개는 별도 승인입니다.',
                size=meta['size'],options=o,blocked=blocked,entries=[dict(name=name,dest=dest,meta=meta,old=old)])


def rsync_info():
    binary = tool('rsync')
    version = command([binary,'--version']).decode().splitlines()[0]
    # Mounted paths use the same local binary at both ends. Never assume GNU flags on openrsync.
    help_text = subprocess.run([binary,'--help'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=10).stdout
    # GNU rsync lists --whole-file but usually omits the negated option from --help.
    supported = b'--partial-dir' in help_text and subprocess.run(
        [binary,'--partial-dir=.partial','--no-whole-file','--version'],
        stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10).returncode == 0
    return version, supported


def options_for(body):
    options = {k:body.get(k,'') for k in ('source','target','action','include','exclude','purpose','suffix',
                                           'snapshot','item','device','direction','share','recovery','version')}
    for value in options.values():
        if value:
            safe_text(value,4096)
    options['rate'] = int(body.get('rate') or 0)
    require(0 <= options['rate'] <= 100000000)
    options['keep'] = int(body.get('keep') or 7)
    options['overwrite'] = body.get('overwrite') is True
    options['keyCopy'] = body.get('keyCopy') is True
    options['propagate'] = body.get('propagate') is True
    require(options['action'] in (*TRANSFERS,'backup','init','restore','forget','check','share'))
    require(options['purpose'] in ('','vault','omp','model','source','release'))
    if options['suffix']:
        require(re.fullmatch(r'[\w -]{1,64}',options['suffix']))
    return options


def restore_source(db, src, dst):
    record = fetch(db,'restored',src['id'])
    require(record and dst['path']==record['original'], '복원 시험 위치와 해당 스냅샷의 원위치를 선택하세요.')
    return dict(src,restoreRoot=src['path'],rootIdentity=src['identity'],path=record['path'],identity=record['identity'])


def compute(db, o):
    action = o['action']
    src = fetch(db,'volume',o['source'])
    if action=='resolve':
        return conflict_plan(src,o)
    dst = fetch(db,'volume',o['target']) if action not in ('share','check','forget','init') else None
    check(src, action in ('share','forget','init'))
    require(not src.get('share') or action == 'backup', '실시간 동기화를 먼저 중지하세요.')
    if dst:
        check(dst,True)
        require(src['id'] != dst['id'] and src['identity'] != dst['identity'] and not dst.get('share'), BAD)
        require(action=='backup' or not dst.get('repository'), '백업 전용 저장소에는 Restic으로만 쓸 수 있습니다.')
        if src['kind'] != 'cloud' and dst['kind'] != 'cloud':
            require(not overlaps(src['path'],dst['path']),BAD)
    else:
        require(action in ('share','check','forget','init'))
    if action in ('copy','scp','rsync','rclone') and o['item']:
        relative(o['item'])
        require(not o['include'] and not o['exclude'], '단일 파일과 포함·제외 패턴은 함께 사용할 수 없습니다.')
    if action=='apply':
        require(not (o['include'] or o['exclude'] or o['purpose'] or o['suffix'] or o['item']))
        src = restore_source(db,src,dst)
        check(src)
    cloud = [v for v in (src,dst) if v and v['kind'] == 'cloud']
    require((action == 'rclone') == bool(cloud) and len(cloud) <= 1, '클라우드 한 곳과 로컬 폴더를 rclone으로 연결하세요.')
    if cloud:
        check_managed((src if dst['kind']=='cloud' else dst)['path'])
    plan = dict(source=src['identity'],target=dst['identity'] if dst else '',changes=[],size=0,detail='',options=o)
    if action in ('init','check','forget'):
        require(src['kind'] in ('local','external','smb'))
        if action == 'init':
            require(not any(Path(src['path']).iterdir()), '초기화에는 빈 전용 폴더가 필요합니다.')
            restic_env()
            plan['detail'] = 'Restic 암호화 저장소 초기화 · 키체인 MARU Restic'
        else:
            snaps = snapshots(src)
            plan['revision'] = digest(snaps)
            plan['detail'] = f"Restic · 스냅샷 {len(snaps)}개"
            if action == 'forget':
                require(o['keyCopy'] and src.get('tested') and snaps and src['tested'] == snaps[0]['id'],
                        '최신 전체 복원 시험과 별도 복구 키 확인이 필요합니다.')
                plan['remove'] = retention(src,o['keep'])
                require(plan['remove'] and src['tested'] not in plan['remove'], '정리할 이전 시점이 없습니다.')
                require(not any(v.get('recovery') in plan['remove'] for v in rows(db,'volume')),
                        '동기화 복구에 사용 중인 시점입니다. 보존 개수를 늘리세요.')
                plan['changes'] = ['삭제 · '+x for x in plan['remove']]
                plan['detail'] += f" · 그룹별 최근 {o['keep']}개 보존 · 데이터 블록 정리 제외"
        return plan
    if action == 'restore':
        require(dst['kind'] == 'local','새 로컬 폴더에 먼저 복원하세요.')
        root, nodes = snapshot_tree(src,o['snapshot'],o['item'])
        plan['size'] = sum(n['size'] for n in nodes)
        require(not overlaps(root,dst['path']), '원본과 분리된 새 복원 위치를 선택하세요.')
        prefix = '복원-'+o['snapshot'][:12]+'-'+digest(o['item'])[:8]
        plan['folder'] = prefix
        count = 1
        while os.path.lexists(Path(dst['path'])/plan['folder']):
            count += 1
            plan['folder'] = prefix+'-'+str(count)
        plan['original'] = str(root)
        plan['changes'] = ['추가 · '+n['name'] for n in nodes]
        plan['detail'] = '새 위치 · '+plan['folder']+' · 실제 내용·권한·시각 검증'
        plan['revision'] = digest(nodes)
    else:
        if src['kind']!='cloud' and action!='apply':
            check_vault(db,src,Path(src['path']),dst['id'] if o['purpose']=='vault' else None)
        files, names = inventory(src, o if action not in ('backup','share') else None)
        require(files, '빈 원본 또는 일치하는 파일이 없습니다. 연결과 범위를 확인하세요.')
        plan['revision'] = digest([files,names])
        if action=='apply':
            require(plan['revision']==fetch(db,'restored',src['id'])['revision'], CORRUPT)
            plan['restored'] = src['identity']
        plan['size'] = sum(f['size'] for f in files.values())
        if action == 'backup':
            require(not o['include'] and not o['exclude'], '백업은 등록한 루트 전체를 보관합니다.')
            require(not src.get('repository'),'백업 저장소 자체는 백업 원본이 될 수 없습니다.')
            plan['history'] = digest(snapshots(dst))
            plan['detail'] = 'Restic · 암호화·중복 제거 전 최대 용량'
            plan['changes'] = ['백업 · '+name for name in sorted(files)]
        elif action == 'share':
            require(o['propagate'] and not o['include'] and not o['exclude'], '전체 공유와 삭제 전파는 별도 승인이 필요합니다.')
            require(not src.get('repository'),'백업 전용 저장소를 동기화할 수 없습니다.')
            check_syncable(src,names,sharing=True)
            snapshot = fetch(db,'checkpoint',src['id'])
            require(snapshot and snapshot['revision'] == plan['revision'] and snapshot['id'] == o['recovery'],
                    '현재 판본을 Restic으로 먼저 백업하고 복구 시점 ID를 입력하세요.')
            verified_checkpoint(db,snapshot)
            plan['sync'] = sync_plan(src,o)
            plan['detail'] = f"{o['device']} · {o['direction']} · {o['share']} · 삭제 전파 · 충돌 양본 보존"
            plan['changes'] = ['공유 · '+name for name in sorted(files)]
        else:
            if action == 'scp':
                require(len(files) == 1, 'SCP는 파일 한 개만 선택하세요.')
                tool('scp')
            if action == 'rsync':
                version, resume = rsync_info()
                plan.update(resume=resume,detail=f'양쪽 로컬 실행 · {version} · '+('부분 재개 지원' if resume else '중단 파일은 처음부터 재전송'))
            else:
                plan['detail'] = 'SHA-256 실제 재읽기 · 중단 파일은 처음부터 재전송'
            if cloud:
                plan['detail'] += ' · '+cloud_stat(cloud[0])[1]
            if o['purpose'] in ('omp','model','vault'):
                require(dst['kind']=='local','검증된 로컬 사본만 사용할 수 있습니다.')
            if o['purpose'] == 'omp':
                require(src['kind']!='cloud','클라우드 입력은 로컬에 검증 복사한 뒤 선택하세요.')
                check_syncable(src,names)
            if o['purpose'] == 'model':
                require(o['version'] and len(files)==1 and next(iter(files)).lower().endswith('.gguf'), '모델 판본과 GGUF 한 개를 선택하세요.')
            target, target_names = inventory(dst)
            if cloud:
                local_names = names if dst['kind']=='cloud' else target_names
                require(not any(Path(n).name=='.stfolder' for n,_ in local_names.values()),
                        '기존 동기화 하위 폴더가 있습니다. 분리된 전송 경로를 선택하세요.')
            plan['other'] = digest([target,target_names])
            plan['size'] = 0
            plan['entries'] = []
            if o['purpose'] in ('source','release'):
                require(dst.get('purpose',o['purpose']) == o['purpose'],'편집 원본과 승인 산출물은 서로 다른 저장소에 보관하세요.')
            for name, meta in sorted(files.items()):
                dest = name
                old = target.get(name)
                if o['purpose']=='model':
                    require(re.fullmatch(r'[\w][\w .-]{0,55}',o['version']), '모델 판본 이름을 확인하세요.')
                    require(not o['suffix'], '모델 보관은 원래 GGUF 이름을 사용하세요.')
                    import model_library
                    model_root = model_library.backup.ROOT
                    require(not os.path.lexists(model_root/'models'/('검증 '+o['version'])/Path(name).name),'이미 등록한 모델 판본입니다.')
                    require(shutil.disk_usage(HOME).free > meta['size']+1024**3,SPACE)
                if old and old['hash'] == meta['hash']:
                    plan['changes'].append('동일 · '+name)
                    if o['purpose'] in ('vault','model'):
                        plan['entries'].append(dict(name=name,dest=dest,meta=meta,old=old,identical=True))
                    continue
                if old and o['suffix']:
                    p = Path(name)
                    dest = str(p.with_name(p.stem+'-'+o['suffix']+p.suffix))
                    old = target.get(dest)
                    if old and old['hash']==meta['hash']:
                        plan['changes'].append('동일 · '+dest)
                        if o['purpose']=='vault':
                            plan['entries'].append(dict(name=name,dest=dest,meta=meta,old=old,identical=True))
                        continue
                    require(not old,'다른 보존 이름을 입력하세요.')
                for part in [Path(dest), *Path(dest).parents]:
                    if part == Path('.'):
                        continue
                    match = target_names.get(fold(part)) or names.get(fold(part))
                    require(not match or match == [str(part),str(part)!=dest], '대소문자·정규화·파일/폴더 이름 충돌입니다.')
                require(dest == name or fold(dest) not in names, '보존 이름이 원본과 충돌합니다.')
                reason = '추가'
                if old:
                    conflicts = not o['overwrite'] or dst['kind']=='cloud'
                    if conflicts:
                        plan['blocked'] = True
                    reason = '충돌 · 양본 보존 이름 필요' if conflicts else '덮어쓰기 · 기존 파일 별도 보존'
                plan['changes'].append(reason+' · '+dest)
                plan['entries'].append(dict(name=name,dest=dest,meta=meta,old=old))
                plan['size'] += meta['size']
            if o['rate']:
                require(action in ('scp','rsync','rclone'),'대역폭 제한은 SCP·rsync·rclone만 지원합니다.')
    if dst:
        free = cloud_stat(dst)[0] if dst['kind']=='cloud' else shutil.disk_usage(dst['path']).free
        require(free < 0 or free >= plan['size'], SPACE)
        if free < 0:
            plan['detail'] += ' · 잔여 할당량 미제공'
    return plan


def exclusive_move(source, target):
    if sys.platform == 'darwin':
        libc = ctypes.CDLL(None,use_errno=True)
        if libc.renamex_np(os.fsencode(source),os.fsencode(target),4) != 0:  # RENAME_EXCL
            raise OSError(ctypes.get_errno(),'exclusive move')
    elif source.is_dir():
        require(not os.path.lexists(target), CHANGED)
        os.rename(source,target)
    else:
        os.link(source,target)
        source.unlink()


def child(v, name, make=False):
    root = Path(v['path'])
    path = root / relative(name)
    parent = root
    for component in Path(name).parts[:-1]:
        parent /= component
        if make:
            parent.mkdir(mode=0o700,exist_ok=True)
        require(parent.resolve(strict=True) == parent and parent.stat().st_dev == root.stat().st_dev, CHANGED)
    require(not path.is_symlink(),CHANGED)
    return path


def rclone_transfer(v, args, progress):
    transfer_command(rargs(v,*args,'--use-json-log','--stats=1s','--stats-log-level=NOTICE'),CLOUD_ERROR,progress)


def stage_file(src, entry, stage, plan, progress):
    o = plan['options']
    name = entry['name']
    rate = o['rate']
    if src['kind'] == 'cloud':
        args = ['copyto',remote(src,name),str(stage),'--immutable']
        if rate:
            args += ['--bwlimit',str(rate)+'k']
        rclone_transfer(src,args,progress)
    else:
        source = child(src,name)
        if o['action'] == 'scp':
            args = [tool('scp'),'-p',*ssh_options()]
            if rate:
                args += ['-l',str(rate*8)]
            source_arg = str(source)
            if src['kind']=='sshfs':
                source_arg = src['host']+':'+src['remotePath'].rstrip('/')+'/'+name
            transfer_command([*args,source_arg,str(stage)],MOUNT_ERROR,progress,stage)
        elif o['action'] == 'rsync':
            args = [tool('rsync'),'-pt']
            if rate:
                args += ['--bwlimit='+str(rate)]
            if plan['resume']:
                args += ['--partial-dir=.partial','--no-whole-file','--checksum']
            transfer_command([*args,str(source),str(stage)],'rsync 전송 중단 · 옵션·공간과 연결을 확인하세요.',progress,stage)
        else:
            with os.fdopen(os.open(source,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as reader, stage.open('xb') as writer:
                require(stat.S_ISREG(os.fstat(reader.fileno()).st_mode), CHANGED)
                for data in iter(lambda:reader.read(1024*1024),b''):
                    writer.write(data)
                    progress(writer.tell())
                writer.flush()
                os.fsync(writer.fileno())
            shutil.copystat(source,stage,follow_symlinks=False)
    require(local_file(stage)['hash'] == entry['meta']['hash'],CORRUPT)


def activate_model(target, checksum, version):
    import model_library
    model_library.backup.prepare()
    group = '검증 '+version
    root = model_library.backup.ROOT
    with open(root/'.lock','a') as file:
        fcntl.flock(file,fcntl.LOCK_EX | fcntl.LOCK_NB)
        if group not in model_library.groups(root):
            model_library.action('create',dict(group=group))
        model_library.action('import',dict(group=group,path=str(target)))
        require(local_file(root/'models'/group/target.name)['hash']==checksum,CORRUPT)
    return group


def progress_tracker(db, job):
    start = time.monotonic()
    updated = 0
    def progress(count, force=False):
        nonlocal updated
        elapsed = time.monotonic()-start
        if force or elapsed - updated >= 0.4:
            updated = elapsed
            require(not fetch(db,'pause',job['id']),PAUSED)
            done = min(count,job['size'])
            job.update(done=done,speed=int(done/max(elapsed,0.001)))
            save(db,'job',job['id'],job)
    return progress


def transfer(db, src, dst, plan, job):
    o = plan['options']
    completed = 0
    update = progress_tracker(db,job)
    def progress(part):
        update(completed+part)
    for entry in plan['entries']:
        require(not fetch(db,'pause',job['id']),PAUSED)
        check(src)
        check(dst,True)
        checksum = entry['meta']['hash']
        name = entry['dest']
        if dst['kind']=='cloud':
            source = child(src,entry['name'])
            require(local_file(source) == entry['meta'], CHANGED)
            args = ['copyto',str(source),remote(dst,name),'--immutable','--ignore-existing']
            if o['rate']:
                args += ['--bwlimit',str(o['rate'])+'k']
            rclone_transfer(dst,args,progress)
            require(stream_hash(rargs(dst,'cat',remote(dst,name)), CLOUD_ERROR)==checksum, CORRUPT)
        else:
            target = child(dst,name,True)
            if entry.get('identical'):
                require(local_file(target)==entry['old'],CHANGED)
                if o['purpose']=='vault':
                    save(db,'vault',digest([dst['id'],name]),dict(source=src['id'],target=dst['id'],name=name,sourceName=entry['name'],hash=checksum))
                else:
                    job['group'] = activate_model(target,checksum,o['version'])
                continue
            with contextlib.ExitStack() as stack:
                if plan.get('resume'):
                    cache = ROOT/'partial'/digest([src['identity'],dst['identity'],entry])
                    cache.mkdir(mode=0o700,parents=True,exist_ok=True)
                    partial = cache/'data'
                    require(not partial.is_symlink(),CHANGED)
                    stage_file(src,entry,partial,plan,progress)
                folder = stack.enter_context(tempfile.TemporaryDirectory(dir=target.parent,prefix='.maru-'))
                stage = Path(folder)/'data'
                if plan.get('resume'):
                    if partial.stat().st_dev==target.parent.stat().st_dev:
                        exclusive_move(partial,stage)
                    else:
                        shutil.copy2(partial,stage)
                        require(local_file(stage)['hash']==checksum,CORRUPT)
                    shutil.rmtree(cache)
                else:
                    stage_file(src,entry,stage,plan,progress)
                check(src)
                check(dst,True)
                require(target==child(dst,name),CHANGED)
                require(not fetch(db,'pause',job['id']),PAUSED)
                if o['action']=='resolve':
                    require(sync_folder(src)['paused'],CHANGED)
                old = entry['old']
                if old:
                    require(local_file(target)==old,CHANGED)
                    previous = target.with_name(target.name+'.maru-'+job['id'][:12])
                    exclusive_move(target,previous)
                try:
                    if old:
                        require(local_file(previous)==old,CHANGED)
                    exclusive_move(stage,target)
                except (OSError,DeskError):
                    if old and not os.path.lexists(target):
                        exclusive_move(previous,target)
                    raise
                require(local_file(target)['hash']==checksum,CORRUPT)
            if o['purpose']=='vault':
                save(db,'vault',digest([dst['id'],name]),dict(source=src['id'],target=dst['id'],name=name,sourceName=entry['name'],hash=checksum))
            if o['purpose']=='model':
                job['group'] = activate_model(target,checksum,o['version'])
        completed += entry['meta']['size']
        update(completed,force=True)
    if o['purpose'] in ('source','release'):
        dst['purpose'] = o['purpose']
        save(db,'volume',dst['id'],dst)


def execute(db, plan, job):
    o = plan['options']
    action = o['action']
    src = fetch(db,'volume',o['source'])
    dst = fetch(db,'volume',o['target'])
    if action == 'init':
        restic(src,'init')
        src.update(repository=True)
        save(db,'volume',src['id'],src)
        return '암호화 저장소 초기화 완료'
    if action == 'backup':
        summary = restic(dst,'backup','--json','--one-file-system',src['path'],progress=progress_tracker(db,job))
        require(summary and summary.get('snapshot_id'),CORRUPT)
        prefix = summary['snapshot_id']
        require(re.fullmatch('[a-f0-9]{8,64}',prefix),CORRUPT)
        keys = [s['id'] for s in snapshots(dst) if s['id'].startswith(prefix) and s['paths']==[src['path']]]
        require(len(keys)==1,CORRUPT)
        key = keys[0]
        restic(dst,'check')
        require(digest(list(inventory(src))) == plan['revision'], CHANGED)
        dst.update(lastBackup=now(),repository=True, tested='')
        save(db,'volume',dst['id'],dst)
        save(db,'checkpoint',src['id'],dict(revision=plan['revision'],repo=dst['id'],id=key))
        return '암호화 백업 완료 · '+key
    if action in ('restore','check','forget'):
        tested = src.get('tested','')
        src['tested'] = ''
        save(db,'volume',src['id'],src)
        restic(src,'check','--read-data')
        if action == 'restore':
            restore(src,dst,o['snapshot'],o['item'],plan['folder'])
            path = Path(dst['path'])/plan['folder']
            identity = local_identity(path,dst['kind'])[0]
            revision = digest(list(inventory(dict(dst,path=str(path)))))
            save(db,'restored',dst['id'],dict(path=str(path),identity=identity,revision=revision,original=plan['original']))
            src.update(lastRestore=now(),tested=o['snapshot'] if not o['item'] else '')
            save(db,'volume',src['id'],src)
            return '새 위치 복원 · SHA-256·시각·권한 대조 완료'
        if action == 'forget':
            require(retention(src,o['keep']) == plan['remove'], CHANGED)
            restic(src,'forget',*plan['remove'])
            return '승인된 이전 시점만 정리 완료'
        src['tested'] = tested
        save(db,'volume',src['id'],src)
        return '저장소 전체 읽기 검사 완료'
    if action == 'share':
        share(db,src,o,plan['sync'])
        return '승인한 기기·폴더 공유 완료 · 충돌 양본 보존'
    if action=='apply':
        src = restore_source(db,src,dst)
    if action=='resolve':
        transfer(db,src,src,plan,job)
        return '충돌본 복사 및 SHA-256 검증 완료 · 양본 보존 · 동기화 일시 중지 유지'
    transfer(db,src,dst,plan,job)
    return '전송 및 SHA-256 재읽기 검증 완료 · 원본 보존'


def event(key, title, urgent=True):
    try:
        import operations_feed
        operations_feed.record('storage',key,title,urgent=urgent)
    except (ImportError,OSError,ValueError,sqlite3.Error):
        # The private job journal remains authoritative even when the incident feed is unavailable.
        return False
    return True


def error_message(exc):
    if isinstance(exc,DeskError):
        return str(exc)
    if isinstance(exc,OSError):
        return SPACE if exc.errno == 28 else OFFLINE
    if isinstance(exc,subprocess.TimeoutExpired):
        return '응답 시간 초과 · 연결을 확인하세요.'
    return BAD


def finish_job(db, job):
    key = job['id']
    # Keep the user's selections for a fresh preview, never an executable authorization.
    with db:
        if job['state']=='일시 중지':
            approval = fetch(db,'approval',key)
            if approval:
                job['retryable'] = True
                db.execute("INSERT OR REPLACE INTO desk VALUES('retry',?,?)",(key,json.dumps(approval['options'])))
        job.update(finished=now(),speed=0)
        db.execute("UPDATE desk SET body=? WHERE kind='job' AND id=?",(json.dumps(job),key))
        db.execute("DELETE FROM desk WHERE kind IN ('approval','pause') AND id=?",(key,))


def run_job(db, key):
    with locked('job:'+key):
        job = fetch(db,'job',key)
        require(job and job['state']=='대기' and job['due']<=time.time(), BAD)
        approval = fetch(db,'approval',key)
        require(approval)
        o = approval['options']
        job.update(state='진행',started=now(),pausable=o['action'] in (*TRANSFERS,'backup'))
        save(db,'job',key,job)
        try:
            keys = [o['source'],o['target'] or o['source']]
            if o['action']=='share':
                checkpoint = fetch(db,'checkpoint',o['source'])
                if checkpoint:
                    keys.append(checkpoint['repo'])
            with locked(*keys):
                plan = compute(db,o)
                require(digest(plan)==approval['token'] and not plan.get('blocked'), CHANGED)
                require(not fetch(db,'pause',key),PAUSED)
                message = execute(db,plan,job)
                job.update(state='완료',done=job['size'],message=message)
        except (ValueError,OSError,KeyError,TypeError,IndexError,AttributeError,OverflowError,sqlite3.Error,subprocess.SubprocessError,http.client.HTTPException,ET.ParseError,configparser.Error) as error:
            job.update(state='일시 중지',message=error_message(error))
        finish_job(db,job)
        if job['state'] != '완료' and job['message']!=PAUSED:
            reason = job['message']
            title = '저장소 작업 중단 · 판본과 복구 상태 확인'
            if reason == SPACE:
                title = '저장소 여유 공간 부족'
            elif reason == OFFLINE:
                title = '저장소 연결 해제 또는 권한 철회'
            elif job['action'] in ('restore','backup'):
                title = '복원 검증 실패 · 정리 보류' if job['action']=='restore' else '암호화 백업 실패'
            event(key,title)
        elif job['state']=='완료' and job['action'] in ('restore','backup'):
            event(key,'복원 검증 완료' if job['action']=='restore' else '암호화 백업 완료',False)
        return dict(message=job['message'],group=job.get('group'))


def approve(db, body):
    o = options_for(body)
    token = body['token']
    require(body.get('approved') is True and re.fullmatch('[a-f0-9]{64}',token))
    due = int(body.get('due') or 0)
    sprint = body.get('sprint') or ''
    if due:
        require(o['action'] in ('backup','copy','scp','rsync','rclone') and o['purpose']!='model' and
                re.fullmatch('[a-zA-Z0-9_-]{1,64}',sprint) and due > time.time(), BAD)
    key = new_id()
    with locked('queue'):
        preview = fetch(db,'preview',token)
        require(preview and preview['options']==o and preview['expires']>=time.time() and not preview['blocked'], CHANGED)
        schedule = digest(sprint) if due else digest([o['source'],o['target'],o['action']])
        require(not any((job['schedule']==schedule and due and job['state'] in ('대기','진행','완료')) or
                        (job['state'] in ('대기','진행') and job['token']==token) for job in rows(db,'job')),
                '같은 예약 또는 실행이 이미 있습니다.')
        job = dict(id=key,token=token,schedule=schedule,action=o['action'],state='대기',due=due,
                   sprint=sprint,started=now(),message='',size=preview['size'],done=0,speed=0)
        with db:
            db.execute('DELETE FROM desk WHERE kind=? AND id=?',('preview',token))
            for kind,value in [('approval',dict(options=o,token=token)),('job',job)]:
                db.execute('INSERT INTO desk VALUES(?,?,?)',(kind,key,json.dumps(value)))
    if due or body.get('queued') is True:
        return dict(message='승인한 계획을 대기열에 등록했습니다.')
    return run_job(db,key)


def tick(db, blocks=None):
    for volume in rows(db,'volume'):
        if volume.get('share') and not volume.get('revoked'):
            try:
                with locked(volume['id']):
                    current = fetch(db,'volume',volume['id'])
                    if current.get('share') and not current.get('revoked'):
                        monitor_share(db,current)
            except DeskError as error:
                if str(error)!=LOCKED:
                    raise
    for job in reversed(rows(db,'job')):
        if job['state']=='진행':
            try:
                with locked('job:'+job['id']):
                    current = fetch(db,'job',job['id'])
                    if current['state']=='진행':
                        current.update(state='일시 중지',message='실행 중단 · 양쪽 판본을 다시 미리 보고 승인하세요.')
                        finish_job(db,current)
                        event(job['id'],'저장소 작업 중단 · 재승인 필요')
            except ValueError as error:
                if str(error)!=LOCKED:
                    raise
        if job['state']=='대기' and job['due']<=time.time():
            if job['due'] and job['sprint'].startswith('block_') and (blocks or {}).get(job['sprint'])!=job['due']:
                with locked('job:'+job['id']):
                    current=fetch(db,'job',job['id'])
                    if current['state']=='대기':
                        current.update(state='일시 중지',message='스프린트 예약 변경 또는 만료 · 새 예약을 승인하세요.')
                        finish_job(db,current)
                        event(job['id'],'스프린트 예약 변경 · 저장소 작업 중단')
                continue
            return run_job(db,job['id'])
    return {}


def dashboard(db):
    volumes = []
    for v in rows(db,'volume'):
        if v.get('revoked'):
            continue
        item = dict(v)
        if v.get('share'):
            observed = fetch(db,'sync',v['id'],{})
            item.update(detail=observed.get('message',v.get('detail','')),paused=observed.get('paused',v.get('paused',False)))
        checkpoint = fetch(db,'checkpoint',v['id'])
        if checkpoint:
            repo = fetch(db,'volume',checkpoint['repo'])
            if repo and not repo.get('revoked'):
                item.update(checkpoint=checkpoint['id'],verified=repo.get('tested')==checkpoint['id'])
        try:
            check(v)
            item['state'] = '연결됨'
            if v['kind']=='cloud':
                item['state'] = '마지막 조회 성공 · 원격 재확인 필요'
            else:
                item['free'] = shutil.disk_usage(v['path']).free
                item['canWrite'] = os.access(v['path'],os.W_OK | os.X_OK) and not os.statvfs(v['path']).f_flag & os.ST_RDONLY
        except (ValueError,OSError,configparser.Error,subprocess.SubprocessError) as exc:
            item.update(state=error_message(exc),free=-1,canWrite=False)
        volumes.append(item)
    return dict(volumes=volumes,jobs=rows(db,'job',100),
                tools=[name for name in ('rsync','scp','restic','sshfs','rclone','syncthing') if shutil.which(name,path=TOOLS)])


def dispatch(db, action, body):
    if action=='status':
        return dashboard(db)
    if action=='access':
        for path in body['paths']:
            assert_available(path,db)
        return {}
    if action=='register':
        return register(db,body)
    if action=='preview':
        o = options_for(body)
        plan = compute(db,o)
        token = digest(plan)
        with db:
            db.execute("DELETE FROM desk WHERE kind='preview' AND json_extract(body,'$.expires') < ?",(time.time(),))
        save(db,'preview',token,dict(options=o,expires=time.time()+1800,blocked=plan.get('blocked',False),size=plan['size']))
        if plan.get('blocked'):
            event(token,'저장소 경로 충돌 · 양본 보존 이름 선택 필요')
        return dict(token=token,message=plan['detail'],changes=plan['changes'],size=plan['size'],blocked=plan.get('blocked',False))
    if action=='approve':
        return approve(db,body)
    if action=='tick':
        return tick(db,body.get('blocks'))
    key = body['id']
    if action=='pause':
        with db:
            result = db.execute("""INSERT OR REPLACE INTO desk
                SELECT 'pause',id,'true' FROM desk WHERE kind='job' AND id=?
                AND json_extract(body,'$.state')='진행' AND json_extract(body,'$.pausable')""",(key,))
            require(result.rowcount==1,'중지할 수 있는 진행 작업이 없습니다.')
        return dict(message='중지를 요청했습니다. 진행 중인 검증이나 파일 반영 후 멈춥니다.')
    if action=='retry':
        job = fetch(db,'job',key)
        options = fetch(db,'retry',key)
        require(job and job['state']=='일시 중지' and options)
        form = dict(options,rate=str(options['rate'] or ''),keep=str(options['keep']),overwrite=False,
                    keyCopy=False,propagate=False,approved=False,queued=False,token='',sprint='',due=0)
        return dict(form=form,message='이전 선택을 불러왔습니다. 양쪽 판본과 변경 목록을 다시 검토하고 승인하세요.')
    if action=='cancel':
        with locked('job:'+key):
            job = fetch(db,'job',key)
            require(job and job['state']=='대기')
            job.update(state='취소')
            finish_job(db,job)
            return dict(message='예약 취소 완료')
    with locked(key):
        v = fetch(db,'volume',key)
        require(v and not v.get('revoked'))
        if action=='browse':
            check(v)
            names = file_names(v)
            return dict(changes=names,message=f'원본 파일 {len(names)}개 · 단일 파일 또는 전체 범위를 선택하세요.')
        if action in ('pause-sync','resume-sync'):
            if action=='resume-sync':
                checkpoint = fetch(db,'checkpoint',key)
                require(checkpoint and body.get('approved') is True,'복구 시점과 삭제 전파 재개 승인이 필요합니다.')
                with locked(checkpoint['repo']):
                    set_sync_paused(db,v,False,body.get('recovery'))
            else:
                set_sync_paused(db,v,True,None)
            remove(db,'sync',key)
            return dict(message='동기화 일시 중지 · 파일 유지' if v['paused'] else '동기화 재개 · 승인한 기기 연결 대기')
        if action=='conflicts':
            check(v)
            sync_folder(v)
            conflicts = file_names(v,conflicts=True)
            return dict(changes=conflicts,message=f'충돌 파일 {len(conflicts)}개 · 삭제 없이 비교합니다.')
        if action=='revoke':
            require(not v.get('share') and (v['kind']!='sshfs' or not Path(v['path']).is_mount()),'공유 또는 마운트를 먼저 해제하세요.')
            v.update(revoked=True,writable=False)
        elif action=='unshare':
            sync_folder(v)
            syncthing('config/folders/'+v['share'],method='DELETE')
            v['unshared'] = True
            remove(db,'sync',key)
            for key_name in ('share','direction','device','owner','paused','recovery'):
                v.pop(key_name,None)
        elif action=='unmount':
            require(v['kind']=='sshfs' and local_identity(Path(v['path']),'sshfs')[0]==v['identity'],CHANGED)
            command(['/sbin/umount',v['path']],MOUNT_ERROR)
            v.update(revoked=True)
        elif action=='write' and body.get('allow') is False:
            require(not v.get('share'))
            v['writable'] = False
        else:
            check(v)
            if action=='write':
                require(not v.get('share'),BAD)
                v['writable'] = body.get('allow') is True
                check(v,v['writable'])
            elif action=='recheck':
                if v['kind']=='cloud':
                    v['free'],v['detail'] = cloud_stat(v)
                elif v.get('share'):
                    return dict(message=monitor_share(db,v))
                else:
                    return dict(message='원본 ID·접근 확인 완료')
            elif action=='open':
                require(v['kind']!='cloud')
                command(['/usr/bin/open',v['path']])
                return dict(message='Finder에서 열었습니다.')
            elif action=='snapshots':
                return dict(changes=[s['time']+' · '+s['id'] for s in snapshots(v)],message='복원 시점을 선택하세요.')
            elif action=='files':
                _,nodes = snapshot_tree(v,body['snapshot'])
                return dict(changes=[n['name'] for n in nodes],message='전체 또는 특정 파일을 선택하세요.')
            else:
                raise ValueError(BAD)
        save(db,'volume',key,v)
        return dict(message='저장소 설정을 반영했습니다.')


def main():
    os.umask(0o077)
    try:
        require(len(sys.argv)==2)
        action = sys.argv[1]
        raw = sys.stdin.buffer.read(4*1024*1024+1)
        require(len(raw)<=4*1024*1024)
        body = json.loads(raw or b'{}')
        require(isinstance(body,dict))
        if action in ('access','tick') and not (ROOT/'desk.sqlite').exists():
            result = {}
        else:
            with contextlib.closing(db_open()) as db:
                result = dispatch(db,action,body)
        print(json.dumps(result,ensure_ascii=False))
    except (ValueError,OSError,KeyError,TypeError,IndexError,AttributeError,OverflowError,sqlite3.Error,subprocess.SubprocessError,
            http.client.HTTPException,ET.ParseError,configparser.Error,plistlib.InvalidFileException) as error:
        print(error_message(error),file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
