"""Independent, local-only benchmark chats. No discovery, redirects or retries."""
from contextlib import contextmanager
from http.client import HTTPConnection, HTTPException
import json
import math
from pathlib import Path
import socket
import subprocess
from time import perf_counter
from urllib.parse import urlsplit

import local_ai as ai
from workbench import require

APPLE = "Apple Foundation Models · SystemLanguageModel.default"
BRAIN = "brain-uncensored"
HELPER = Path(__file__).resolve().parent.parent / "Helpers/MaruLabApple"
LIMIT = 1048576
TIMEOUT = 60
_POLICY_ERRORS = (OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError, subprocess.SubprocessError)


def _destination(device):
    if device == "apple":
        return None, ai.ops.digest(APPLE)
    require(device == "brain", "측정할 기기를 선택하세요.")
    try:
        profile = ai.splash_auth.profile()
        if profile:
            base = ai.address(ai.splash_auth.base_of(profile))
            return base, ai.ops.digest([BRAIN, base, profile["node"], profile["host"]])
    except _POLICY_ERRORS:
        raise ValueError("등록한 Brain 연결 설정과 권한을 확인하세요.") from None
    raise ValueError("Brain 연결을 먼저 등록하세요.")


def target(device):
    """Approval identity only: no Keychain, processes or network."""
    return _destination(device)[1]


def _prompt(prompt):
    require(isinstance(prompt, str) and prompt.strip() and len(prompt.encode()) <= 8192,
            "문제 입력은 비어 있지 않은 8 KiB 이내 텍스트여야 합니다.")


def _result(answer, tokens, elapsed):
    require(isinstance(answer, str) and answer.strip(), "모델이 빈 답변을 반환했습니다.")
    require(tokens is None or (type(tokens) is int and tokens > 0), "입력 토큰 수를 확인할 수 없습니다.")
    require(type(elapsed) in (int, float) and 0 <= elapsed and math.isfinite(elapsed),
            "측정 시간을 확인할 수 없습니다.")
    return answer, tokens, elapsed


class _Brain:
    name = BRAIN

    def __init__(self, base, identity):
        self.base = base
        self.identity = identity
        self.url = urlsplit(base)
        self._guard()
        try:
            secret = ai.key(base)
            require(target("brain") == identity, "Brain 변경")
            status = ai.check(base, secret)
        except _POLICY_ERRORS:
            raise ValueError("Brain 연결과 키체인 인증을 확인하세요.") from None
        require(status["auth"] and self.name in status["models"], "등록한 Brain의 인증과 모델 목록을 확인하세요.")
        self.secret = secret

    def _guard(self):
        try:
            ai.allowed(self.base)
        except _POLICY_ERRORS:
            raise ValueError("개인 프로필과 등록한 Brain의 온라인 상태를 확인하세요.") from None
        require(target("brain") == self.identity, "Brain 연결이 변경되었습니다. 다시 승인하세요.")

    def ask(self, prompt):
        _prompt(prompt)
        require(self.secret, "종료된 Brain 측정입니다.")
        self._guard()
        body = json.dumps(dict(model=self.name, messages=[dict(role="user", content=prompt)],
                               stream=False, temperature=0, max_tokens=384,
                               chat_template_kwargs={"enable_thinking": False})).encode()
        client = HTTPConnection(self.url.hostname, self.url.port, timeout=TIMEOUT)
        try:
            start = perf_counter()
            client.request("POST", "/v1/chat/completions", body,
                           {"Content-Type": "application/json", "Authorization": "Bearer " + self.secret})
            response = client.getresponse()
            require(response.status == 200, f"Brain 응답 실패 · HTTP {response.status}")
            raw = response.read(LIMIT + 1)
            elapsed = (perf_counter() - start) * 1000
        except (OSError, HTTPException):
            raise ValueError("Brain 응답을 받지 못했습니다. 자동 재전송하지 않습니다.") from None
        finally:
            client.close()
        require(len(raw) <= LIMIT, "Brain 응답 크기 초과")
        try:
            data = json.loads(raw)
            answer = data["choices"][0]["message"]["content"]
            usage = data.get("usage")
            tokens = usage.get("prompt_tokens") if usage is not None else None
        except (ValueError, TypeError, KeyError, IndexError, AttributeError, RecursionError):
            raise ValueError("Brain 응답 형식을 확인하세요.") from None
        require(data.get("model", self.name) == self.name, "Brain 응답 모델이 요청과 다릅니다.")
        require(isinstance(answer, str) and self.secret not in answer, "Brain 응답을 안전하게 표시할 수 없습니다.")
        return _result(answer, tokens, elapsed)


class _Apple:
    name = APPLE

    def __init__(self, channel, reader):
        self.channel = channel
        self.reader = reader

    def ask(self, prompt):
        _prompt(prompt)
        try:
            self.channel.sendall(json.dumps(prompt).encode() + b"\n")
            raw = self.reader.readline(LIMIT + 1)
            if not raw.endswith(b"\n") or len(raw) > LIMIT:
                raise ValueError
            data = json.loads(raw)
            return _result(data["text"], data.get("tokens"), data["ms"])
        except (OSError, ValueError, TypeError, KeyError, OverflowError, RecursionError) as error:
            # Do not pair a late reply with any subsequent prompt.
            self.reader.close()
            self.channel.close()
            if isinstance(error, socket.timeout):
                raise ValueError("Apple 모델 응답 시간이 초과되었습니다.") from None
            raise ValueError("Apple 모델 응답 실패 · macOS 26 이상과 Apple Intelligence 준비 상태를 확인하세요.") from None


@contextmanager
def open_model(device, expected_target=None):
    base, identity = _destination(device)
    require(expected_target is None or expected_target == identity, "측정 대상이 변경되었습니다. 다시 승인하세요.")
    if device == "brain":
        model = _Brain(base, identity)
        try:
            yield model
        finally:
            model.secret = None
        return

    # A single helper per run; a fresh LanguageModelSession per line.
    channel, child = socket.socketpair()
    with channel, child:
        channel.settimeout(TIMEOUT)
        try:
            process = subprocess.Popen([HELPER], stdin=child, stdout=child, stderr=subprocess.DEVNULL)
        except OSError:
            raise ValueError("설치된 MARU 앱의 Apple 모델 도우미를 확인하세요.") from None
        child.close()
        try:
            with channel.makefile("rb") as reader:
                yield _Apple(channel, reader)
        finally:
            channel.close()
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
