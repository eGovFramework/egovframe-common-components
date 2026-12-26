"""One explicitly selected model, no tools, sessions, history or fallback."""
import json
import os
import signal
import subprocess
from http.client import HTTPException
import sys
from pathlib import Path
from urllib.parse import urlsplit

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import lab_inference as lab
import model_access
import local_ai as ai
import ops
import network
import portfolio
from workbench import require


def knowledge_scope(project):
    import session_permissions
    if not project:
        return '', False
    folder = Path(project).resolve(strict=True)
    require(str(folder) == project and folder.parent == portfolio.project_root()/'personal'
            and portfolio.personal_project(folder), '개인 프로젝트만 지원합니다.')
    mode = session_permissions.effective(folder)
    info = folder.stat()
    return ops.digest([project, info.st_dev, info.st_ino, mode]), mode != 'read' and network.read_profile()[0] == 'personal'


def external_allowed(selector, config):
    import relay_usage
    provider = selector.partition('/')[0]
    # An OMP registration can override even a familiar built-in provider name.
    return (relay_usage.provider_id(selector) in set(relay_usage.PROVIDERS) - {'local'}
            and provider not in config['providers']
            and not any(value and key.endswith(('_BASE_URL', '_API_BASE', '_ENDPOINT'))
                        for key, value in os.environ.items()))


def models(knowledge_project=None, *, expert=False, manage=False):
    # Registered servers do not need OMP installed. In particular, never send
    # local-only evidence through an agent with configurable provider routing.
    scope, external = knowledge_scope(knowledge_project) if knowledge_project is not None else (None, True)
    if manage:
        choices, message = lab.catalog(include_public=True)
    else:
        choices, message = lab.catalog() if external else ([], '')
    result = []
    config = ai.catalog()[1]
    for name, item in config['providers'].items():
        if not ai.owned(name, item):
            continue
        base = item['baseUrl']
        local = urlsplit(base).hostname == ai.LOOP and urlsplit(base).port != 18765
        if not local and not external:
            continue
        for model in item['models']:
            selector = name + '/' + model['id']
            if not manage and model_access.restricted(selector, model.get('name', '')):
                continue
            result.append(dict(id=selector, label=model['id'] + ' · ' + base,
                               location='이 Mac' if local else '원격 추론 서버',
                               approval=ops.digest([selector, item])))
            if manage and model_access.restricted(selector, model.get('name', '')):
                result[-1]['publicOnly'] = True
    for choice in choices:
        if not choice['id'].startswith('maru-') and (scope is None or external_allowed(choice['id'], config)):
            location = '외부 API · 요청별 과금 가능' if choice['id'].startswith(('meta/', 'nvidia/')) else '외부 구독 모델'
            result.append(dict(choice, location=location, approval=lab.target(choice['id'])))
    if manage:
        return dict(models=result, message=message)
    area = 'sprint' if scope is None else ('expert' if expert else 'knowledge')
    try:
        rules = model_access.load()
    except (OSError, ValueError, RecursionError):
        return dict(models=[], message='모델 접근 정책을 확인하세요.')
    result = [row for row in result if model_access.valid(row['id']) and area in model_access.effective(rules, row['id'])['areas']]
    for row in result:
        row['approval'] = ops.digest([area, scope, rules.get(row['id']), row['approval']])
    if scope is not None and not external:
        message = '개인 수신함·읽기 전용 세션·제한 환경에서는 이 Mac의 모델만 사용할 수 있습니다.'
    return dict(models=result, message=message)


def proposal_format(has_plan, has_task):
    # Constrain generation, not just parsing. The app still checks citations,
    # dependency cycles, exact source revisions and user approval independently.
    kinds = ['create'] + (['plan'] if has_plan else []) + (['link', 'criteria'] if has_task else [])
    fields = dict(id={'type': 'integer'}, kind={'type': 'string', 'enum': kinds},
                  target={'type': 'integer'} if has_plan or has_task else {'type': 'integer', 'enum': [0]},
                  before={'type': 'string'} if has_plan or has_task else {'type': 'string', 'enum': ['']},
                  after={'type': 'string'}, criteria={'type': 'string'},
                  citations={'type': 'array', 'items': {'type': 'integer'}}, reason={'type': 'string'},
                  effect={'type': 'string'}, risk={'type': 'string'}, question={'type': 'string'},
                  dependencies={'type': 'array', 'items': {'type': 'integer'}})
    patch = dict(type='object', properties=fields, required=list(fields), additionalProperties=False)
    changes = dict(type='array', items=patch, minItems=1, maxItems=16)
    schema = dict(type='object', properties=dict(changes=changes), required=['changes'], additionalProperties=False)
    return dict(type='json_schema', json_schema=dict(name='sprint_proposal', strict=True, schema=schema))


EXPLANATION_PREFIX = '전문가시스템 · 판정 설명\n'
QUESTION_PREFIX = '지식관리시스템 · 선택 근거로 질문\n'


def response_format(prompt, has_plan, has_task):
    if prompt.startswith(QUESTION_PREFIX):
        name, fields = 'knowledge_answer', dict(answer={'type': 'string'})
    elif prompt.startswith(EXPLANATION_PREFIX):
        name, fields = 'expert_explanation', dict(explanation={'type': 'string', 'minLength': 1})
    else:
        return proposal_format(has_plan, has_task)
    fields['citations'] = {'type': 'array', 'items': {'type': 'integer', 'minimum': 1}}
    schema = dict(type='object', properties=fields, required=list(fields), additionalProperties=False)
    return dict(type='json_schema', json_schema=dict(name=name, strict=True, schema=schema))


def complete(base, model, auth, prompt, *, has_plan=False, has_task=False):
    # local_ai.completion returns only text. A patch also requires proof of
    # model identity and a normal stop, so check the original response here.
    ai.allowed(base)
    headers = {'Content-Type': 'application/json'}
    if auth:
        headers['Authorization'] = 'Bearer ' + ai.key(base)
    url = urlsplit(base)
    client = (ai.HTTPSConnection if url.scheme == 'https' else ai.HTTPConnection)(url.hostname, url.port, timeout=90)
    try:
        body = dict(model=model, messages=[dict(role='user', content=prompt)], stream=False, max_tokens=4096,
                    response_format=response_format(prompt, has_plan, has_task), temperature=0)
        client.request('POST', '/v1/chat/completions', json.dumps(body).encode(), headers)
        response = client.getresponse()
        ai.check_loading(response)
        require(response.status == 200, 'HTTP 오류')
        raw = response.read(1048577)
        require(len(raw) <= 1048576, '응답 크기 초과')
        data = json.loads(raw)
        choice, = data['choices']
        message = choice['message']
        require(data['model'] == model and choice['finish_reason'] == 'stop' and
                not message.get('tool_calls') and not message.get('function_call') and
                not message.get('refusal'), '응답 중단')
        # Never concatenate reasoning, tool output or multiple candidate answers.
        content = message['content']
        if isinstance(content, list):
            part, = content
            require(part['type'] == 'text', '텍스트 응답 필요')
            content = part['text']
        require(isinstance(content, str) and content.strip(), '텍스트 응답 필요')
        return content
    finally:
        client.close()


def generate(request):
    prompt, project = request['prompt'], request['project']
    knowledge = request.get('knowledge') is True
    prefixes = (QUESTION_PREFIX, EXPLANATION_PREFIX) if knowledge else ('스프린트 개선안',)
    require(request.get('confirmed') is True and prompt.startswith(prefixes)
            and len(prompt.encode()) <= 32768, '요청 확인 필요')
    target = request['target']
    selector = target['id']
    provider, model = selector.split('/', 1)
    area = 'sprint' if not knowledge else ('expert' if prompt.startswith(EXPLANATION_PREFIX) else 'knowledge')

    def check_access():
        try:
            rules = model_access.load()
        except (OSError, ValueError, RecursionError):
            raise ai.ModelUnavailable('모델 접근 정책을 확인하세요.') from None
        if not model_access.valid(selector) or area not in model_access.effective(rules, selector)['areas']:
            raise ai.ModelUnavailable('이 모델의 접근이 제한되었습니다. 모델 접근에서 허용 영역을 확인하세요.')
        return rules.get(selector)

    policy = check_access()
    scope = None

    def verify_approval(identity):
        require(target.get('approval') == ops.digest([area, scope, policy, identity]) and check_access() == policy,
                '모델 또는 권한 변경 · 대상과 전송 범위를 다시 승인하세요.')
        if knowledge:
            require(knowledge_scope(project) == (scope, external), '전송 범위가 바뀌었습니다.')
    if knowledge:
        scope, external = knowledge_scope(project)
        require(target['location'] == '이 Mac' or external, '외부 모델 전송 권한 없음')
    elif project:
        folder = Path(project).resolve(strict=True)
        require(folder.is_dir() and str(folder) == project, '프로젝트 경로 확인 필요')
        require(folder.parent == portfolio.project_root()/'personal' and portfolio.personal_project(folder), '개인 프로젝트만 지원합니다.')
    if target['location'] != '이 Mac':
        require(network.read_profile()[0] == 'personal', '개발환경에서만 외부 모델을 사용할 수 있습니다.')
    if provider.startswith('maru-'):
        item = ai.catalog()[1]['providers'][provider]
        approval = ops.digest([selector, item])
        require(ai.owned(provider, item) and any(m['id'] == model and not model_access.restricted(selector, m.get('name', ''))
                                                 for m in item['models']) and
                target.get('approval'), '모델 설정 변경')
        base = item['baseUrl']
        local = urlsplit(base).hostname == ai.LOOP and urlsplit(base).port != 18765
        require(target['location'] == ('이 Mac' if local else '원격 추론 서버') and
                (local or (project and request['localOnly'] is False)), '전송 범위 확인 필요')
        verify_approval(approval)
        answer = complete(base, model, item['apiKey'] != 'maru-local', prompt,
                          has_plan=request.get('hasPlan') is True, has_task=local and request.get('hasTask') is True)
    else:
        location = '외부 API · 요청별 과금 가능' if provider in ('meta', 'nvidia') else '외부 구독 모델'
        require(project and request['localOnly'] is False and target['location'] == location, '모델 또는 권한 변경')
        if knowledge:
            require(external and external_allowed(selector, ai.catalog()[1]), '외부 모델 설정 변경')
            if provider in ('meta', 'nvidia'):
                available, _ = lab.catalog()
                if not any(row['id'] == selector for row in available):
                    raise ai.ModelUnavailable('현재 사용할 수 없는 API 모델입니다. 목록을 갱신하세요.')
            ai.require_online()
        else:
            require(target in models()['models'], '모델 또는 권한 변경')
        approval = lab.target(selector)
        verify_approval(approval)
        answer = lab.Model(selector, approval).ask(prompt)[0]
    require(isinstance(answer, str) and len(answer.encode()) <= 65536, '응답 크기 초과')
    return dict(answer=answer)


def cancel(_signal, _frame):
    raise KeyboardInterrupt


def main():
    signal.signal(signal.SIGTERM, cancel)
    signal.signal(signal.SIGALRM, cancel)
    signal.alarm(130)
    try:
        request = json.loads(sys.stdin.buffer.read(131073))
        if 'access' in request:
            import public_tasks
            result = public_tasks.handle(request, lambda: models(manage=True))
        elif request == {'catalog': True}:
            result = models()
        elif request.get('knowledge') is True and request.get('catalog') is True:
            result = models(request['project'], expert=request.get('expert') is True)
        else:
            result = generate(request)
    except ai.ModelUnavailable as error:
        result = dict(message=str(error))
    except KeyboardInterrupt:
        result = dict(message='요청이 취소됐거나 시간이 초과됐습니다. 자동 재시도하지 않습니다.')
    except (ValueError, TypeError, AttributeError, KeyError, IndexError, RecursionError, OSError, HTTPException, subprocess.SubprocessError):
        # Provider errors can contain the prompt or credentials.
        result = dict(message='모델 연결·처리 위치·권한 또는 응답을 확인하세요. 다른 모델로 재시도하지 않았습니다.')
    print(json.dumps(result, ensure_ascii=False))


if __name__ == '__main__':
    main()
