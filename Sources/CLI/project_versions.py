"""Static numeric subsets only. An unsupported expression must never establish readiness."""
import re

VERSION = r'(?:temurin-|zulu-|v)?[0-9]{1,5}(?:\.[0-9]{1,5}){0,3}(?:\+[0-9]+(?:\.[0-9]+)*(?:\.LTS)?)?'
ATOM = re.compile(r'(>=|<=|==|!=|~=|>|<|=|~|\^)?\s*('+VERSION+r')(\.[xX*])?')
NODE_NUM = r'v?([0-9]{1,5}(?:\.[0-9]{1,5}){0,2})'
NODE_HYPHEN = re.compile(NODE_NUM+r'\s+-\s+'+NODE_NUM)
ZERO = (0,0,0,0)
END = (100000,0,0,0)


def _parts(value):
    return tuple(map(int,re.findall('[0-9]+',value.split('+')[0])))


def _padded(value):
    """True when any numeric component has a leading zero (e.g. 018, 3.011)."""
    return re.search(r'(?:^|[^0-9])0[0-9]', re.sub(r'^[A-Za-z-]+','',value.split('+')[0])) is not None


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
        if ecosystem=='node':
            hyphen = NODE_HYPHEN.fullmatch(group)
            if hyphen:
                if _padded(hyphen.group(1)) or _padded(hyphen.group(2)):
                    return None
                first = tuple(map(int,hyphen.group(1).split('.')))
                last = tuple(map(int,hyphen.group(2).split('.')))
                low = first+(0,)*(4-len(first))
                top = last+(0,)*(4-len(last))
                high = _next(top,len(last)) if len(last)<3 else _next(top,4)
                result.extend([(low,high)] if low<high else [])
                continue
        while group:
            match = ATOM.match(group)
            if not match:
                return None
            op,version,wild = match.groups()
            if version.endswith('.LTS') and ecosystem!='java':
                return None
            # A Java build is a complete installation pin, not an ordered range.
            if ecosystem=='java' and '+' in version and version!=text.strip():
                return None
            if ecosystem in ('node','python') and ('+' in version or not version[0].isdigit() and version[0]!='v'):
                return None
            if ecosystem in ('node','python') and _padded(version):
                return None
            if ecosystem=='python':
                if wild and wild[1]!='*':
                    return None
                # A pin file may hold a bare version ("3.11"); it is only valid as the whole expression.
                if op is None and (wild or not version[0].isdigit() or match.end()!=len(group)
                                   or group!=text.strip()):
                    return None
            parts = _parts(version)
            width = len(parts)
            low = parts+(0,)*(4-width)
            high = _next(low,width)
            exact = _next(low,4)
            if wild and op not in (None,'==','!=','='):
                return None
            if ecosystem=='node' and wild and width>=3:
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
            pattern = {'python':r'\s*,\s*','node':r'\s+'}.get(ecosystem,r'\s*,\s*|\s+')
            separator = re.match(pattern,tail)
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
    java_pin = ''
    for expression in expressions:
        if ecosystem=='java':
            named = set(re.findall(r'\b(temurin|zulu)-[0-9]',expression))
            if len(named)>1 or (named and vendor and vendor not in named):
                return 'conflict'
            if named:
                vendor = next(iter(named))
        allowed = ranges(expression,ecosystem)
        if allowed is None:
            unknown = True
        else:
            if ecosystem=='java' and '+' in expression:
                pin = expression.strip().split('-',1)[-1]
                if java_pin and java_pin!=pin:
                    return 'conflict'
                java_pin = pin
            possible = _intersection(possible,allowed)
        if not possible:
            return 'conflict'
    if not re.fullmatch(VERSION,current):
        return 'unknown'
    if ecosystem!='java' and (re.match(r'(?:temurin|zulu)-',current) or current.endswith('.LTS')):
        return 'unknown'
    if ecosystem in ('node','python') and _padded(current):
        return 'unknown'
    if ecosystem=='node' and len(_parts(current))>3:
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
    if java_pin and current.split('-',1)[-1]!=java_pin:
        return 'different' if '+' in current else 'unknown'
    return 'unknown' if unknown else 'ready'
