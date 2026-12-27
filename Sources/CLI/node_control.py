"""Operator-only server inventory, local measurements and offline recovery."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import node_gates
import node_inventory
import node_ledger as ledger
import node_restore
import operations_feed as feed
import service_snapshot
import signing


def observation(db, role, host):
    observed, data = feed.stored_snapshot(db,host)
    result = node_inventory.inventory(role,data)
    result['observed'] = observed if isinstance(observed,str) else ''
    if observed and not data:
        result['message'] = '저장한 관측이 손상됐습니다. 다시 조사하세요. ' + result['message']
    fault = feed.setting(db,'nodeFault.'+host)
    if fault and (not data or fault == observed):
        result['fresh'] = False
        result['message'] = '최근 조사 실패 · 저장된 결과입니다. 연결과 조회 권한을 확인하세요. ' + result['message']
    report = data.get('heartbeat') if data else None
    result['heartbeat'] = None
    if service_snapshot.valid_report(report):
        result['heartbeat'] = {k:report[k] for k in ('observed','status','freeBytes','pressure','load','uptime')}
    return result


def probe(db,host):
    try:
        with db:
            feed.read_snapshot(db,host)
            feed.put(db,'nodeFault.'+host,'')
    except (OSError,ValueError,sqlite3.Error,subprocess.SubprocessError):
        with db:
            observed,_ = feed.stored_snapshot(db,host)
            feed.put(db,'nodeFault.'+host,observed or '-')
        raise ValueError('기기 조사 실패 · 기존 관측을 유지합니다. 연결과 조회 권한을 확인하세요.')


def dispatch(db,action,r):
    if not isinstance(r,dict):
        raise ValueError('요청 형식을 확인하세요.')
    if action not in ('show','receipt','gate-show','gate-stop','revoke','dr-compare') and any(
            key in os.environ for key in ('SSH_CLIENT','SSH_CONNECTION','SSH_TTY')):
        raise ValueError('SSH 세션에서는 승인·실행할 수 없습니다. 현장 Mac에서 확인하세요.')
    if action in ('dr-plan','dr-apply','dr-compare'):
        out = node_restore.dispatch(action,r)
        if action == 'dr-apply' and r.get('kind') == 'restore' and out.get('verified') is True:
            with db:
                db.execute('''INSERT INTO node_restores VALUES(?,?,?) ON CONFLICT(backupID) DO UPDATE
                    SET verifiedAt=excluded.verifiedAt, rehearsal=excluded.rehearsal
                    WHERE excluded.rehearsal<=node_restores.rehearsal''',
                    (out['backupID'],out['verifiedAt'],int(out['rehearsal'])))
        return out
    role, origin = r.get('role'), r.get('origin')
    if role not in ('home','brain') or origin not in ('local','remote'):
        raise ValueError('기기와 대조할 역할을 선택하세요.')
    host = role if origin == 'remote' else 'local'
    def current():
        return observation(db,role,host)
    if action in ('show','probe'):
        if action == 'probe':
            if r.get('confirmed') is not True:
                raise ValueError('조사할 기기를 확인하세요.')
            probe(db,host)
        result = current()
        result['receipts'] = []
        result['pilot'] = ledger.PILOTS[role]
        if origin == 'local':
            result['authority'] = ledger.authority(db,role,result)
            result['receipts'] = ledger.history(db,role)
            pending = ledger.active(db)
            if pending:
                result['pendingRole'] = ledger.receipt(db,pending[0])['role']
        return result
    if action.startswith('gate-'):
        if not any(item['id']==r.get('serviceID') for item in node_inventory.catalog(role)):
            raise ValueError('대장에 등록된 항목을 선택하세요.')
        return node_gates.dispatch(db,action,r,current)
    if origin != 'local':
        raise ValueError('원격은 조사 전용입니다. 실행권은 대상 Mac에서 직접 관리하세요.')
    if action in ('allow','revoke'):
        ledger.permission(db,role,r,current() if action=='allow' else None,action=='allow')
        return dict(message='이 Mac에서 8시간 동안 개별 승인할 수 있습니다.' if action=='allow' else '이 Mac의 신규 점검 권한을 철회했습니다. 진행 중인 요청은 영수증을 확인하세요.')
    if action == 'plan':
        return ledger.plan(db,role,r.get('serviceID'),current)
    if action == 'apply':
        return ledger.apply(db,role,r,current)
    if action == 'receipt' and isinstance(r.get('operationID'),str):
        return ledger.reconcile(db,role,r['operationID'])
    raise ValueError('지원하는 노드 동작을 선택하세요.')


def main():
    if len(sys.argv)!=2 or os.getuid()!=os.geteuid() or os.geteuid()==0:
        sys.exit('소유자 계정에서 maru node <동작>으로 실행하세요.')
    os.umask(0o077)
    raw = sys.stdin.buffer.read(65537)
    if len(raw)>65536:
        raise ValueError('요청이 너무 큽니다.')
    with signing.node_access(feed.ROOT.parent):
        db = feed.database()
        try:
            ledger.schema(db)
            result = dispatch(db,sys.argv[1],json.loads(raw))
            db.commit()
            print(json.dumps(result,ensure_ascii=False,allow_nan=False))
        finally:
            db.close()


if __name__ == '__main__':
    try:
        main()
    except ValueError as error:
        sys.exit(str(error) if str(error) and not str(error)[0].isascii() else '입력 형식 또는 관측 자료를 확인하세요.')
    except (OSError,sqlite3.Error,subprocess.SubprocessError,TypeError,KeyError,RecursionError,OverflowError):
        sys.exit('기기 원장이나 자료를 읽지 못했습니다. 실행 요청은 다시 보내지 말고 원래 영수증을 확인하세요.')
