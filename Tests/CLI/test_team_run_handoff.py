import concurrent.futures
from contextlib import ExitStack
import json
import os
from pathlib import Path
import sys
import tempfile
import unicodedata
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Sources/CLI'))
import agent_hub
import mobile_resume
import relay
import team_run as team
import team_run_handoff as handoff
import terminal_handoff as terminal


class LocalHandoff(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        root = Path(self.stack.enter_context(tempfile.TemporaryDirectory())).resolve()
        self.project = root/'private-프로젝트'
        self.project.mkdir()
        self.key = 'a'*32
        self.base = dict(head='b'*40, branch='private-branch', changes='private-changes')
        self.inventory = dict(projects=[dict(path=str(self.project), id='project', personalAllowed=True)],
                              spaces=[dict(managed=True, project='project', id='space', agents=[
                                  dict(kind='Claude Code', ticket='private-ticket', state='idle'),
                                  dict(kind='codex', ticket='private-ticket-2', state='done')])])
        self.mobile = dict(active=False, pending=False, generation='none')
        self.rows = {}
        self.settings = dict(enabled=True)
        for obj, key, value in [
                (team, 'ROOT', root/'team'), (relay, 'ROOT', root/'relay'), (relay.w, 'STATE', root/'local/settings'),
                (handoff.herdr_spaces, 'ROOT', root/'spaces'), (handoff.herdr_spaces, 'inventory', lambda:self.inventory),
                (handoff.herdr_spaces, '_sessions', lambda:{}),
                (agent_hub, 'projects', lambda:({str(self.project):'개인'}, '')),
                (handoff.portfolio, 'personal_project', lambda _:True), (relay, 'personal', lambda:None),
                (relay, 'settings', lambda:self.settings), (relay, '_require_access', lambda models:None),
                (relay.model_access, 'checker', lambda target:lambda model:True),
                (relay.model_access, 'PATH', root/'access.json'),
                (mobile_resume, 'barrier', lambda:self.mobile), (handoff.sprint_guard, 'repository', lambda path:(self.base,'')),
                (terminal, 'processes', lambda:self.rows), (handoff, '_caller', lambda session:dict(session=session)),
                (team, 'head', lambda path:self.base['head'])]:
            self.stack.enter_context(patch.object(obj, key, value))
        self.stack.enter_context(patch.dict(os.environ, {'SSH_CONNECTION':''}))
        self.stack.enter_context(patch.object(terminal, 'capture', side_effect=AssertionError('no real terminal or process observation')))
        self.db = relay.Journal(relay.ROOT/'sessions.sqlite3')
        self.sid = self.db.new(str(self.project), 'codex', 'openai-codex/gpt-5')['id']
        self.folder = relay.ROOT/self.sid
        self.folder.mkdir()
        (self.folder/'active').touch()
        info = self.project.stat()
        self.identity = [info.st_dev, info.st_ino]
        self.scope = dict(execution=self.key, identity=self.identity, terminal='ghostty', owner=5555, tty='/dev/ttys044',
                          project=str(self.project), policy=handoff.ops.digest(self.settings), permission='ask',
                          allowed={'openai-codex/gpt-5':'codex'}, baseline=self.base)
        relay.store(self.folder/'scope.json', self.scope)
        self.db.record(self.sid, dict(event='approval', execution=self.key, identity=self.identity, terminal='ghostty'), approved=True)
        self.db.advance(self.sid,self.key,self.key,1,'ready','lead','openai-codex/gpt-5')
        self.body = dict(actor='user', session='one', taskID=self.key, project=str(self.project))

    def finish(self):
        with patch('relay_journal._repository', return_value={}):
            self.db.record(self.sid,dict(event='finish',state='completed'))
        self.db.advance(self.sid,self.key,self.key,2,'closed_success','lead','openai-codex/gpt-5')

    def call(self, phase, **args):
        return team.dispatch('handoff',dict(self.body,phase=phase,**args))

    def plan(self, action='transfer', index=0):
        card = self.call('inspect')
        self.assertIn(action, card['actions'], card['reason'])
        target = card['targets'][index]['id'] if action=='transfer' else ''
        return self.call('plan',action=action,target=target,revision=card['revision'])

    def commit(self, plan):
        return self.call('commit', request=plan['id'], approved=True, revision=plan['revision'])

    def test_registered_alias_returns_only_the_original_handoff(self):
        alias = unicodedata.normalize('NFD', str(self.project))
        if not Path(alias).exists():
            Path(alias).mkdir()
            with self.assertRaisesRegex(ValueError, '등록된'):
                self.call('inspect', project=alias)
            return
        self.finish()
        card = self.call('inspect')
        self.assertEqual(self.call('inspect', project=alias)['revision'], card['revision'])

    def test_race_response_loss_and_owner_revocation(self):
        self.finish()
        first = self.plan()
        self.body['session'] = 'two'
        second = self.plan(index=1)
        def take(pair):
            session, plan = pair
            return team.dispatch('handoff',dict(self.body, phase='commit', session=session, request=plan['id'],
                                                approved=True, revision=plan['revision']))
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            replies = list(pool.map(take, [('one',first), ('two',second)]))
        winners = [r for r in replies if r['result'] != handoff.CHANGED]
        self.assertEqual(len(winners),1)
        winner = winners[0]
        self.body['session'] = 'one' if winner['id']==first['id'] else 'two'
        self.assertEqual(self.call('receipt',request=winner['id']),winner)
        self.assertEqual(self.commit(first if winner['id']==first['id'] else second),winner)
        self.assertEqual(self.call('inspect')['epoch'],1)
        verify = self.plan('verify')
        self.commit(self.plan('revoke'))
        self.assertEqual(self.commit(verify)['result'],handoff.CHANGED)
        self.assertFalse(self.call('inspect')['owner'])
        self.assertIn('transfer',self.call('inspect')['actions'])
        self.commit(self.plan())
        self.commit(self.plan('verify'))
        card = self.call('inspect')
        self.assertEqual(card['confirmed'],'검토 완료')
        self.assertNotIn('release',card['actions'])
        for excluded in ('private-',self.sid,self.scope['tty'],str(self.project)):
            self.assertNotIn(excluded,json.dumps(card,ensure_ascii=False))

    def test_interrupted_history_child_process_and_generation_are_not_completion(self):
        self.finish()
        self.rows[12] = (1,self.scope['tty'])
        self.assertNotIn('transfer',self.call('inspect')['actions'])
        self.rows.clear()
        old = self.plan()
        self.db.advance(self.sid,self.key,'c'*64,1,'tool','worker','openai-codex/gpt-5')
        self.assertEqual(self.commit(old)['result'],handoff.CHANGED)
        self.assertEqual(self.call('inspect')['children'],1)
        self.assertNotIn('transfer',self.call('inspect')['actions'])
        self.db.advance(self.sid,self.key,'c'*64,2,'closed_success','worker','openai-codex/gpt-5')
        self.db.record(self.sid,dict(event='approval', execution='d'*32, identity=self.identity, terminal='ghostty'),approved=True)
        self.assertNotIn('transfer',self.call('inspect')['actions'])
        self.assertEqual(self.db.handoff('d'*32)['generation'],2)

    def test_mobile_revocation_cancel_expiry_old_application_and_policy(self):
        self.finish()
        pending = self.plan()
        self.mobile.update(active=True)
        self.assertNotIn('transfer',self.call('inspect')['actions'])
        self.mobile.update(active=False, generation='revoked')
        self.assertEqual(self.commit(pending)['result'], handoff.CHANGED)
        self.mobile.update(pending=True)
        self.assertNotIn('transfer',self.call('inspect')['actions'])
        self.mobile.update(pending=False)
        cancelled = self.plan()
        self.call('cancel',request=cancelled['id'])
        self.assertEqual(self.commit(cancelled)['result'],'승인 취소')
        expired = self.plan()
        with patch.object(team,'now',return_value=expired['expires']):
            self.assertEqual(self.commit(expired)['result'],handoff.CHANGED)
        old = self.plan()
        self.body['session'] = 'two'
        with self.assertRaises(ValueError):
            self.commit(old)
        self.assertFalse(self.call('inspect')['owner'])
        self.commit(self.plan())
        self.body['session'] = 'three'
        self.assertNotIn('verify',self.call('inspect')['actions'])
        with self.assertRaises(ValueError):
            self.call('inspect',remote='alias')
        with team.transaction() as state:
            team.control(state,'stop',dict(actor='user'))
            team.control(state,'resume',dict(actor='user'))
        self.assertFalse(self.call('inspect')['owner'])

    def test_release_requires_separate_review_matching_surface_and_fresh_mobile_barrier(self):
        surface = dict(identity='surface1', tab='selected', siblings=['other'])
        with relay.lock(self.folder/'active'), patch.object(terminal,'observe',side_effect=lambda *args,**kw:dict(surface)):
            self.commit(self.plan('watch'))
            self.assertNotIn('transfer',self.call('inspect')['actions'])
            self.finish()
            with team.transaction() as state:
                state['handoffs'][self.key].update(holding=True,until=team.now()+600)
            self.commit(self.plan())
            self.assertNotIn('release',self.call('inspect')['actions'])
            self.commit(self.plan('verify'))
            release = self.plan('release')
            surface['identity'] = 'reused'
            self.assertEqual(self.commit(release)['result'],handoff.CHANGED)
            self.assertNotIn('release',self.call('inspect')['actions'])
            surface['identity'] = 'surface1'
            new = self.plan('release')
            self.mobile['generation'] = 'changed'
            self.assertEqual(self.commit(new)['result'],handoff.CHANGED)
            self.assertNotIn('release',self.call('inspect')['actions'])

    def test_only_original_guardian_can_consume_release_and_report_survivors(self):
        surface = dict(identity='surface1', tab='selected', siblings=['other'])
        self.scope['owner'] = os.getpid()
        relay.store(self.folder/'scope.json',self.scope)
        self.stack.enter_context(patch.object(handoff,'_caller',lambda session:dict(session=session,pid=88,birth='start')))
        self.stack.enter_context(patch.object(terminal,'birth',return_value='start'))
        self.stack.enter_context(patch.object(terminal,'observe',return_value=surface))
        self.stack.enter_context(patch.object(terminal,'tabs',return_value=['other']))
        self.stack.enter_context(patch.object(terminal,'empty_input',return_value=True))
        self.stack.enter_context(patch.object(terminal.termios,'tcgetattr',side_effect=lambda fd:[0,0,0,0,0,0,[0]*32]))
        self.stack.enter_context(patch.object(terminal.termios,'tcsetattr'))
        self.stack.enter_context(patch.object(os,'isatty',return_value=True))
        self.stack.enter_context(patch.object(terminal.signal,'pause',side_effect=AssertionError('unexpected manual wait')))
        self.stack.enter_context(patch('builtins.print'))
        requests = []
        def approve(*args):
            self.assertFalse(requests)
            self.commit(self.plan())
            self.commit(self.plan('verify'))
            release = self.plan('release')
            request = self.commit(release)
            self.assertTrue(request['pending'])
            self.assertEqual(self.commit(release),request)
            requests.append(request['id'])
        with relay.lock(self.folder/'active'), patch.object(terminal.select,'select',side_effect=approve):
            self.commit(self.plan('watch'))
            self.finish()
            handoff.after_exit(self.db,self.sid,self.scope,self.base)
        result = self.call('receipt',request=requests[0])
        self.assertFalse(result['pending'])
        self.assertEqual(result['before'],['selected','other'])
        self.assertEqual(result['after'],['other'])
        self.assertNotIn('release',self.call('inspect')['actions'])

    def test_team_result_cannot_bypass_transfer_or_apply_after_evidence_change(self):
        self.body['runID'] = 'c'*32
        folder = team.ROOT/self.body['runID']/(self.key+'-1')
        (folder/'tree').mkdir(parents=True)
        (folder/'review').mkdir()
        for path in ('tree/file','report.txt','review/input','review/output','review/evidence'):
            (folder/path).write_text('private-result')
        started = team.now()
        task = dict(taskID=self.key, owner='worker', generation=2, leaseUntil=0, status='review', check='검사',
                    path='file', kind='diagnose', reviewer='하루', tree=str(folder/'tree'), attempt=1,
                    cost=1, inputDigest=team.digest((folder/'review/input').read_bytes()), last=started,
                    reason='검토 대기', session='', eventSequence=0)
        task['artifactDigest'] = team.artifact(folder, task)
        run = dict(runID=self.body['runID'], project=str(self.project),identity=self.identity,mode='auto',baseSHA=self.base['head'],
                   tasks=[task],created=started,start=started,expires=started+600,approved=True,day=team.time.strftime('%Y-%m-%d'),
                   device=team.machine(),revision='d'*32,spent=1,budget=3,dailySpent=1,daily=2,reserve=1,alerts=False,
                   model='local',slots=4,concurrent=1,rate=1,retry=0,sprint='',conflicts=0,retryCost=0,cancelled=0)
        queue = dict(id='queue',owner='team',revision='e'*32,last=0,legacyLast=0,active=False,conflict=False,listed=False)
        with team.transaction() as state:
            state.update(runs=[run], schedules={'queue':queue})
        self.commit(self.plan())
        with team.transaction() as state:
            with self.assertRaises(ValueError):
                team.control(state,'accept',dict(self.body,revision=run['revision'],generation=2))
        approve = self.plan('verify')
        (folder/'report.txt').write_text('changed')
        self.assertEqual(self.commit(approve)['result'],handoff.CHANGED)
        with team.transaction() as state:
            self.assertEqual(state['runs'][0]['tasks'][0]['status'],'review')
        (folder/'report.txt').write_text('private-result')
        self.commit(self.plan('verify'))
        with team.transaction() as state:
            self.assertEqual(state['runs'][0]['tasks'][0]['status'],'done')


class GhosttyProof(unittest.TestCase):
    def test_split_detached_child_and_tty_or_device_mismatch_are_manual(self):
        scope = dict(terminal='ghostty',execution='x',owner=902,tty='/dev/ttys009')
        rows = {902:(400,scope['tty'])}
        listing = 'W|T|S|/dev/ttys009|902'
        def capture(*args):
            if args[0] == '/usr/bin/osascript':
                self.assertFalse(args[-1])
                return listing
            return str(relay.TERMINALS['ghostty']) if args[-1]=='comm=' else 'birth'
        with patch.object(terminal,'capture',side_effect=capture):
            proof = terminal.observe(scope,rows,idle=True)
            self.assertEqual(proof['siblings'],[])
            with self.assertRaises(ValueError):
                terminal.observe(scope,dict(rows,other=(902,'/dev/??')),idle=True)
            with self.assertRaises(ValueError):
                terminal.observe(scope,{902:(400,'/dev/ttys010')},idle=True)
            self.assertNotEqual(terminal.observe(scope,{902:(401,scope['tty'])})['identity'],proof['identity'])
            listing += '\nW|T|X|/dev/ttys010|903'
            with self.assertRaises(ValueError):
                terminal.observe(scope,rows,idle=True)

    def test_partial_input_is_not_empty_or_consumed(self):
        scope = dict(tty='/dev/ttys009',owner=os.getpid())
        with patch.object(os,'isatty',return_value=True), patch.object(os,'ttyname',return_value=scope['tty']), \
             patch.object(os,'tcgetpgrp',return_value=os.getpgrp()), patch.object(terminal.termios,'tcgetattr',return_value=[0]*4), \
             patch.object(terminal.select,'select',return_value=([0],[],[])):
            self.assertFalse(terminal.empty_input(scope))
