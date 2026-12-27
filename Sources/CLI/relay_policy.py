"""Rank only live, approved OMP selectors. Launch and handoff consent belong to relay."""
import re

import model_access
from relay_usage import CATALOG_ONLY, PROVIDERS, agy_family, provider_id


MODES = ('balanced', 'economy', 'performance', 'subscription', 'local', 'custom', 'manual')
FLAGS = ('enabled', 'automatic', 'localHelp', 'resetPriority', 'checkpoint', 'review', 'quiet')
FIELDS = frozenset((*FLAGS, 'mode', 'reserve', 'concurrency', 'providers', 'roles', 'fees'))
# Role is the complexity signal; no prompt or project content is needed for routing.
ROLES = {
    'lead': ('설계·통합', 'codex', 2),
    'worker': ('구현·테스트', 'copilot', 1),
    'scout': ('탐색·요약', 'local', 0),
    'review': ('교차 검토', 'claude', 2),
}


def defaults():
    return dict(mode='balanced', enabled=False, automatic=True, localHelp=True,
                resetPriority=True, checkpoint=True, review=True, quiet=True,
                reserve=10, concurrency=4, providers=['local'],
                roles=dict.fromkeys(ROLES, 'auto'), fees=dict.fromkeys(PROVIDERS, 0))


def validate(settings, *, for_display=False):
    if not isinstance(settings, dict) or settings.keys() != FIELDS:
        raise ValueError('협업 설정 항목을 확인하세요.')
    if settings['mode'] not in MODES or any(type(settings[k]) is not bool for k in FLAGS):
        raise ValueError('협업 모드와 켜기·끄기 설정을 확인하세요.')
    for key, low, high, label in (('reserve', 5, 50, '예비 한도(%)'), ('concurrency', 1, 4, '동시 작업 수')):
        value = settings[key]
        if type(value) is not int or not low <= value <= high:
            raise ValueError(f'{label}: {low}~{high} 사이의 정수를 입력하세요.')
    providers = settings['providers']
    if (not isinstance(providers, list) or any(p not in PROVIDERS for p in providers)
            or len(set(providers)) != len(providers)):
        raise ValueError('허용할 제공자를 중복 없이 선택하세요.')
    manual = settings['mode'] == 'manual'
    if settings['enabled'] and not manual:
        if settings['mode'] == 'local' and 'local' not in providers:
            raise ValueError('원격 LLM 전용 모드에서는 원격 LLM을 허용하세요.')
        local = 'local' in providers and (settings['localHelp'] or settings['mode'] == 'local')
        cloud = any(p != 'local' and p not in CATALOG_ONLY for p in providers)
        # Older versions counted catalog entries. Let the dashboard show those
        # settings for repair without rewriting them or authorizing a launch.
        if not local and not cloud and not (for_display and CATALOG_ONLY.intersection(providers)):
            raise ValueError('협업 가능한 구독 제공자를 허용하거나 원격 LLM을 허용하고 보조 기능을 켜세요.')
    roles = settings['roles']
    if not isinstance(roles, dict) or roles.keys() != ROLES.keys():
        raise ValueError('역할별 설정을 확인하세요.')
    if manual:
        if settings['automatic'] or settings['review']:
            raise ValueError('모델 직접 지정에서는 자동 인계와 자동 검토를 꺼야 합니다.')
        if settings['enabled'] and roles['lead'] == 'off':
            raise ValueError('설계·통합 모델을 직접 지정하세요.')
        for model in roles.values():
            if model == 'off':
                continue
            provider = provider_id(model)
            if provider not in providers or (provider == 'local' and not settings['localHelp']):
                raise ValueError('역할마다 허용한 제공자의 정확한 OMP 모델을 선택하세요.')
    elif any(p != 'auto' and p not in PROVIDERS for p in roles.values()):
        raise ValueError('역할별 우선 제공자를 확인하세요.')
    fees = settings['fees']
    if (not isinstance(fees, dict) or any(p not in PROVIDERS or type(v) is not int or not 0 <= v < 2**63
                                         for p, v in fees.items())):
        raise ValueError('제공자별 월 구독료는 0~9,223,372,036,854,775,807원 사이의 정수로 입력하세요.')
    # Missing fees are zero in the UI. Keep saved keys intact: a checkpoint
    # binds its consent to the digest of these settings.
    return dict(settings, providers=providers.copy(), roles=roles.copy(), fees=fees.copy())


def _tier(model):
    if re.search(r'\b(mini|nano|haiku|flash|lite|spark)\b', model, re.I):
        return 0
    if 'sonnet' in model.lower() or 'luna' in model.lower():
        return 1
    return 2


def _candidates(snapshot, scope=None):
    permitted = model_access.checker('collaboration')
    for account in snapshot['accounts']:
        models = [m for m in account['models'] if (scope is None or m in scope)
                  and provider_id(m) == account['id'] and permitted(m)]
        yield account, models


def copilot_base(selector):
    return re.sub(r'-(?:\d+[mk]|utility)$', '', selector)


def _model(models, target):
    # Context sizes and dated snapshots aren't model versions. Prefer a standard
    # chat selector over a provider-specific routing or context variant.
    def rank(selector):
        tier = _tier(selector)
        name = selector.split('/', 1)[1]
        base = re.sub(r'-(?:\d+[mk]|\d{4}-\d\d-\d\d|\d{4}|free-auto(?:-1m)?|utility)$', '', name)
        version = tuple(map(int, re.findall(r'\d+', base)))
        return -abs(target - tier), tier, base == name, version, selector

    return max(models, key=rank, default=None)


def _rank(settings, account, models, role, now, meter=None):
    mode = settings['mode']
    provider = account['id']
    local = provider == 'local'
    label, preferred, complexity = ROLES[role]
    target = 0 if mode == 'economy' else 2 if mode == 'performance' else complexity
    reasons = [label]
    if local:
        if mode != 'local' and not settings['localHelp']:
            return None
        reasons.append('원격 LLM · 구독량 미사용')
        remaining, reset = 0, None
    else:
        if mode == 'local':
            return None
        balance = meter or account
        remaining, reset = balance['remaining'], balance['reset']
        if meter and meter.get('expires', reset) <= now:
            return None
        # A passed reset timestamp is not evidence that a quota was replenished.
        if type(remaining) not in (int, float) or not settings['reserve'] < remaining <= 100:
            return None
        reasons.append(f'잔여 {remaining:g}%')

    if provider == 'copilot' and role == 'scout' and mode != 'economy':
        # Prefer standard chat IDs over catalog-only variants and lightweight
        # summaries. Do not change the score relative to other providers.
        standard = [m for m in models if re.fullmatch(r'github-copilot/gpt-\d+(?:\.\d+)?o?',m)]
        model = _model(standard or models, max(target,1))
    else:
        model = meter['model'] if meter else _model(models, target)
    tier = 0 if local else _tier(model)
    if not local:
        reasons.append(('경량', '일반', '고성능')[tier])
    # Balanced: up to 25 points for headroom, 20 for specialization, 20 for
    # model fit and 20 for a reset within one day. Never pool unlike quotas.
    score = remaining / 4 + 20 * (provider == preferred) - 10 * abs(target - tier)
    until = None
    if settings['resetPriority'] and reset is not None and reset > now:
        until = reset - now
        if until < 86400:
            score += 20 * (1 - until / 86400)
            reasons.append('24시간 내 초기화')
        elif mode == 'subscription':
            reasons.append('초기화 순서 반영')
    if mode == 'economy':
        priority = (local, -tier)
    elif mode == 'performance':
        priority = (not local, tier)
    elif mode == 'subscription':
        priority = (not local, until is not None, -(until or 0), remaining)
    else:
        assigned = mode == 'custom' and settings['roles'][role] == provider
        if assigned:
            reasons.append('직접 지정')
        priority = (assigned, local and role == 'scout')
    return (*priority, score, provider), dict(id=provider, model=model, reason=' · '.join(reasons))


def select(settings, snapshot, role, exclude=(), *, scope=None):
    """Intersect current permissions and any session consent before comparing models."""
    return _select(settings, snapshot['at'], role, exclude, _candidates(snapshot, scope))


def routes(settings, snapshot, *, dashboard=False):
    # One policy read per preview; never trust or cache dashboard permission fields.
    candidates = list(_candidates(snapshot))
    if dashboard:
        for account, models in candidates:
            account['collaborationModels'] = models
    return {role:_select(settings, snapshot['at'], role, (), candidates) for role in ROLES}


def require_manual(settings, choices, snapshot):
    failed = False
    for role, model in settings['roles'].items():
        if model == 'off' or choices[role]:
            continue
        failed = True
        if snapshot is None or provider_id(model) != 'local':
            continue
        account = next((a for a in snapshot['accounts'] if a['id'] == 'local'), None)
        if account and model in account.get('rejected', ()):
            reason = '이전 실행 실패로 일시 제외되었습니다. 원격 서버와 모델 상태를 확인한 뒤 다시 시도하세요.'
        elif account and not account['ready'] and account.get('reason'):
            reason = account['reason']
        elif account and model in account['models']:
            reason = '모델 접근 설정에서 이 모델의 협업 권한을 허용하세요.'
        else:
            reason = 'OMP에 등록된 원격 모델을 다시 선택하세요.'
        raise ValueError(f'직접 지정한 원격 모델을 사용할 수 없습니다 ({ROLES[role][0]}). {reason}')
    if failed:
        raise ValueError('직접 지정한 모델을 사용할 수 없습니다. 협업 권한·로그인·예비량을 확인하거나 해당 역할을 끄세요.')


def _select(settings, now, role, exclude, candidates):
    if not isinstance(role, str) or role not in ROLES:
        raise ValueError('지원하지 않는 협업 역할입니다.')
    ranked = []
    backups = []
    acp_limited = False
    for account, models in candidates:
        provider = account['id']
        if provider not in settings['providers'] or provider in exclude or not models:
            continue
        if settings['mode'] == 'manual':
            model = settings['roles'][role]
            if model not in models:
                continue
            if provider == 'antigravity':
                meter = next((w for w in account.get('windows', []) if w['model'] == model), None)
                if not meter or meter.get('expires', meter['reset']) <= now or not account['ready']:
                    continue
                remaining = meter['remaining']
            else:
                remaining = account['remaining']
            if provider == 'local':
                if not settings['localHelp'] or not account['ready']:
                    continue
                reason = '원격 LLM'
            elif remaining is None and provider != 'antigravity' and account.get('manual') is True:
                reason = 'API 과금 가능 · 잔여량 미확인' if provider in CATALOG_ONLY else '잔여량 미확인'
            elif (provider not in CATALOG_ONLY and account['ready'] and type(remaining) in (int, float)
                  and settings['reserve'] < remaining <= 100):
                reason = f'잔여 {remaining:g}%'
            else:
                continue
            return [dict(id=provider, model=model, reason='직접 지정 · ' + reason)]
        if provider in CATALOG_ONLY or account['ready'] is not True:
            continue
        backup = None
        if provider == 'antigravity':
            acp_limited = account.get('acpLimited',False)
            # Models in one family share both the short and weekly limit.
            options = [_rank(settings, account, models, role, now, w)
                       for w in account.get('windows', []) if w['model'] in models]
            choice = max(filter(None, options), key=lambda item: item[0], default=None)
            if choice and settings['automatic']:
                family = agy_family(choice[1]['model'])
                backup = max((item for item in options if item and agy_family(item[1]['model']) != family),
                             key=lambda item: item[0], default=None)
        else:
            choice = _rank(settings, account, models, role, now)
            if choice and provider == 'copilot' and settings['automatic']:
                primary = copilot_base(choice[1]['model'])
                other = [m for m in models if copilot_base(m) != primary]
                if '-luna' in primary:
                    # Adjacent Luna versions can be rejected by the same integrator.
                    other = [m for m in other if '-luna' not in m] or other
                if other:
                    backup = _rank(settings, account, other, role, now)
        if choice:
            ranked.append(choice)
        if backup:
            backups.append(backup[1])
    ranked.sort(key=lambda pair: pair[0], reverse=True)
    # Other models can share the same throttled ACP transport. Don't spend
    # another first-event timeout on it when an approved alternative exists.
    routes = [choice for _, choice in ranked] + backups
    if settings['automatic'] and acp_limited:
        independent = [r for r in routes if r['id'] != 'antigravity']
        if independent:
            return independent
    return routes
