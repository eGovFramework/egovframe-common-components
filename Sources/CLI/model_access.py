"""Per-selector ceilings shared by UI catalogs and final dispatch checks."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re

from runtime import unique_object

PATH = Path.home() / 'Library/Application Support/MARU WorkBench/model-access.json'
AREAS = ('public', 'knowledge', 'expert', 'sprint', 'collaboration')
PUBLIC = ('public',)
_MARKER = re.compile(r'contribut(?:or|ion)|(?:^|[^a-z0-9])free(?:$|[^a-z0-9])|무료|\(c\)$', re.I)


def restricted(selector, label=''):
    return bool(_MARKER.search(selector) or _MARKER.search(label or ''))


def valid(selector):
    return isinstance(selector, str) and len(selector) <= 512 and bool(re.fullmatch(r'[\w.-]+/[\w][\w./:+-]*', selector))


def _validate(selector, rule):
    if not valid(selector) or not isinstance(rule, dict) or set(rule) != {'publicOnly', 'areas'}:
        raise ValueError('Invalid model access rule')
    only, areas = rule['publicOnly'], rule['areas']
    if (type(only) is not bool or not isinstance(areas, list) or len(areas) > len(AREAS)
            or any(area not in (PUBLIC if only else AREAS) for area in areas) or len(set(areas)) != len(areas)):
        raise ValueError('Invalid model access areas')


def load():
    try:
        with os.fdopen(os.open(PATH, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as f:
            data = json.load(f, object_pairs_hook=unique_object)
    except FileNotFoundError:
        return {}
    if (not isinstance(data, dict) or type(data.get('version')) is not int or data['version'] != 1
            or not isinstance(data.get('rules'), dict)):
        raise ValueError('Invalid model access settings')
    for selector, rule in data['rules'].items():
        _validate(selector, rule)
    return data['rules']


def effective(rules, selector, forced=False):
    rule = rules.get(selector, {})
    only = forced or restricted(selector) or rule.get('publicOnly', False)
    ceiling = PUBLIC if only else AREAS
    return dict(publicOnly=only, areas=[area for area in ceiling if area in rule.get('areas', ceiling)])


def checker(area):
    try:
        rules = load()
    except (ValueError, OSError, RecursionError):
        return lambda selector: False
    def allowed(selector):
        return valid(selector) and area in effective(rules, selector)['areas']
    return allowed


def permits(selector, area):
    return checker(area)(selector)


def revision(rules):
    return hashlib.sha256(json.dumps(rules, sort_keys=True).encode()).hexdigest()


def save(selector, rule, expected, forced=False):
    import ops
    _validate(selector, rule)
    if (forced or restricted(selector)) and not rule['publicOnly']:
        raise ValueError('Public-only model')
    PATH.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with os.fdopen(os.open(PATH.with_suffix('.lock'), os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600), 'w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        rules = load()
        if revision(rules) != expected:
            raise ValueError('Stale settings')
        rules[selector] = rule
        ops.save(PATH, dict(version=1, rules=rules))
        return rules
