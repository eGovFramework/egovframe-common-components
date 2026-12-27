"""Per-Mac assessment scope, independent of installation and network policy."""
import json
import time

import ops
import ops_evidence
import runtime
import runtime_checks
from workbench import require

ROOT=ops.STATE/'environment'
PERIOD=30*86400
CONDITIONS={'was':'웹 서비스 실행','database':'데이터베이스 사용'}
MANUAL={'monitor':'모니터링 화면에서 대상의 최신 상태를 확인했습니다.',
        'notify':'시험 알림이 지정한 채널에 도착했습니다.',
        'logs':'시험 로그가 수집되고 저장소에서 검색되는 것을 확인했습니다.',
        'cert':'사용 중인 인증서의 적용과 갱신 절차를 확인했습니다.',
        'backup':'백업에서 파일을 복구해 확인했습니다.',
        'security':'보안 검사와 보호 설정을 확인했습니다.',
        'database':'외부 데이터베이스 연결을 확인했습니다.',
        'was':'외부 WAS에서 웹 서비스 응답을 확인했습니다.'}


def groups(profile):
    if profile=='si':
        return runtime_checks.PRODUCTS
    require(profile=='public','환경 선택을 확인하세요.')
    return {'monitor':(), 'notify':(), **ops_evidence.GROUPS}


def defaults(profile):
    return {key:('skip' if key=='database' else 'auto') for key in groups(profile)}


def validate(profile,choices):
    options=groups(profile)
    require(isinstance(choices,dict) and choices.keys()==options.keys(),'점검 범위를 확인하세요.')
    for key,value in choices.items():
        require(value=='auto' or value in options[key] or (value=='skip' and key in CONDITIONS)
                or (value=='external' and key in MANUAL),'지원하지 않는 점검 제품입니다.')


def load(profile):
    path=ROOT/(profile+'.json')
    require(ROOT.resolve()==ROOT and not path.is_symlink(),'점검 설정 경로를 확인하세요.')
    if not path.exists():
        return defaults(profile),{}
    data=json.loads(runtime.read(path))
    validate(profile,data['choices'])
    dates=data['confirmed']
    require(isinstance(dates,dict) and all(type(v) is int and k in MANUAL and data['choices'].get(k)=='external'
                                         for k,v in dates.items()),'수동 확인 기록 오류')
    return data['choices'],dates


def save(profile,body):
    choices=body['choices']
    validate(profile,choices)
    old,dates=load(profile)
    renew=body['confirm']
    require(isinstance(renew,list) and all(choices.get(k)=='external' for k in renew),'사용자 확인 항목 오류')
    now=int(time.time())
    updated={}
    for key,value in choices.items():
        if value=='external':
            if key in renew:
                updated[key]=now
            else:
                require(old[key]=='external' and 0<=dates.get(key,-1)<=now,'기능을 실제로 확인한 뒤 체크하세요.')
                updated[key]=dates[key]
    runtime.write(ROOT/(profile+'.json'),json.dumps(dict(choices=choices,confirmed=updated),sort_keys=True))


def settings(profile,labels,choices,display_dates):
    names={'tomcat':'Tomcat','jetty':'Jetty','embedded':'내장 WAS',**{p:v[0] for p,v in runtime_checks.SERVERS.items()},
           **{p:v[0].split(' · ')[0] for p,v in ops_evidence.PRODUCTS.items()}}
    result=[]
    for key,products in groups(profile).items():
        auto='구성한 장비 점검' if key in ('monitor','notify') else '자동 감지'
        if key in ('logs','cert'):
            auto='구성한 장비 점검 · 미설정 시 로컬 자동 감지'
        options={'auto':auto,**{p:names[p] for p in products}}
        if key in MANUAL:
            options['external']='직접 확인 · 외부 포함'
        if key in CONDITIONS:
            options['skip']='해당 없음'
        result.append(dict(id=key,label=labels[key],condition=CONDITIONS.get(key),options=[dict(id=k,label=v) for k,v in options.items()],
                           value=choices[key],confirmation=MANUAL.get(key),date=display_dates.get(key)))
    return result


def assess(profile,ids,labels,active):
    import egov_checks
    import ops_config
    choices,dates=load(profile)
    products={k:v for k,v in choices.items() if v not in ('skip','external','auto')}
    local=[key for key in ids if choices.get(key) not in ('skip','external')]
    other=[k for k in local if k not in ops_evidence.GROUPS and k not in ops_config.GROUPS]
    checks=egov_checks.inspect(other,active,choices=products) if other else {}
    revision=[choices,dates]
    if profile=='public':
        for key in ops_config.GROUPS:
            if key not in local or choices[key]!='auto':
                continue
            state,detail,selected=ops_config.summary(key)
            revision.append(selected)
            if state=='unconfigured' and key in ops_evidence.GROUPS:
                continue
            if state=='ready':
                state='unknown'
                detail+='\n패키지 준비됨 · 별도 확인 필요: '+ops_config.VERIFY[key]
            checks[key]=state,detail
        evidence=[key for key in local if key in ops_evidence.GROUPS and key not in checks]
        if evidence:
            checks.update(ops_evidence.inspect(evidence,products))
    # Keep the original timestamps in the revision, but never format future or invalid dates.
    now=int(time.time())
    display_dates={key:time.strftime('%Y-%m-%d',time.localtime(stamp))
                   for key,stamp in dates.items() if 0<=stamp<=now}
    for key,value in choices.items():
        if key not in ids:
            continue
        if value=='skip':
            checks[key]='unconfigured',CONDITIONS[key]+' 안 함 · 필수 집계 제외'
        elif value=='external':
            if key not in display_dates:
                checks[key]='unknown','확인 날짜 오류 · 다시 확인 필요 · 자동 검증 아님'
            elif now-dates[key]>=PERIOD:
                checks[key]='unknown','30일 경과 · 다시 확인 필요 · 자동 검증 아님'
            else:
                checks[key]='ready','사용자 확인 · '+display_dates[key]+' · 자동 검증 아님'
    return checks,settings(profile,labels,choices,display_dates),revision,{k for k,v in choices.items() if v=='skip'}
