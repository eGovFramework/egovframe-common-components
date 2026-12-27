"""Read-only runtime telemetry. Never infer counts from model names or prompts."""
import math
import re

import splash_parameters


_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:/-]{0,159}")
_MAX = (1 << 63) - 1


def _object(value):
    return value if isinstance(value, dict) else {}


def _id(value):
    if isinstance(value, str) and _ID.fullmatch(value):
        return value


def model_identities(items):
    """Map each ID to its provider and Splash root; conflicting rows stay ambiguous."""
    identities = {}
    for item in items:
        item = _object(item)
        model = _id(item.get('id'))
        if not model:
            continue
        owner = item.get('owned_by')
        owner = owner.lower() if isinstance(owner, str) and len(owner) <= 32 else ''
        root = _id(item.get('root', model)) if owner == 'splash' else None
        identity = owner, root
        if identities.setdefault(model, identity) != identity:
            identities[model] = None
    return identities


def splash_group(identities, model):
    identity = identities.get(model)
    if identity and identity[0] == 'splash' and identities.get(identity[1]) == identity:
        return identity


def _positive(value):
    if type(value) is int and 0 < value <= _MAX:
        return value


def _parameters(value):
    if _positive(value):
        for scale, suffix in ((10**12, 'T'), (10**9, 'B'), (10**6, 'M')):
            if value >= scale:
                return f'{value / scale:.4g}{suffix}'
        return str(value)
    if isinstance(value, str) and re.fullmatch(r'(?:[1-9]\d{0,2}x)?\d{1,6}(?:\.\d{1,4})? ?[KMBT]', value, re.ASCII | re.I):
        return value


def _quant(value):
    if isinstance(value, dict):
        value = value.get('name')
    if isinstance(value, str) and re.fullmatch(
            r'(?:(?:UD-)?(?:I?Q|TQ|BF|FP?|INT|MXFP)\d{1,2}|AWQ|GPTQ|MLX|\d{1,2}-?bit)(?:[_.-][a-z0-9]{1,6}){0,3}',
            value, re.ASCII | re.I):
        return value


def _llama_quant(ftype):
    if not isinstance(ftype, str) or len(ftype) > 48:
        return None
    name, separator, size = ftype.partition(' - ')
    if separator:
        suffix = {'Small': 'S', 'Medium': 'M', 'Large': 'L'}.get(size)
        if not suffix:
            return None
        name += '_' + suffix
    return _quant(name)


def _update(result, model, source, **fields):
    values = {key: value for key, value in fields.items() if value is not None}
    if values:
        result.setdefault(model, {}).update(values, source=source)


def _ollama(result, models, rows, get):
    seen = set()
    complete = True
    for row in rows:
        row = _object(row)
        model = _id(row.get('name')) or _id(row.get('model'))
        if not model:
            complete = False
        elif model in models:
            seen.add(model)
            details = _object(row.get('details'))
            _update(result, model, 'Ollama', loaded=True, memory=_positive(row.get('size')),
                    context=_positive(row.get('context_length')),
                    parameters=_parameters(details.get('parameter_size')),
                    quantization=_quant(details.get('quantization_level')))
    if complete:
        cold = models - seen
        for model in cold:
            _update(result, model, 'Ollama', loaded=False)
        if cold:
            tags = _object(get('/api/tags')).get('models')
            for tag in tags if isinstance(tags, list) else ():
                tag = _object(tag)
                model = _id(tag.get('name')) or _id(tag.get('model'))
                if model in cold:
                    details = _object(tag.get('details'))
                    _update(result, model, 'Ollama', disk=_positive(tag.get('size')),
                            parameters=_parameters(details.get('parameter_size')),
                            quantization=_quant(details.get('quantization_level')))


def _counter(value):
    if type(value) is int and 0 <= value <= _MAX:
        return value


def _splash(result, models, identities, status, base):
    # Splash may announce an alias first. /status always names the loaded
    # model; only IDs in its explicit /v1/models root group share the engine.
    model = _id(_object(status.get('instance')).get('model'))
    group = splash_group(identities, model)
    if not group or not any(identities.get(name) == group for name in models):
        return
    if _object(status.get('transport')).get('status_stale') is True:
        return

    metrics = _object(status.get('metrics'))
    tps = metrics.get('decode_tokens_per_second')
    if type(tps) not in (int, float) or not 0 <= tps <= _MAX:
        tps = None
    released = _object(status.get('weights')).get('released')
    active = status.get('active_requests')
    # owner/repo:VARIANT selects a GGUF. KV quantization describes the cache,
    # not the weights, and neither weight bytes nor a name give a param count.
    repo, _, variant = model.partition(':')
    quant = _quant(variant) if repo.count('/') == 1 else None
    params = splash_parameters.lookup(model) if base == 'http://127.0.0.1:8000/v1' else None
    for name in models:
        if identities.get(name) == group:
            _update(result, name, 'Splash', loaded=not released if type(released) is bool else None,
                    parameters=_parameters(params), quantization=quant,
                    memory=_positive(_object(status.get('memory_actual')).get('current_bytes')),
                    active=len(active) if isinstance(active, list) else None,
                    input=_counter(_object(status.get('cache')).get('prompt_tokens')),
                    output=_counter(metrics.get('decode_output_tokens')), tps=tps)


def _studio(result, models, rows):
    for row in rows:
        row = _object(row)
        key = _id(row.get('key')) or _id(row.get('id'))
        params = _parameters(row.get('params_string'))
        quant = _quant(row.get('quantization'))
        context = _positive(row.get('loaded_context_length')) or _positive(row.get('max_context_length'))
        state = row.get('state')
        loaded = state == 'loaded' if state in ('loaded', 'not-loaded') else None
        instances = row.get('loaded_instances')
        aliases = []
        if isinstance(instances, list):
            loaded = False if not instances else None
            for instance in instances:
                instance = _object(instance)
                alias = _id(instance.get('id'))
                if not alias:
                    continue
                loaded = True
                length = _positive(_object(instance.get('config')).get('context_length'))
                if len(instances) == 1 and length:
                    context = length
                if key in models and alias != key and alias not in aliases and len(aliases) < 512:
                    aliases.append(alias)
                if alias in models and (alias != key or len(instances) > 1):
                    _update(result, alias, 'LM Studio', loaded=True, context=length or context,
                            original=key if alias != key else None, parameters=params, quantization=quant)
        if key in models:
            _update(result, key, 'LM Studio', aliases=aliases or None, disk=_positive(row.get('size_bytes')))
            if not result.get(key, {}).get('loaded'):
                _update(result, key, 'LM Studio', loaded=loaded, context=context,
                        parameters=params, quantization=quant)


_SERIES = {
    'llamacpp:prompt_tokens_total': 'input',
    'llamacpp:tokens_predicted_total': 'output',
    'llamacpp:predicted_tokens_seconds': 'tps',
    'llamacpp:requests_processing': 'active',
    'vllm:prompt_tokens_total': 'input',
    'vllm:generation_tokens_total': 'output',
    'vllm:avg_generation_throughput_toks_per_s': 'tps',
    'vllm:num_requests_running': 'active',
}
_SAMPLE = re.compile(r'([a-z_:]+)(?:\{(.*)\})?\s+([0-9.eE+-]{1,40})(?:\s+\d+)?')
_LABEL = re.compile(r'\s*([a-zA-Z_]\w*)="((?:[^"\\]|\\.)*)"\s*(?:,|$)', re.ASCII)


def _scope(labels, single):
    model = None
    pos = 0
    while labels and pos < len(labels):
        match = _LABEL.match(labels, pos)
        if not match:
            return None
        name, value = match.groups()
        if name in ('model_name', 'model', 'model_id'):
            if not _id(value) or (model and value != model):
                return None
            model = value
        pos = match.end()
    return model or single


def _prometheus(result, models, single, text):
    if not isinstance(text, str) or len(text) > 2**20:
        return
    totals = {}
    for line in text.splitlines():
        if not line.startswith(('llamacpp:', 'vllm:')) or len(line) > 2048:
            continue
        match = _SAMPLE.fullmatch(line)
        if not match:
            continue
        name, labels, raw = match.groups()
        field = _SERIES.get(name)
        if not field:
            continue
        model = _scope(labels, single)
        if model not in models:
            continue
        try:
            value = int(raw) if raw.isdecimal() else float(raw)
        except ValueError:
            continue
        if not math.isfinite(value) or not 0 <= value <= _MAX:
            continue
        if field != 'tps':
            if int(value) != value:
                continue
            value = int(value)
        # vLLM publishes separate counters per engine and prompt source.
        key = model, name
        totals[key] = totals.get(key, 0) + value
    for (model, name), value in totals.items():
        if value <= _MAX:
            source = 'vLLM' if name.startswith('vllm:') else 'llama.cpp'
            _update(result, model, source, **{_SERIES[name]: value})


def collect(models, items, get, *, base=None):
    """Return telemetry for requested IDs only; items is the full /v1/models data."""
    models = {model for model in models if _id(model)}
    if not models:
        return {}
    result = {}
    owners = set()
    identities = model_identities(items)
    llama = False
    for item in items:
        item = _object(item)
        owner = item.get('owned_by')
        if isinstance(owner, str) and len(owner) <= 32:
            owners.add(owner.lower())
        model = _id(item.get('id'))
        if model not in models or not identities.get(model):
            continue
        meta = _object(item.get('meta'))
        llama |= bool(_positive(meta.get('n_params')))
        source = 'llama.cpp' if 'n_params' in meta else 'OpenAI API'
        _update(result, model, 'Splash' if identities[model][0] == 'splash' else source,
                parameters=_parameters(meta.get('n_params')) or _parameters(item.get('parameters')),
                context=_positive(item.get('max_model_len')) or _positive(meta.get('n_ctx'))
                or _positive(item.get('context_length')) or _positive(meta.get('n_ctx_train')),
                quantization=_quant(meta.get('quantization')) or _quant(item.get('quantization'))
                or _llama_quant(meta.get('ftype')))

    if 'splash' in owners:
        if any(splash_group(identities, model) for model in models):
            _splash(result, models, identities, _object(get('/status')), base)
        return result

    # Identify known backends without probing unrelated routes. Generic OpenAI
    # owners are inconclusive, so stop at the first recognized native response.
    if not llama and not owners.intersection(('llamacpp', 'llama.cpp', 'vllm')):
        if not owners.intersection(('lmstudio', 'lm studio', 'system')):
            rows = _object(get('/api/ps')).get('models')
            if isinstance(rows, list):
                _ollama(result, models, rows, get)
                return result
            if 'ollama' in owners:
                return result
        rows = _object(get('/api/v1/models')).get('models')
        if not isinstance(rows, list):
            rows = _object(get('/api/v0/models')).get('data')
        if isinstance(rows, list):
            _studio(result, models, rows)
            return result
    single = _id(_object(items[0]).get('id')) if len(items) == 1 else None
    _prometheus(result, models, single, get('/metrics'))
    return result
