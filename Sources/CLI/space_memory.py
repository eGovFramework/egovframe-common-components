"""Opt-in project checkpoints. Store no assistant transcript or file contents."""
from contextlib import contextmanager
import hashlib
import os
from pathlib import Path
import re
import secrets
import stat
import time
import unicodedata

import next_task
import relay
import session_permissions as permissions
import workbench as w

_PRIVATE = re.compile(r'-----BEGIN|://|\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA|ASIA|eyJ)|password|passwd|passphrase|bearer|authorization|cookie|secret|credential|private[ _-]?key|api[ _-]?key|비밀|암호|인증키|비밀번호|토큰\s*[:：=＝]|[a-z0-9_+-]{32,}',re.I)


def _safe(text):
    if not isinstance(text,str) or not 0<len(text)<=4000 or not text.isprintable():
        return False
    normalized = unicodedata.normalize('NFC',text)
    return not _PRIVATE.search(normalized) and (normalized==text or not _PRIVATE.search(text))


def _filter_legacy(data):
    # Older checkpoints may contain decomposed secrets, including learned offers.
    for agent,item in list(data['items'].items()):
        if not _safe(item['text']):
            del data['items'][agent]
        elif 'choices' in item:
            item['choices'] = [choice for choice in item['choices'] if _safe(choice)]
    data['history'] = {key:text for key,text in data['history'].items() if _safe(text)}


def _location(path):
    root = Path(path)
    info = root.stat()
    w.require(root.is_absolute() and root.resolve()==root and root.is_dir(),'프로젝트 경로 확인 필요')
    key = hashlib.sha256(os.fsencode(root)).hexdigest()
    return w.STATE.parent/'space-memory'/(key+'.json'), [info.st_dev,info.st_ino]


def _revision(file):
    try:
        info = file.lstat()
    except FileNotFoundError:
        return None
    w.require(stat.S_ISREG(info.st_mode) and info.st_uid==os.getuid() and info.st_nlink==1
              and info.st_mode & stat.S_IWUSR,'작업 기억 파일과 권한을 확인하세요.')
    return info.st_dev,info.st_ino,info.st_ctime_ns


@contextmanager
def _record(path,enable=False,check=None):
    file,identity = _location(path)
    directory = file.parent
    if not enable and not directory.exists():
        if check:
            check(_view(None))
        yield None
        return
    w.require(directory.resolve()==directory,'작업 기억 경로를 확인하세요.')
    if enable:
        directory.mkdir(mode=0o700,parents=True,exist_ok=True)
    info = directory.stat()
    w.require(info.st_uid==os.getuid() and not stat.S_IMODE(info.st_mode)&0o077,'작업 기억 권한을 확인하세요.')
    with relay.lock(directory/'update.lock',True):
        revision = _revision(file)
        data = before = None
        if revision is not None:
            data = relay.read(file)
            if data['identity']!=identity:
                data = None
            else:
                # Commit redaction with the operation, never before its approval.
                before = repr(data)
                _filter_legacy(data)
        if check:
            check(_view(data))
        if enable and data is None:
            data = dict(identity=identity,history={},items={})
        if data is None:
            yield None
            return
        yield data
        if repr(data)==before:
            return
        w.require(_location(path)==(file,identity) and directory.resolve()==directory
                  and os.path.samestat(directory.stat(),info) and _revision(file)==revision,
                  '프로젝트나 작업 기억이 변경됐습니다. 다시 확인하세요.')
        if not data:
            file.unlink()
        else:
            relay.store(file,data)


def _view(data):
    items = (data or {}).get('items',{}).values()
    if items and not permissions.predictions_enabled():
        items = (item for item in items if item['state']=='pending')
    return dict(enabled=data is not None,items=sorted(items,key=lambda v:-v['at']))


def status(path, action='status', *, check=None):
    w.require(action in ('status','enable','disable'),'작업 기억 설정 확인 필요')
    with _record(path,action=='enable',check) as data:
        if action=='disable' and data is not None:
            data.clear()
            return _view(None)
        return _view(data)


def begin(path,agent,text,*,learn=True):
    with _record(path) as data:
        if data is None:
            return None
        items = data['items']
        if not _safe(text):
            items.pop(agent,None)
            return None
        # This agent's own offer describes the context best, then the newest one.
        source = learn and next((v for v in sorted(items.values(),key=lambda v:(v['agent']!=agent,-v['at']))
                       if v['state']=='next' and (v['text']==text or text in v.get('choices',()))),None)
        if source and permissions.predictions_enabled():
            # Learn only a recommendation the user actually submitted, never a model's own output alone.
            data['history'][source['topic']] = text
        token = secrets.token_hex(12)
        items[agent] = dict(id=token,agent=agent,text=text,state='pending',at=time.time())
        if len(items)>12:
            del items[min(items,key=lambda key:items[key]['at'])]
        return token


def _topic(reply):
    return next((key for key,_ in next_task._STEPS if re.search(key,reply,re.I)),'.')


def complete(path,agent,token,result):
    if token is None or result['state']=='blocked':
        return
    with _record(path) as data:
        item = data and data['items'].get(agent)
        if not item or item['id']!=token:
            return
        choice = None
        if permissions.predictions_enabled():
            topic = _topic(result['text'])
            choice = data['history'].get(topic)
            if not choice or choice==item['text']:
                choice = next_task.templates(item['text'],result['text'],'')[0]
        # The request is finished: without a storable recommendation nothing is left to resume.
        if _safe(choice):
            item.update(state='next',topic=topic,text=choice,at=time.time())
        else:
            del data['items'][agent]


def predict(path,agent,previous,reply,draft):
    if not permissions.predictions_enabled():
        return []
    topic = _topic(reply)
    with _record(path) as data:
        learned = data and data['history'].get(topic)
        item = data and data['items'].get(agent)
        version = item and item['id']
    choices = next_task.suggest(previous,reply,draft)
    if not permissions.predictions_enabled():
        return []
    if learned and learned.startswith(draft) and learned not in (previous,draft):
        choices = next_task.top([learned,*choices])
    offered = [choice for choice in choices if _safe(choice)]
    if version and offered:
        with _record(path) as data:
            item = data and data['items'].get(agent)
            if item and item['id']==version and item['state']=='next' and item['topic']==topic:
                if draft:
                    # Prefix completions can be sent too; the restorable first item stays.
                    item['choices'] = list(dict.fromkeys([*offered,*item.get('choices',())]))[:8]
                else:
                    item.update(text=offered[0],choices=offered)
    return choices
