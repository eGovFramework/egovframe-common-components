"""One local work sheet review session. Closing the pipe discards its plans."""
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import sys

if __name__ == '__main__':
    # Never expose exception text, request contents or local paths, including
    # when an incomplete bundle fails to import one of the handlers.
    sys.excepthook = lambda *_: os.write(2, b'SHEET_HANDLER_FAILED\n')
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from sheet_common import SheetError, new_id, ticks, valid_id
import sheet_inspect
import sheet_runs


MAX_FRAME = 1_048_576
TTL = 300
REVISION = re.compile(r'sha256:[0-9a-f]{64}')
ACTIONS = {code: action for action, codes in {
    'repair': ('BAD_REQUEST', 'UNSUPPORTED_VERB', 'UNSUPPORTED_VERSION', 'CONTRACT_MISMATCH'),
    'select': ('OUT_OF_SCOPE', 'ACCESS_DENIED', 'SELECTION_CHANGED'),
    'inspect': ('TARGET_CHANGED', 'NOT_READY', 'PLAN_INVALID', 'APPROVAL_EXPIRED', 'SESSION_LOST'),
    'status': ('RUN_BUSY', 'PLAN_CONSUMED', 'RUN_ID_CONFLICT'),
    'active': ('RUN_NOT_FOUND',),
    'recover': ('STORE_BUSY', 'STORE_UNAVAILABLE', 'STORE_CORRUPT', 'SCHEMA_INCOMPATIBLE', 'COMMIT_UNCERTAIN'),
}.items() for code in codes}


def _validate(verb, fields):
    if not isinstance(fields, dict):
        raise SheetError('BAD_REQUEST')
    if verb == 'inspect':
        if fields.get('mode') == 'inventory':
            required = {'mode', 'root'}
        elif fields.get('mode') == 'prepare':
            required = {'mode', 'projectPath', 'modulePath', 'selectionId'}
        else:
            raise SheetError('BAD_REQUEST')
    elif verb == 'plan':
        required = {'selectionId', 'targetRevision'}
    elif verb == 'execute':
        required = {'selectionId', 'targetRevision', 'planId', 'runId', 'confirmation'}
        if fields.get('confirmation') != 'runOnce':
            raise SheetError('BAD_REQUEST')
    elif verb in ('status', 'cancel'):
        if verb == 'status' and fields.keys() == {'active'} and fields['active'] is True:
            return
        required = {'runId'}
    else:
        raise SheetError('UNSUPPORTED_VERB')
    # The only containers in a valid request are the envelope and the input
    # object. Reject nested values before consulting the filesystem or store.
    if fields.keys() != required:
        raise SheetError('BAD_REQUEST')
    for key, value in fields.items():
        if not isinstance(value, str) or not value or re.search(r'[\ud800-\udfff]', value):
            raise SheetError('BAD_REQUEST')
        if key.endswith('Id') and not valid_id(value):
            raise SheetError('BAD_REQUEST')
        if key == 'targetRevision' and not REVISION.fullmatch(value):
            raise SheetError('BAD_REQUEST')


def _identity(item):
    return item['projectId'], item['moduleId']


@dataclass
class Review:
    paths: tuple
    preparation: dict
    plan: dict = None
    issued: float = 0

    def recheck(self, fields):
        original = self.preparation
        if fields['selectionId'] != original['selectionId']:
            raise SheetError('SELECTION_CHANGED')
        if original['readiness'] != 'ready':
            raise SheetError('NOT_READY')
        if (fields['targetRevision'] != original['targetRevision']
                or sheet_inspect.identity(*self.paths) != _identity(original)):
            raise SheetError('TARGET_CHANGED')
        current = sheet_inspect.prepare(*self.paths, original['selectionId'])
        if any(current[k] != original[k] for k in ('projectId', 'moduleId', 'targetRevision', 'readiness', 'checks')):
            raise SheetError('TARGET_CHANGED')
        return sheet_inspect.command(*self.paths)

    def issue(self, fields, clock):
        command = self.recheck(fields)
        self.plan = {**fields, 'planId': new_id(), 'adapter': 'python.unittest/1', **command,
                     'evidence': [item['key'] for item in self.preparation['checks']],
                     'effects': ['runsProjectCode', 'mayWriteFiles', 'mayUseNetwork'],
                     'approvalTtlSeconds': TTL, 'timeoutSeconds': 300}
        self.issued = clock()
        return self.plan

    def approve(self, fields, clock):
        if not self.plan or fields['planId'] != self.plan['planId']:
            raise SheetError('PLAN_INVALID')
        expires = self.issued + TTL
        if not self.issued <= clock() < expires:
            raise SheetError('APPROVAL_EXPIRED')
        command = self.recheck(fields)
        if any(value != self.plan[key] for key, value in command.items()):
            raise SheetError('TARGET_CHANGED')
        if not self.issued <= clock() < expires:
            raise SheetError('APPROVAL_EXPIRED')
        return sheet_runs.submit({'runId': fields['runId'], 'plan': self.plan, 'expires': expires,
                                  'projectId': self.preparation['projectId'], 'moduleId': self.preparation['moduleId'],
                                  'projectPath': self.paths[0], 'modulePath': self.paths[1]})


class Session:
    def __init__(self, clock=ticks):
        self.clock = clock
        self.candidates = None  # Direct folder selection is permitted only without an inventory.
        self.review = None
        self.accepted = {}

    def dispatch(self, verb, fields):
        _validate(verb, fields)
        if verb == 'status':
            return {'run': sheet_runs.status(fields.get('runId'))}
        if verb == 'cancel':
            return {'run': sheet_runs.cancel(fields['runId'])}
        if verb == 'execute':
            binding = fields['runId'], fields['selectionId'], fields['targetRevision']
            accepted = self.accepted.get(fields['planId'])
            if accepted:
                if accepted != binding:
                    raise SheetError('PLAN_CONSUMED', accepted[0])
                return {'run': sheet_runs.status(accepted[0])}

        # A new inspection, failed review or attempted approval cannot leave a
        # previous review usable. The ledger commits actual consumption and reservation.
        review, self.review = self.review, None
        if verb == 'inspect':
            if fields['mode'] == 'inventory':
                self.candidates = {}
                result = sheet_inspect.inventory(fields['root'])
                self.candidates = {(c['projectPath'], c['modulePath']): _identity(c) for c in result['candidates']}
                return result
            paths = fields['projectPath'], fields['modulePath']
            selection = fields['selectionId']
            expected = None
            if self.candidates is not None:
                if paths not in self.candidates:
                    raise SheetError('OUT_OF_SCOPE')
                expected = self.candidates[paths]
            if review and selection == review.preparation['selectionId']:
                if paths != review.paths:
                    raise SheetError('SELECTION_CHANGED')
                expected = _identity(review.preparation)
            if expected and sheet_inspect.identity(*paths) != expected:
                raise SheetError('SELECTION_CHANGED')
            result = sheet_inspect.prepare(*paths, selection)
            if expected and _identity(result) != expected:
                raise SheetError('SELECTION_CHANGED')
            result['latestRunId'] = sheet_runs.latest(*_identity(result))
            self.review = Review(paths, result)
            return result
        if not review:
            raise SheetError('SESSION_LOST')
        if verb == 'plan':
            result = review.issue(fields, self.clock)
            self.review = review
            return result
        run = review.approve(fields, self.clock)
        self.accepted[fields['planId']] = binding
        return {'run': run}


def _unique(pairs):
    obj = dict(pairs)
    if len(pairs) != len(obj):
        raise ValueError
    return obj


def _frame(line):
    if len(line) > MAX_FRAME + 1 or not line.endswith(b'\n') or b'\r' in line:
        raise ValueError
    # No null, fractional, nonfinite or large numeric value is a valid v1
    # input. Preserve the correlation key for a rejection where possible.
    request = json.loads(line.decode('utf-8'), object_pairs_hook=_unique,
                         parse_int=lambda s: int(s) if len(s) <= 10 else None,
                         parse_float=lambda _: None, parse_constant=lambda _: None)
    if (not isinstance(request, dict) or not valid_id(request.get('requestId'))
            or not isinstance(request.get('verb'), str) or not re.fullmatch('[a-z]{1,32}', request['verb'])):
        raise ValueError
    return request


def _respond(session, request):
    verb = request['verb']
    envelope = {'v': 1, 'requestId': request['requestId'], 'verb': verb}
    try:
        if request.keys() != {'v', 'requestId', 'verb', 'input'} or type(request['v']) is not int:
            raise SheetError('BAD_REQUEST')
        if request['v'] != 1:
            raise SheetError('UNSUPPORTED_VERSION')
        data = session.dispatch(verb, request['input'])
        return {**envelope, 'ok': True, 'data': data}
    except SheetError as exc:
        code = exc.code if exc.code in ACTIONS else 'CONTRACT_MISMATCH'
        error = {'code': code, 'action': ACTIONS[code]}
        if error['action'] == 'status' and valid_id(exc.run_id):
            error['runId'] = exc.run_id
        return {**envelope, 'ok': False, 'error': error}


def serve():
    if sys.argv[1:] != ['--ipc', '1']:
        return 2
    session = Session()
    while True:
        line = sys.stdin.buffer.readline(MAX_FRAME + 2)
        if not line:
            return 0
        try:
            request = _frame(line)
        except (ValueError, RecursionError):
            return 2
        response = _respond(session, request)
        payload = json.dumps(response, ensure_ascii=False, allow_nan=False, separators=(',', ':')).encode('utf-8')
        if len(payload) > MAX_FRAME:
            return 1
        remaining = memoryview(payload + b'\n')
        while remaining:
            remaining = remaining[os.write(1, remaining):]
        if not response['ok'] and response['error']['action'] == 'repair':
            return 2


if __name__ == '__main__':
    sys.exit(serve())
