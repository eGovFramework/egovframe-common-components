"""Static numeric subsets only. An unsupported expression must never establish readiness."""
import re

VERSION = r'(?:temurin-|zulu-|v)?[0-9]{1,5}(?:\.[0-9]{1,5}){0,3}(?:\+[0-9.]+)?'
ATOM = re.compile(r'(>=|<=|==|!=|~=|>|<|=|~|\^)?\s*('+VERSION+r')(\.[xX*])?')
ZERO = (0,0,0,0)
END = (100000,0,0,0)


def _parts(value):
    return tuple(map(int,re.findall('[0-9]+',value.split('+')[0])))


def _next(value, width):
    return value[:width-1]+(value[width-1]+1,)+(0,)*(4-width)


def _intersection(first, second):
    return [(max(a,c),min(b,d)) for a,b in first for c,d in second if a < d and c < b]


def ranges(text, ecosystem=''):
    """Return a union of half-open intervals, or None when interpretation is unsafe."""
    if not text or len(text)>64 or not text.isascii():
        return None
    result = []
    for group in text.split('||') if ecosystem=='node' else [text]:
        group = group.strip()
        if not group:
            return None
        intervals = [(ZERO,END)]
        while group:
            match = ATOM.match(group)
            if not match:
                return None
            op,version,wild = match.groups()
            parts = _parts(version)
            width = len(parts)
            low = parts+(0,)*(4-width)
            high = _next(low,width)
            exact = _next(low,4)
            if wild and op not in (None,'==','!=','='):
                return None
            if ecosystem=='python' and op in ('^','~','='):
                return None
            if ecosystem=='node' and (op in ('~=','!=','==') or width>3):
                return None
            if op in ('~','^','~='):
                if op=='~=' and width < 2:
                    return None
                if op=='^':
                    width = next((i+1 for i,v in enumerate(parts) if v),width)
                else:
                    width = width-1 if op=='~=' else min(width,2)
                allowed = [(low,_next(low,width))]
            elif op in ('>','>=','<','<='):
                after = high if ecosystem=='node' and width<3 else exact
                allowed = {'>':[(after,END)],'>=':[(low,END)],'<':[(ZERO,low)],'<=':[(ZERO,after)]}[op]
            else:
                if ecosystem=='python' and op in ('==','!=') and not wild:
                    high = exact
                allowed = [(ZERO,low),(high,END)] if op=='!=' else [(low,high)]
            intervals = _intersection(intervals,allowed)
            tail = group[match.end():]
            if not tail:
                break
            separator = re.match(r'\s*,\s*|\s+',tail)
            if not separator or separator.end()==len(tail):
                return None
            group = tail[separator.end():]
        result.extend(intervals)
    merged = []
    for lo,hi in sorted(result):
        if merged and lo<=merged[-1][1]:
            merged[-1] = (merged[-1][0],max(hi,merged[-1][1]))
        else:
            merged.append((lo,hi))
    return merged


def compare(current, expressions, ecosystem):
    possible = [(ZERO,END)]
    unknown = False
    vendor = ''
    for expression in expressions:
        if ecosystem=='java' and re.fullmatch(VERSION,expression) and '-' in expression:
            required = expression.partition('-')[0]
            if vendor and required!=vendor:
                return 'conflict'
            vendor = required
        allowed = ranges(expression,ecosystem)
        if allowed is None:
            unknown = True
        else:
            possible = _intersection(possible,allowed)
        if not possible:
            return 'conflict'
    if not re.fullmatch(VERSION,current):
        return 'unknown'
    if vendor:
        if '-' not in current:
            unknown = True
        elif not current.startswith(vendor+'-'):
            return 'different'
    parts = _parts(current)
    value = parts+(0,)*(4-len(parts))
    if not any(lo <= value < hi for lo,hi in possible):
        return 'different'
    return 'unknown' if unknown else 'ready'
