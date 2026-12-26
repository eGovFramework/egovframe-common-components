"""Read-only subscription limits and registered Brain availability; never run inference."""
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from hashlib import sha256
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

import lab_inference
import local_ai
import splash_auth


_CLOUD = {
    'codex': ('openai-codex', 'Codex', 'planType', ('OPENAI_API_KEY', 'CODEX_API_KEY', 'OPENAI_CODEX_OAUTH_TOKEN')),
    'claude': ('anthropic', 'Claude', 'subscriptionPlan', ('ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN')),
    'copilot': ('github-copilot', 'GitHub Copilot', 'plan', ('COPILOT_GITHUB_TOKEN',)),
    'meta': ('meta', 'Meta Model API', None, ('MODEL_API_KEY', 'META_API_KEY')),
    'antigravity': ('antigravity-cli', 'Antigravity CLI', 'paidTier', ()),
    'nvidia': ('nvidia', 'NVIDIA NIM', None, ('NVIDIA_API_KEY', 'NIM_API_KEY')),
}
PROVIDERS = (*_CLOUD, 'local')
ALIASES = {fields[0]: key for key, fields in _CLOUD.items()}
CATALOG_ONLY = frozenset(key for key, fields in _CLOUD.items() if fields[2] is None)
_PLANS = {'prolite': 'Pro Lite', 'plus': 'Plus', 'pro': 'Pro', 'go': 'Go', 'free': 'Free',
          'team': 'Team', 'business': 'Business', 'enterprise': 'Enterprise', 'edu': 'Edu',
          'max': 'Max', 'max5x': 'Max 5x', 'max20x': 'Max 20x', 'individual': 'Individual',
          'individualpro': 'Individual Pro', 'individualproplus': 'Individual Pro+', 'pro+': 'Pro+'}
_METERS = {'copilot:premium': 'AI Credits', 'copilot:chat': 'Chat AI Credits',
           'copilot:completions': 'Completion AI Credits'}


def provider_id(selector):
    if not isinstance(selector, str) or 'contributor' in selector.lower():
        return None
    if re.fullmatch(r'maru-(?:[0-9]{1,3}-){4}8080/brain-uncensored', selector):
        return 'local'
    provider, _, model = selector.partition('/')
    if provider == 'nvidia' and len(selector) <= 160 and re.fullmatch(
            r'[A-Za-z0-9][A-Za-z0-9._-]*(?:/[A-Za-z0-9][A-Za-z0-9._-]*)*', model):
        return 'nvidia'
    if provider == 'antigravity-cli' and re.fullmatch(
            r'(?:gemini|claude|gpt-oss)-[a-z0-9][a-z0-9.-]{0,63}', model) and not model.endswith('-disabled'):
        return 'antigravity'
    if provider == 'meta' and lab_inference.meta_chat(model):
        return 'meta'
    if provider == 'github-copilot' and re.fullmatch(
            r'(?:(?:gemini|grok|mai-code)-[0-9][a-z0-9.-]{0,63}|claude-(?:opus|sonnet|haiku)-[0-9][0-9.-]{0,31}-1m)', model):
        return 'copilot'
    if re.fullmatch(r'gpt-[0-9][a-z0-9.-]{0,63}', model):
        return {'openai-codex': 'codex', 'github-copilot': 'copilot'}.get(provider)
    if re.fullmatch(r'claude-(?:opus|sonnet|haiku|fable|mythos)-[0-9][0-9.-]{0,31}', model):
        return {'anthropic': 'claude', 'github-copilot': 'copilot'}.get(provider)
    return None


def _usage(cli, accounts=False):
    # accounts lists OAuth registrations only. It cannot be combined with --redact;
    # retain only the staged directory key needed to scope native agy queries.
    args = ['accounts', '--json'] if accounts else ['--json', '--redact']
    try:
        with tempfile.TemporaryDirectory() as tmp:
            result = subprocess.run([cli, 'usage', *args, '--no-extensions'], cwd=tmp, check=True,
                                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, timeout=12)
        rows = json.loads(result.stdout)['accounts' if accounts else 'reports']
        if isinstance(rows, list) and all(isinstance(row, dict) for row in rows):
            if accounts:
                registrations = []
                for row in rows:
                    provider, identity = row.get('provider'), row.get('identityKey')
                    digest = None
                    if provider == 'antigravity-cli' and isinstance(identity, str) and identity.strip():
                        if identity.startswith('account:'):
                            # OMP usage identifies the account by subject, but agyCredentialKey
                            # prefers its normalized email. Never select a directory by recency.
                            digest = _agy_account_key(cli, identity[8:]) if sum(
                                item.get('provider') == provider for item in rows) == 1 else None
                        else:
                            digest = sha256(identity.encode()).hexdigest()
                    registrations.append((provider, digest))
                return registrations
            return rows
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        pass
    return []


def _omp_totals(rows):
    # byModel is one partition of the OMP statistics. The other partitions
    # (folders, agents, time series) overlap it and can contain private names.
    if not isinstance(rows, list):
        return {}
    totals = {}
    seen = set()
    invalid = set()
    for row in rows:
        if not isinstance(row, dict):
            continue
        provider, model = row.get('provider'), row.get('model')
        if not isinstance(provider, str) or provider not in ALIASES:
            continue
        key = ALIASES[provider]
        requests = row.get('totalRequests')
        if (type(requests) is not int or not 0 <= requests <= 2**53 or not isinstance(model, str)
                or not model or (provider, model) in seen):
            invalid.add(key)
            continue
        if not requests:
            continue
        seen.add((provider, model))
        usage = totals.setdefault(key, dict(requests=0, input=0, output=0, cost=0, priced=0))
        usage['requests'] += requests
        for field, names in (('input', ('totalInputTokens', 'totalCacheReadTokens', 'totalCacheWriteTokens')),
                             ('output', ('totalOutputTokens',))):
            counts = [row.get(name) for name in names]
            if all(type(n) is int and 0 <= n <= 2**53 for n in counts):
                usage[field] += sum(counts)
        cost = _number(row.get('totalCost'))
        unpriced = row.get('unpricedRequests')
        if cost and type(unpriced) is int and 0 <= unpriced < requests:
            usage['cost'] += cost
            usage['priced'] += requests - unpriced
    return {key: value for key, value in totals.items() if key not in invalid}


def _omp_stats(cli):
    try:
        with tempfile.TemporaryDirectory() as tmp:
            result = subprocess.run([cli, 'stats', '--json'], cwd=tmp, check=True,
                                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, timeout=6)
        return _omp_totals(json.loads(result.stdout)['byModel'])
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        return {}


def attach_usage(snapshot, *, local_only):
    """Dashboard only. These overlapping local measurements never feed routing."""
    cli = None if local_only else lab_inference.executable()
    stats = _omp_stats(cli) if cli else {}
    for account in snapshot['accounts']:
        key = account['id']
        for field, totals in (('ompUsage', stats.get(key)),
                              ('workbenchUsage', lab_inference.recorded_usage(key) if key in CATALOG_ONLY else None)):
            if totals:
                for name in ('input', 'output', 'cost'):
                    totals[name] = totals[name] or None
                account[field] = totals


def _agy_account_key(cli, subject):
    with tempfile.TemporaryDirectory() as tmp:
        label = subprocess.check_output([cli, 'token', 'antigravity-cli', '--list'], cwd=tmp,
                                        stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                        text=True, timeout=5).strip()
    match = re.fullmatch(r'1\. ([^\s@]+@[^\s@]+)(?: \([^\r\n]*\))?', label)
    if match:
        identity = 'email:' + match[1].lower()
    elif subject and label == '1. ' + subject:
        identity = 'sub:' + subject
    else:
        return None
    return sha256(identity.encode()).hexdigest()


def _api_registered(cli, provider):
    # The exit status reports credential availability, not balance or API acceptance.
    try:
        with tempfile.TemporaryDirectory() as tmp:
            return subprocess.run([cli, 'token', provider], cwd=tmp, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def _number(value):
    if type(value) in (float, int) and 0 <= value <= 2**53:
        return value
    return None


def _epoch(value):
    if isinstance(value, str):
        try:
            date = datetime.fromisoformat(value.replace('Z', '+00:00'))
            value = (date if date.tzinfo else date.replace(tzinfo=timezone.utc)).timestamp()
        except (ValueError, OverflowError, OSError):
            return None
    if _number(value) is not None:
        if value >= 10**12:
            value /= 1000
        if 0 < value < 10**10:
            return int(value)
    return None


def _obj(value):
    return value if isinstance(value, dict) else {}


def _window(item, fallback):
    amount, window = _obj(item.get('amount')), _obj(item.get('window'))
    used, limit, left = (_number(amount.get(key)) for key in ('used', 'limit', 'remaining'))
    unit = amount.get('unit')
    if unit not in ('percent', 'credits', 'requests', 'tokens', 'messages'):
        unit = ''
    if unit == 'percent' and 'limit' not in amount:
        limit = 100
    if limit is not None and used is not None and 'remaining' not in amount:
        left = max(0, limit - used)
    if limit is not None and left is not None and 'used' not in amount:
        used = max(0, limit - left)
    label = _METERS.get(str(item.get('id')))
    if label and unit == 'requests':
        label = label.replace('AI Credits', 'Requests')
    if not label:
        duration = re.fullmatch(r'([0-9]{1,4})(m|h|d|w)', str(window.get('id', '')))
        label = duration[1] + {'m': '분', 'h': '시간', 'd': '일', 'w': '주'}[duration[2]] if duration else '사용 한도'
        for family in ('Opus', 'Sonnet', 'Haiku', 'Spark'):
            if family.lower() in str(item.get('label', '')).lower():
                label = family + ' · ' + label
    reset = _epoch(window.get('resetsAt', fallback))
    row = dict(label=label, used=used, limit=limit, unit=unit, remaining=left, reset=reset)
    percent = None
    if (item.get('status') in ('ok', 'warning', 'exhausted') and unit and limit and left is not None
            and left <= limit and used is not None and used <= limit and abs(used + left - limit) < 0.000001):
        percent = 0 if item['status'] == 'exhausted' else left * 100 / limit
    return row, percent


def agy_binary():
    directory = Path.home().absolute()/'.omp/antigravity-cli/bin'
    try:
        version = _obj(json.loads((directory/'install.json').read_bytes())).get('version')
        if isinstance(version, str) and re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
            binary = directory/version/'agy'
            if binary.is_file() and os.access(binary, os.X_OK):
                return binary
    except (OSError, ValueError):
        pass
    return None


def _agy_plan(cli):
    # OMP owns OAuth refresh. Never put the grant in argv, logs, or the snapshot.
    conn = http.client.HTTPSConnection('cloudcode-pa.googleapis.com', timeout=4)
    try:
        with tempfile.TemporaryDirectory() as tmp:
            token = subprocess.check_output(
                [cli, 'token', 'antigravity-cli', '--account', '1'], cwd=tmp,
                stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5).decode('ascii').strip()
        if not re.fullmatch(r'[A-Za-z0-9._~+/=-]+', token):
            return None
        headers = {'Authorization': 'Bearer '+token, 'Content-Type': 'application/json',
                   'User-Agent': 'antigravity MARU-WorkBench'}
        body = {'metadata': dict(ideType='ANTIGRAVITY', platform='DARWIN_ARM64', pluginType='GEMINI')}
        conn.request('POST', '/v1internal:loadCodeAssist', json.dumps(body), headers)
        response = conn.getresponse()
        if response.status != 200:
            return None
        info = _obj(json.loads(response.read(2_000_000)))
        tier = _obj(info.get('paidTier') or info.get('currentTier')).get('id')
        return {'g1-pro-tier': 'Google AI Pro', 'g1-ultra-tier': 'Google AI Ultra',
                'free-tier': 'Free'}.get(tier)
    except (OSError, http.client.HTTPException, subprocess.SubprocessError, ValueError, TypeError):
        return None
    finally:
        conn.close()


def _agy_command(binary, account, *args):
    # Native commands default to the user's keychain and ~/.gemini. Expose only
    # the selected OMP file grant, never ambient API keys or another login.
    try:
        with tempfile.TemporaryDirectory() as home:
            (Path(home)/'.gemini').symlink_to(account, target_is_directory=True)
            env = dict(HOME=home, AGY_CLI_FORCE_FILE_TOKEN_STORAGE='1', SSH_TTY='omp-agy-file-auth',
                       AGY_CLI_DISABLE_AUTO_UPDATE='1')
            return subprocess.check_output([binary, *args], cwd=home, env=env, timeout=6,
                                           stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, text=True)
    except (OSError, subprocess.SubprocessError, UnicodeError):
        return ''


def _agy_buckets(output):
    try:
        result = json.loads(output)
        if result['status'] != 'SUCCESS':
            return {}
        buckets = {}
        for group in result['command']['data']['groups']:
            for bucket in group['buckets']:
                key = bucket['id']
                if key in buckets:
                    return {}
                buckets[key] = bucket
        return buckets
    except (KeyError, TypeError, ValueError):
        return {}


def _agy_usage(cli, digest, pool):
    if not digest:
        return None
    binary = agy_binary()
    if not binary:
        return None
    account = binary.parents[2]/'gemini'/digest
    grant = account/'antigravity-cli/antigravity-oauth-token'
    if not grant.is_file() or account.is_symlink() or grant.parent.is_symlink() or grant.is_symlink():
        return None
    plan = pool.submit(_agy_plan, cli)
    limits = pool.submit(_agy_command, binary, account, 'usage', '--json')
    catalog = _agy_command(binary, account, 'models')
    models = {re.sub(r'-(?:minimal|low|medium|high|xhigh|max)$', '', line.split('\t', 1)[0].strip())
              for line in catalog.splitlines() if '\t' in line}
    return dict(plan=plan.result(), models=models, buckets=_agy_buckets(limits.result()))


def agy_family(selector):
    return 'gemini' if selector.startswith('antigravity-cli/gemini-') else '3p'


def _agy_window(selector, data, now):
    name = selector.split('/', 1)[1]
    family = agy_family(selector)
    readings = []
    for period in ('5h', 'weekly'):
        bucket = data['buckets'].get(family+'-'+period, {})
        fraction = _number(bucket.get('remaining_fraction'))
        reset = _epoch(bucket.get('reset_time'))
        # An unopened window can report 100% even while inference gets 429.
        if fraction is None or fraction > 1 or not reset or reset <= now:
            return None
        readings.append((fraction, reset))
    fraction, reset = min(readings)
    left = fraction * 100
    return dict(model=selector, label=name, unit='percent', remaining=left, used=100-left,
                limit=100, reset=reset, expires=min(t for _, t in readings))


def _account(key, name, models):
    return dict(id=key, name=name, plan='확인 불가', ready=False, manual=False, catalogOnly=key in CATALOG_ONLY, reason='사용량 확인 필요',
                windows=[], remaining=None, reset=None, models=models)


def _cloud(key, reports, auth, models, now, agy=None, api_registered=False):
    provider, name, plan_field, overrides = _CLOUD[key]
    if key == 'antigravity':
        models = [m for m in models if agy and m.split('/', 1)[1] in agy['models']]
    row = _account(key, name, models)
    matches = [item for item in reports if item.get('provider') == provider]
    # `models ls` lists configured chat models, not a live quota or token check.
    # API keys are not OAuth accounts and do not imply a spendable subscription.
    override = any(os.environ.get(var) for var in overrides)
    registered = bool(models) and not override and (api_registered if key in CATALOG_ONLY else auth.count(provider) == 1)
    if len(matches) > 1 or auth.count(provider) > 1:
        row['reason'] = '계정이 여러 개여서 적용 한도를 확인할 수 없습니다.'
        return row
    if key in CATALOG_ONLY:
        if override:
            row['reason'] = '환경 변수의 API 키와 OMP 등록을 확인하세요.'
        elif api_registered:
            row.update(plan='OMP API 키 등록됨', manual=registered,
                       reason='구독 잔여율 미제공 · 호출별 과금 가능 · 직접 지정 전용' if models else 'OMP 대화 모델 확인 필요')
        else:
            row['reason'] = f'OMP의 {name} 키 등록을 확인하세요.'
        return row
    if key == 'antigravity':
        if auth.count(provider) != 1:
            row['reason'] = 'OMP의 Antigravity CLI 로그인을 확인하세요.'
            return row
        row.update(plan='OMP 로그인됨', reason='모델별 잔여량 미확인 · 배정 제외' if registered
                   else 'Antigravity CLI 연결과 사용 가능한 공통 모델을 확인하세요.')
        if registered and agy['plan']:
            row['plan'] = agy['plan']
            windows = [w for model in models if (w := _agy_window(model, agy, now))]
            if windows:
                best = max(windows, key=lambda w: w['remaining'])
                row.update(windows=windows, remaining=best['remaining'], reset=best['reset'],
                           ready=best['remaining'] > 0, manual=False, reason='모델별 구독 잔여량 확인')
        return row
    if not matches:
        row['manual'] = registered
        if not registered:
            row['reason'] = 'OMP 로그인과 사용 가능한 대화 모델 확인 필요'
        else:
            row['reason'] = '잔여량 미확인 · 직접 지정 전용'
        return row
    report = matches[0]
    meta = _obj(report.get('metadata'))
    plan = re.sub(r'[ _-]', '', str(meta.get(plan_field, '')).lower())
    if plan in _PLANS:
        row['plan'] = _PLANS[plan]
    limits = report.get('limits')
    if not isinstance(limits, list) or not all(isinstance(item, dict) for item in limits):
        return row
    relevant = []
    for item in limits:
        window, percent = _window(item, meta.get('quotaResetDate') if key == 'copilot' else None)
        row['windows'].append(window)
        # Completions and premium credits cannot fund a Copilot chat turn.
        if key != 'copilot' or item.get('id') == 'copilot:chat':
            relevant.append((percent, window['reset']))
    fetched = _epoch(report.get('fetchedAt'))
    meter = _obj(_obj(meta.get('meterStates')).get('chat'))
    if not registered:
        row['reason'] = 'OMP 구독 로그인과 API 키 설정 확인 필요' if models else 'OMP 대화 모델 확인 필요'
    elif (meta.get('allowed', True) is not True or meter.get('allowed', True) is not True
          or meta.get('limitReached') or meta.get('spendOnly')):
        row['reason'] = '구독 한도 도달 또는 대화 제한'
    # OMP omits unmetered Copilot chat entirely (premium is not chat).
    elif (not relevant and plan in _PLANS and fetched and -60 <= now - fetched <= 600
          and (not limits or (key == 'copilot' and all(item.get('id') in ('copilot:premium','copilot:completions')
                                                      for item in limits)))):
        row.update(manual=True, reason='잔여량 미확인 · 직접 지정 전용')
    elif plan not in _PLANS:
        row['reason'] = '구독 유형 확인 필요'
    elif not fetched or not -60 <= now - fetched <= 600 or any(t and t <= now for _, t in relevant):
        row['reason'] = '최신 사용량 확인 필요'
    elif not relevant or any(p is None for p, _ in relevant):
        row['reason'] = '대화 잔여량 확인 필요' if key == 'copilot' else '잔여량 확인 필요'
    else:
        row['remaining'], row['reset'] = min(relevant, key=lambda entry: entry[0])
        if not row['remaining']:
            row['reason'] = '구독 한도 도달 또는 대화 제한'
        else:
            row.update(ready=True, reason='구독 잔여량 확인')
    return row


def _local(cli, models):
    row = _account('local', '원격 LLM', [])
    row.update(plan='', reason='원격 추론 서버와 OMP의 brain-uncensored 모델 등록을 확인하세요.')
    if not cli or models == []:
        return row
    try:
        profile = splash_auth.profile()
        if not profile:
            return row
        base = splash_auth.base_of(profile)
        provider = local_ai.provider(base)
        selector = provider + '/brain-uncensored'
        # The registered models.yml is the offline catalog. Never run cloud
        # discovery in a local session, even with OMP's advisory --offline.
        if models is not None and selector not in models:
            return row
        item = local_ai.catalog()[1]['providers'].get(provider)
        if not local_ai.owned(provider, item) or not any(m['id'] == 'brain-uncensored' for m in item['models']):
            return row
        try:
            result = local_ai.check(base)
        except local_ai.DiscoveryInterrupted:
            # Repeat discovery once, including the peer and network policy checks.
            time.sleep(0.25)
            result = local_ai.check(base)
        if result['auth'] != (item['apiKey'] != 'maru-local'):
            row['reason'] = '원격 서버 인증 방식이 OMP 등록과 다릅니다. API 키 설정을 확인하고 모델을 다시 등록하세요.'
        elif 'brain-uncensored' not in result['models']:
            row['reason'] = '원격 서버의 모델 목록에 brain-uncensored가 없습니다. 모델을 로드한 뒤 다시 시도하세요.'
        else:
            row.update(models=[selector], ready=True, reason='원격 추론 서버 연결 확인')
    except local_ai.CredentialError:
        row['reason'] = '원격 서버 인증 실패 · API 키와 키체인 접근을 확인하세요.'
    except local_ai.ModelUnavailable as error:
        row['reason'] = str(error)
    except (OSError, ValueError, subprocess.SubprocessError, KeyError, TypeError, RecursionError):
        row['reason'] = '원격 모델 목록 확인 실패 · Tailscale 연결과 서버 등록 및 모델 목록 형식을 확인하세요.'
    return row


def unavailable():
    accounts = [_account(key, fields[1], []) for key,fields in _CLOUD.items()]
    accounts.append(_account('local','원격 LLM',[]))
    for row in accounts:
        row['reason'] = '유효한 개발환경 프로필 필요 · 외부 조회 안 함'
    return dict(accounts=accounts,at=int(time.time()))


def snapshot(local_only=False):
    cli = lab_inference.executable()
    groups = {key: [] for key in (*_CLOUD, 'local')}
    public = {}
    reports, auth = [], []
    agy = None
    keys = set()
    if cli and not local_only:
        with ThreadPoolExecutor(max_workers=4) as pool:
            usage = pool.submit(_usage, cli)
            checks = {key: pool.submit(_api_registered, cli, _CLOUD[key][0]) for key in CATALOG_ONLY}
            logins = pool.submit(_usage, cli, True)
            for model in lab_inference.catalog(cli, include_public=True)[0]:
                if model.get('publicOnly'):
                    key = ALIASES.get(model['id'].partition('/')[0])
                    if key:
                        public.setdefault(key, []).append(model['id'])
                    continue
                key = provider_id(model['id'])
                if key:
                    groups[key].append(model['id'])
            accounts = logins.result()
            auth = [provider for provider, _ in accounts]
            quota = None
            if groups['antigravity'] and auth.count('antigravity-cli') == 1:
                digest = accounts[auth.index('antigravity-cli')][1]
                quota = pool.submit(_agy_usage, cli, digest, pool)
            local = _local(cli, groups['local'])
            reports = usage.result()
            keys = {key for key, check in checks.items() if check.result()}
            if quota:
                agy = quota.result()
    else:
        local = _local(cli, None)
    now = int(time.time())
    accounts = [_cloud(key, reports, auth, groups[key], now, agy, key in keys) for key in _CLOUD]
    for row in accounts:
        if row['id'] in public:
            row['publicModels'] = public[row['id']]
    if local_only:
        for row in accounts:
            row['reason'] = '원격 LLM 전용 · 조회 안 함'
    return dict(accounts=accounts + [local], at=now)
