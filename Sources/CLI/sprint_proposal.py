"""One explicitly selected model, no tools, sessions, history or fallback."""
import json
import signal
import subprocess
from http.client import HTTPException
import sys
from pathlib import Path
from urllib.parse import urlsplit

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import lab_inference as lab
import local_ai as ai
import ops
import network
import portfolio
from workbench import require


def models():
    # Registered servers do not need OMP installed. In particular, never send
    # local-only evidence through an agent with configurable provider routing.
    choices, message = lab.catalog()
    result = []
    for name, item in ai.catalog()[1]['providers'].items():
        if not ai.owned(name, item):
            continue
        base = item['baseUrl']
        local = urlsplit(base).hostname == ai.LOOP and urlsplit(base).port != 18765
        for model in item['models']:
            selector = name + '/' + model['id']
            result.append(dict(id=selector, label=model['id'] + ' · ' + base,
                               location='이 Mac' if local else '원격 추론 서버',
                               approval=ops.digest([selector, item])))
    for choice in choices:
        if not choice['id'].startswith('maru-'):
            result.append(dict(choice, location='외부 구독 모델', approval=lab.target(choice['id'])))
    return dict(models=result, message='' if result else message)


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
                    response_format=proposal_format(has_plan, has_task), temperature=0)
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
    require(request['confirmed'] is True and prompt.startswith('스프린트 개선안') and len(prompt.encode()) <= 32768, '요청 확인 필요')
    target = request['target']
    selector = target['id']
    provider, model = selector.split('/', 1)
    if project:
        folder = Path(project).resolve(strict=True)
        require(folder.is_dir() and str(folder) == project, '프로젝트 경로 확인 필요')
        require(folder.parent == portfolio.project_root()/'personal' and portfolio.personal_project(folder), '개인 프로젝트만 지원합니다.')
    if target['location'] != '이 Mac':
        require(network.read_profile()[0] == 'personal', '개발환경에서만 외부 모델을 사용할 수 있습니다.')
    if provider.startswith('maru-'):
        item = ai.catalog()[1]['providers'][provider]
        require(ai.owned(provider, item) and model in [m['id'] for m in item['models']] and
                target['approval'] == ops.digest([selector, item]), '모델 설정 변경')
        base = item['baseUrl']
        local = urlsplit(base).hostname == ai.LOOP and urlsplit(base).port != 18765
        require(target['location'] == ('이 Mac' if local else '원격 추론 서버') and
                (local or (project and request['localOnly'] is False)), '전송 범위 확인 필요')
        answer = complete(base, model, item['apiKey'] != 'maru-local', prompt,
                          has_plan=request.get('hasPlan') is True, has_task=local and request.get('hasTask') is True)
    else:
        require(project and request['localOnly'] is False and target in models()['models'], '모델 또는 권한 변경')
        answer = lab.Model(selector, target['approval']).ask(prompt)[0]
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
        result = models() if request == {'catalog': True} else generate(request)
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
