"""Ephemeral on-device completions; no network, history files or agent turns."""
import json
from pathlib import Path
import re
import subprocess
import threading

_HELPER = Path(__file__).resolve().parent.parent/'Helpers'/'MaruNextTask'
_BUSY = threading.BoundedSemaphore(1)
_STEPS = (
    (r'실패|오류|에러|exception|failed|traceback|error', '실패 원인과 재현 절차를 정리해줘'),
    (r'성능|지연|최적화|벤치마크|latency', '변경 전후의 성능과 병목을 비교해줘'),
    (r'화면|디자인|레이아웃|모바일|UI', '작은 화면과 접근성 측면에서 개선점을 찾아줘'),
    (r'통과|성공|passed|완료', '남은 위험과 검증하지 못한 항목을 확인해줘'),
    (r'원인|분석|계획|제안', '수정 범위와 검증 방법을 구체적으로 알려줘'),
    (r'수정|구현|변경|추가', '변경된 동작의 회귀 테스트 항목을 정리해줘'),
    (r'테스트|검증', '테스트에서 누락된 경계 조건을 확인해줘'),
    (r'비교|차이', '각 방법의 장단점과 권장안을 알려줘'),
    (r'.', '다음에 확인할 작업을 우선순위대로 정리해줘'),
)


def suggest(previous, reply, draft):
    """Up to four next requests: at most one from the device model, then local phrases."""
    if not all(isinstance(s, str) for s in (previous, reply, draft)):
        raise ValueError('추천 입력 형식을 확인하세요.')
    if not previous.strip() or not reply.strip() or len(draft)>200 or draft.lstrip().startswith(('/', '@', '!')):
        return []
    previous, reply = previous[-1200:], reply[-1200:]
    model = _model(previous,reply,draft)
    return top(([model] if model else [])+templates(previous,reply,draft))


def top(choices):
    """First four distinct sentences; trailing punctuation does not make a new one."""
    found = {}
    for text in choices:
        found.setdefault(text.rstrip('.!?？'),text)
    return list(found.values())[:4]


def _model(previous,reply,draft):
    if _HELPER.is_file() and _BUSY.acquire(blocking=False):
        try:
            data = json.dumps(dict(previous=previous,reply=reply,draft=draft),ensure_ascii=False)
            result = subprocess.run([_HELPER],input=data,text=True,stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL,timeout=4,check=True)
            text = result.stdout.strip()
            if (text.startswith(draft) and len(draft)<len(text)<=120 and text not in previous and text not in reply
                    and re.search(r'(줘|줘요|주세요|해봐|할까|[?？])(?:[.!])?$',text)
                    and text.isprintable() and re.match(r'[가-힣a-zA-Z0-9]',text)
                    and not re.search(r'[/`<>]|승인|삭제|배포|푸시|비밀번호|토큰|[a-zA-Z0-9_-]{24,}',text)):
                return text
        except (OSError,subprocess.SubprocessError):
            pass
        finally:
            _BUSY.release()
    return None


def templates(previous,reply,draft):
    """Local phrases: specific matches for the reply, then the request, then the general one."""
    usable = [(pattern,text) for pattern,text in _STEPS if text.startswith(draft) and text not in (draft,previous.strip())]
    ranked = [text for context in (reply,previous) for pattern,text in usable
              if pattern!='.' and re.search(pattern,context,re.I)]
    ranked += [text for pattern,text in usable if pattern=='.']
    # A typed prefix that fits no context still completes to one phrase.
    return top(ranked) or [text for _,text in usable[:1]]
