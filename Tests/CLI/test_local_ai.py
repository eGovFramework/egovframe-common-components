import json
import unittest
from unittest.mock import patch
from pathlib import Path
from tempfile import TemporaryDirectory
import local_ai as ai


class Endpoints(unittest.TestCase):
    def setUp(self):
        temp=TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home=Path(temp.name)
        for target,attr,value in [(ai,'HOME',self.home),(ai.network,'read_profile',lambda:('personal',{'valid':True}))]:
            p=patch.object(target,attr,value)
            p.start()
            self.addCleanup(p.stop)

    def test_cloud_guard_requires_valid_development_policy(self):
        self.assertTrue(ai.main(['gateway-guard']))
        for policy in [('public', {'valid': True}), ('si', {'valid': True}), ('personal', {'unconfigured': True})]:
            with patch.object(ai.network, 'read_profile', return_value=policy), self.assertRaises(ValueError):
                ai.main(['gateway-guard'])

    def test_environment_inventory_separates_tunnel_and_does_not_contact_servers(self):
        bases=[ai.address(value) for value in ('localhost','127.0.0.1:18765','100.80.1.2')]
        providers={ai.provider(base):ai.entry(base,['vendor/a','vendor/b'],True) for base in bases}
        providers['third-party']={'apiKey':'never-export','baseUrl':bases[2]}
        with patch.object(ai,'catalog',return_value=('',{'providers':providers})), patch.object(ai,'listing') as listing, patch.object(ai,'key') as key:
            rows=ai.main(['environments'])
            from studio import Page
            page=Page('fleet')
            ai.panel(page)
            self.assertEqual([row['environment'] for row in page.rows],['local','remote','remote'])
            self.assertEqual(ai.transport('https://127.0.0.1:18765/v1'),'tunnel')
            listing.assert_not_called()
            key.assert_not_called()
            self.assertEqual(rows,[dict(base=base,transport=kind,models=['vendor/a','vendor/b'])
                                   for base,kind in zip(bases,('loopback','tunnel','tailscale'))])
            with patch.object(ai,'check',return_value=dict(device='test',auth=True,models=['vendor/a'])) as check:
                self.assertEqual(ai.main(['inspect',bases[2]])['models'],['vendor/a'])
                del providers[ai.provider(bases[2])]
                with self.assertRaisesRegex(ValueError,'등록'):
                    ai.main(['inspect',bases[2]])
                check.assert_called_once_with(bases[2],inspect_models=['vendor/a','vendor/b'])

    def test_saved_model_ids_are_filtered_without_rewriting_mixed_or_custom_providers(self):
        from studio import Page
        base, peer, invalid, custom = [ai.address('localhost:'+str(port)) for port in range(8099,8103)]
        good = ['org/Qwen:35b', 'b'*160]
        bad = [None, False, 42, {}, ['not-an-id'], '', ' ', '!bad', 'a\nb', 'x'*161]
        mixed = ai.entry(base,[good[0],*bad,good[1]],False)
        providers = {ai.provider(base):mixed, ai.provider(peer):ai.entry(peer,['demo'],True,legacy=True),
                     ai.provider(invalid):ai.entry(invalid,bad,False),
                     ai.provider(custom):dict(ai.entry(custom,['other'],True),apiKey='not-managed')}
        path = self.home/'.omp/agent/models.yml'
        path.parent.mkdir(parents=True)
        original = json.dumps(dict(providers=providers))
        path.write_text(original)
        with patch.object(ai,'listing') as listing, patch.object(ai,'key') as key:
            self.assertEqual(ai.main(['environments']),[dict(base=base,transport='loopback',models=good),
                                                       dict(base=peer,transport='loopback',models=['demo'])])
            self.assertEqual(ai.registered(base),good)
            self.assertEqual(ai.registered(invalid),[])
            page = Page('fleet')
            ai.panel(page)
            self.assertEqual([r['environment'] for r in page.rows],['local','local'])
            self.assertEqual(set(page.actions),{'unlink-'+ai.provider(peer)})
            with self.assertRaisesRegex(ValueError,'등록'):
                ai.main(['inspect',invalid])
            with self.assertRaisesRegex(ValueError,'등록'):
                ai.main(['benchmark',base,'!bad'])
            with self.assertRaisesRegex(ValueError,'추가'):
                ai.open_model(base,None,False)
            listing.assert_not_called()
            key.assert_not_called()
        with patch.object(ai,'check',return_value=dict(base=base,models=['new'],auth=False)):
            with self.assertRaisesRegex(ValueError,'보호'):
                ai.register(base,'new',False)
        with self.assertRaisesRegex(ValueError,'변경'):
            ai.remove(ai.provider(base),original)
        self.assertEqual(path.read_text(),original)

    def test_status_and_three_bounded_requests_use_only_the_selected_registration(self):
        base=ai.address('localhost')
        providers={ai.provider(base):ai.entry(base,['demo'],False)}
        reply=dict(choices=[dict(message=dict(content='private'))],usage=dict(prompt_tokens=10,completion_tokens=40),
                   timings=dict(predicted_per_second=28.5))
        def response(body):
            from unittest.mock import Mock
            return Mock(status=200,read=Mock(return_value=json.dumps(body).encode()))
        listing=response(dict(data=[dict(id='demo',owned_by='ollama'),dict(id='unregistered')]))
        with patch.object(ai,'catalog',return_value=('',{'providers':providers})), \
             patch.object(ai,'HTTPConnection') as client, patch.object(ai,'monotonic',side_effect=[0,2,2,6,6,7]):
            conn=client.return_value
            conn.getresponse.side_effect=[listing,response(dict(models=[dict(name='demo',size=4000)])),listing,
                                          response(reply),response(dict(choices=reply['choices'])),response(reply)]
            with self.assertRaises(ValueError):
                ai.main(['benchmark',base,'unregistered'])
            client.assert_not_called()
            status=ai.main(['inspect',base])
            self.assertEqual(status['metrics']['demo']['memory'],4000)
            self.assertEqual([call.args[:2] for call in conn.request.call_args_list],[('GET','/v1/models'),('GET','/api/ps')])
            result=ai.main(['benchmark',base,'demo'])
            self.assertNotIn('private',json.dumps(result))
            self.assertEqual([s['tps'] for s in result['samples']],[20,None,40])
            self.assertEqual(result['samples'][0]['decodeTPS'],28.5)
            self.assertIsNone(result['samples'][1]['input'])
            posts=[json.loads(c.args[2]) for c in conn.request.call_args_list if c.args[0]=='POST']
            self.assertEqual(posts,[dict(model='demo',stream=False,max_tokens=64,
                                        messages=[dict(role='user',content=ai.BENCH_PROMPT)])]*3)

    def test_remote_benchmark_stops_on_policy_change_or_failed_request(self):
        base=ai.address('100.80.1.2')
        providers={ai.provider(base):ai.entry(base,['demo'],True)}
        with patch.object(ai,'catalog',return_value=('',{'providers':providers})), \
             patch.object(ai,'allowed',side_effect=['host','host',ValueError('offline')]), \
             patch.object(ai,'listing',side_effect=[(401,None),(200,dict(data=[dict(id='demo')]))]), \
             patch.object(ai,'key',return_value='fixture'), patch.object(ai,'completion') as post:
            with self.assertRaisesRegex(ValueError,'offline'):
                ai.main(['benchmark',base,'demo'])
            post.assert_called_once_with(base,'demo',ai.BENCH_PROMPT,'fixture',benchmark=True,backend=None,
                                         entries=[dict(id='demo')])
        with patch.object(ai,'HTTPConnection') as client:
            client.return_value.getresponse.side_effect=TimeoutError()
            with self.assertRaisesRegex(ValueError,'재시도하지'):
                ai.completion(base,'demo',ai.BENCH_PROMPT,None,benchmark=True)
            client.return_value.request.assert_called_once()

    def test_studio_benchmark_uses_reported_decode_speed_not_request_duration(self):
        from unittest.mock import Mock
        base = ai.address('localhost:1234')
        model = 'loaded-alias'
        providers = {ai.provider(base):ai.entry(base,[model],False)}
        def response(data):
            return Mock(status=200,read=Mock(return_value=json.dumps(data).encode()))
        listing = response(dict(data=[dict(id=model,owned_by='organization_owner')]))
        row = dict(id=model,type='llm',state='loaded',compatibility_type='gguf')
        def reply(rate):
            return response(dict(usage=dict(completion_tokens=40),stats=dict(tokens_per_second=rate),
                                 choices=[dict(message=dict(content='',reasoning_content='private'))]))
        with patch.object(ai,'catalog',return_value=('',{'providers':providers})), \
             patch.object(ai,'HTTPConnection') as client, patch.object(ai,'monotonic',side_effect=[0,2,2,4,4,6]):
            conn = client.return_value
            conn.getresponse.side_effect = [listing,response(dict(data=[row])),reply(92.5),reply(True),reply(None)]
            samples = ai.main(['benchmark',base,model])['samples']
            self.assertEqual([s['decodeTPS'] for s in samples],[92.5,None,None])
            self.assertEqual(samples[0]['tps'],20)
            self.assertNotIn('private',json.dumps(samples))
            self.assertEqual([r.args[1] for r in conn.request.call_args_list if r.args[0]=='POST'],
                             ['/api/v0/chat/completions']*3)
            conn.reset_mock()
            conn.getresponse.side_effect = [listing,response(dict(data=[dict(row,id='other')]))]+[reply(None)]*3
            with patch.object(ai,'monotonic',side_effect=[0,2,2,4,4,6]):
                ai.main(['benchmark',base,model])
            self.assertEqual([r.args[1] for r in conn.request.call_args_list if r.args[0]=='POST'],
                             ['/v1/chat/completions']*3)

    def test_workbench_counts_ask_and_benchmark_without_mixing_models_or_servers(self):
        from unittest.mock import Mock
        base = ai.address('localhost:1234')
        providers = {ai.provider(base):ai.entry(base,['a','b'],False)}
        models = dict(data=[dict(id='a',owned_by='organization_owner'),dict(id='b')])
        native = dict(data=[dict(id='a',type='llm',state='loaded',compatibility_type='gguf')])
        result = dict(choices=[dict(message=dict(content='private answer'))],usage=dict(prompt_tokens=7,completion_tokens=5))
        with patch.object(ai,'catalog',return_value=('',{'providers':providers})), \
             patch.object(ai,'listing',side_effect=[(200,models),(200,models),(200,native),(200,models),(200,{}),(200,{}),(200,native)]), \
             patch.object(ai,'HTTPConnection') as client:
            client.return_value.getresponse.return_value = Mock(status=200,read=Mock(return_value=json.dumps(result).encode()))
            ai.ask(base,dict(prompt='private question',model='a',confirmed=base,auth=False))
            report = ai.main(['benchmark',base,'a'])
            total = dict(requests=4,input=28,output=20)
            self.assertEqual(report['usage'],total)
            self.assertEqual(ai.main(['inspect',base])['usage'],{'a':total})
            self.assertEqual(ai._usage(ai.address('localhost:1235'),['a']),{})
            self.assertNotIn(b'private',(self.home/'Library/Application Support/MARU WorkBench/llm-usage.sqlite3').read_bytes())

    def test_wrong_model_or_invalid_generation_stops_before_counting(self):
        base = ai.address('localhost')
        endpoint = dict(base=base,transport='loopback',models=['demo'])
        question = dict(prompt='hello',model='demo',confirmed=base,auth=False)
        def reply(model,content):
            return json.dumps(dict(model=model,choices=[dict(message=dict(content=content))],
                                   usage=dict(prompt_tokens=2,completion_tokens=3))).encode()
        with patch.object(ai,'listing',return_value=(200,dict(data=[dict(id='demo'),dict(id='another-model')]))), \
             patch.object(ai,'registered',return_value=['demo']), patch.object(ai,'HTTPConnection') as client:
            conn = client.return_value
            response = conn.getresponse.return_value
            response.status = 200
            for model,content in [('another-model','answer'),('demo','  \n'),('demo',{'bad':1})]:
                with self.subTest(model=model,content=content):
                    response.read.return_value = reply(model,content)
                    conn.request.reset_mock()
                    with self.assertRaises(ValueError):
                        ai.ask(base,question)
                    with self.assertRaises(ValueError):
                        ai.benchmark(endpoint,'demo')
                    self.assertEqual(conn.request.call_count,2)
                    self.assertEqual(ai._usage(base,['demo','another-model']),{})
            conn.request.reset_mock()
            response.read.side_effect = [reply('demo','valid'),reply('another-model','answer')]
            with self.assertRaises(ValueError):
                ai.benchmark(endpoint,'demo')
            self.assertEqual(conn.request.call_count,2)
            self.assertEqual(ai._usage(base,['demo','another-model']),{'demo':dict(requests=1,input=2,output=3)})

    def test_ask_accepts_only_provider_linked_aliases(self):
        base = ai.address('localhost')
        question = dict(prompt='hello',model='alias',confirmed=base,auth=False)
        splash = [dict(id='alias',owned_by='splash'),dict(id='org/model',root='alias',owned_by='splash')]
        studio = [dict(id='alias',owned_by='lmstudio')]
        native = dict(models=[dict(key='org/model',loaded_instances=[dict(id='alias')])])
        with patch.object(ai,'HTTPConnection') as client, patch.object(ai,'listing') as listing:
            response = client.return_value.getresponse.return_value
            response.status = 200
            response.read.return_value = b'{"model":"org/model","choices":[{"message":{"content":"answer"}}]}'
            listing.side_effect = [(200,dict(data=splash)),(200,dict(data=studio)),(200,native),
                                   (200,dict(data=[splash[0],dict(id='org/model',owned_by='splash')]))]
            for _ in range(2):
                self.assertEqual(ai.ask(base,question),dict(model='alias',answer='answer'))
            with self.assertRaises(ValueError):
                ai.ask(base,question)

    def test_ambiguous_splash_alias_never_counts_a_question_or_benchmark(self):
        base = ai.address('localhost:8000')
        question = dict(prompt='hello',model='chosen',confirmed=base,auth=False)
        endpoint = dict(base=base,transport='loopback',models=['chosen'])
        chosen = dict(id='chosen',owned_by='splash')
        standalone = dict(id='alias',owned_by='splash')
        linked = dict(standalone,root='chosen')
        reply = json.dumps(dict(model='alias',choices=[dict(message=dict(content='answer'))],
                                usage=dict(prompt_tokens=9,completion_tokens=4))).encode()
        with patch.object(ai,'HTTPConnection') as client,patch.object(ai,'registered',return_value=['chosen']):
            response = client.return_value.getresponse.return_value
            response.status = 200
            for rows in ([standalone,linked],[linked,standalone],[linked,standalone,linked],
                         [linked,dict(chosen,root='other')],[dict(standalone,owned_by='other'),linked]):
                with self.subTest(rows=rows):
                    listing = json.dumps(dict(data=[chosen,*rows])).encode()
                    response.read.side_effect = [listing,reply,listing,reply]
                    with self.assertRaisesRegex(ValueError,'응답 모델'):
                        ai.ask(base,question)
                    with self.assertRaisesRegex(ValueError,'응답 모델'):
                        ai.benchmark(endpoint,'chosen')
                    self.assertEqual(ai._usage(base,['chosen','alias']),{})
            rows = [linked,chosen,dict(chosen,root='chosen'),dict(linked,owned_by='Splash')]
            response.read.side_effect = [json.dumps(dict(data=rows)).encode(),reply]
            self.assertEqual(ai.ask(base,question),dict(model='chosen',answer='answer'))
            self.assertEqual(ai._usage(base,['chosen','alias']),{'chosen':dict(requests=1,input=9,output=4)})

    def test_duplicate_root_field_cannot_authorize_an_alias(self):
        base = ai.address('localhost:8000')
        with patch.object(ai,'HTTPConnection') as client:
            response = client.return_value.getresponse.return_value
            response.status = 200
            response.read.return_value = (b'{"data":[{"id":"chosen","owned_by":"splash"},'
                                          b'{"id":"alias","owned_by":"splash","root":"alias","root":"chosen"}]}')
            with self.assertRaisesRegex(ValueError,'중복'):
                ai.ask(base,dict(prompt='hello',model='chosen',confirmed=base,auth=False))
            client.return_value.request.assert_called_once_with('GET','/v1/models',headers={})

    def test_local_usage_excludes_both_tunnel_schemes(self):
        for address in ('http://localhost:18765','https://localhost:18765','https://100.80.1.2'):
            base = ai.address(address)
            ai._usage(base,['demo'],dict(input=3,output=4))
            self.assertEqual(ai._usage(base,['demo']),{})
        self.assertFalse((self.home/'Library/Application Support/MARU WorkBench/llm-usage.sqlite3').exists())
        local = ai.address('https://localhost:8080')
        ai._usage(local,['demo'],dict(input=3,output=4))
        self.assertEqual(ai._usage(local,['demo']),{'demo':dict(requests=1,input=3,output=4)})

    def test_invalid_usage_is_not_reported_as_zero(self):
        result=ai.sample(dict(usage=dict(prompt_tokens=True,completion_tokens=-1),
                              timings=dict(predicted_per_second=float('nan'))),2)
        self.assertEqual(result,dict(input=None,output=None,seconds=2,tps=None,decodeTPS=None))

    def test_environment_inspection_obeys_profile_without_reading_keys(self):
        base=ai.address('100.80.1.2')
        providers={ai.provider(base):ai.entry(base,['demo'],True)}
        with patch.object(ai,'catalog',return_value=('',{'providers':providers})), patch.object(ai,'listing') as listing:
            for profile in ('si','public'):
                with patch.object(ai.network,'read_profile',return_value=(profile,{'valid':True})), self.assertRaises(ValueError):
                    ai.main(['inspect',base])
            listing.assert_not_called()

    def test_address(self):
        self.assertEqual(ai.address('localhost:8080/v1/'),'http://127.0.0.1:8080/v1')
        self.assertEqual(ai.address('100.100.1.3'),'http://100.100.1.3:8080/v1')
        for value in ['example.org','127.0.0.1:8080/v1?key=x','127.0.0.1@1.1.1.1','127.0.0.1:0',
                      '169.254.169.254','100.128.1.1','http://127.0.0.1/v1/models']:
            with self.assertRaises(ValueError):
                ai.address(value)

    def test_splash_launch_identity_and_bind_options(self):
        def recognized(args,child=False):
            buf = len(args).to_bytes(4,'little') + b'/python\0\0' + b'\0'.join(args) + b'\0--port\09000\0'
            return ai._splash_command(buf,len(buf),child)
        server = [b'python3',b'-u',b'-m',b'server.server']
        launcher = [b'python3',b'/opt/splash/install/launcher.py',b'serve']
        self.assertTrue(recognized(launcher+[b'--model',b'private',b'--port',b'8000']))
        self.assertTrue(recognized(server,True))
        self.assertTrue(recognized([b'/opt/splash/python/bin/python3',*server[1:]]))
        self.assertTrue(recognized([b'/opt/bin/splash',b'serve']))
        self.assertFalse(recognized(server))
        self.assertFalse(recognized(server+[b'--port=8001'],True))
        self.assertFalse(recognized(launcher+[b'--host',b'192.168.1.2']))
        self.assertFalse(recognized([b'python3',b'/other/install/launcher.py',b'serve']))

    def test_splash_recent_process_needs_unoccupied_port(self):
        from subprocess import CompletedProcess
        for age,state,listener,expected in [(b'04:59',b'S+',b'',True),(b'05:00',b'S',b'',False),
                                            (b'00:01',b'Z',b'',False),(b'00:02',b'S',b'p999',False)]:
            ps = b'71 70 00:01 S /opt/splash/engine/splash\n70 1 '+age+b' '+state+b' python3.13'
            results = [CompletedProcess([],0,ps,b''),CompletedProcess([],0 if listener else 1,listener,b'')]
            with self.subTest(age=age),patch.object(ai.sys,'platform','darwin'), \
                    patch.object(ai.subprocess,'run',side_effect=results),patch.object(ai,'_splash_commands',return_value=True):
                self.assertEqual(ai._splash_starting(),expected)

    def test_splash_check_registration_and_benchmark_do_not_retry_or_write(self):
        base = ai.address('localhost:8000')
        endpoint = dict(base=base,transport='loopback',models=['demo'])
        for action in (lambda:ai.connect(base,True),lambda:ai.register(base,'demo',False),
                       lambda:ai.check(base,inspect_models=['demo']),lambda:ai.benchmark(endpoint,'demo'),
                       lambda:ai.completion(base,'demo','private',None,benchmark=True)):
            with patch.object(ai,'_splash_starting',return_value=True),patch.object(ai,'HTTPConnection') as client, \
                    patch.object(ai,'save') as save:
                client.return_value.request.side_effect = ConnectionRefusedError('private')
                with self.assertRaisesRegex(ai.ModelUnavailable,'Splash API 준비 중.*다시 시도') as caught:
                    action()
                self.assertNotIn('private',str(caught.exception))
                client.return_value.request.assert_called_once()
                save.assert_not_called()

    def test_splash_preparation_never_relabels_unrelated_failures(self):
        for value,error,starting in [('localhost:8000',ConnectionRefusedError(),False),
                                     ('localhost:8000',TimeoutError(),True),('localhost:8000',ConnectionResetError(),True),
                                     ('localhost:8001',ConnectionRefusedError(),True),
                                     ('100.80.1.2:8000',ConnectionRefusedError(),True)]:
            with self.subTest(value=value),patch.object(ai,'HTTPConnection') as client, \
                    patch.object(ai,'_splash_starting',return_value=starting):
                client.return_value.request.side_effect = error
                with self.assertRaisesRegex(ValueError,'모델 API 연결 실패'):
                    ai.listing(ai.address(value))

    def test_discovery_interruptions_exclude_permanent_http_and_keychain_errors(self):
        with patch.object(ai,'HTTPConnection') as client:
            reply = client.return_value.getresponse.return_value
            reply.read.return_value = b'server busy'
            for status in (408,502,503,504):
                reply.status = status
                with self.assertRaisesRegex(ai.DiscoveryInterrupted, str(status)):
                    ai.check('localhost')
            reply.status = 404
            with self.assertRaisesRegex(ai.ModelUnavailable, '404') as caught:
                ai.check('localhost')
            self.assertNotIsInstance(caught.exception, ai.DiscoveryInterrupted)
            reply.status = 401
            with patch.object(ai.subprocess,'run',side_effect=TimeoutError('private')), \
                 self.assertRaisesRegex(ai.CredentialError,'키체인') as caught:
                ai.connect('localhost',True)
            self.assertNotIn('private',str(caught.exception))

    def test_loading_during_discovery_and_authenticated_inspection(self):
        from unittest.mock import Mock
        base=ai.address('localhost')
        providers={ai.provider(base):ai.entry(base,['demo'],True)}
        loading=Mock(status=503,read=Mock(return_value=b'{"error":{"message":"Loading model","type":"unavailable_error"}}'))
        with patch.object(ai,'catalog',return_value=('',{'providers':providers})), \
             patch.object(ai,'HTTPConnection') as client, patch.object(ai,'key',return_value='credential'):
            conn=client.return_value
            conn.getresponse.side_effect=[loading,Mock(status=401),loading]
            with self.assertRaisesRegex(ValueError,'모델 로딩 중.*503.*다시 시도'):
                ai.connect(base,True)
            with self.assertRaisesRegex(ValueError,'모델 로딩 중.*503.*다시 시도'):
                ai.main(['inspect',base])
            self.assertEqual(conn.request.call_count,3)

    def test_unavailable_is_not_necessarily_loading(self):
        for status,body in [(503,b'{"error":{"message":"Loading model failed: private"}}'),
                            (503,b'{"message":"overloaded","model":"loading"}'),
                            (503,b'{"error":"Loading model"'),(503,bytes([255])),(503,b''),
                            (503,b'Loading model'+b' '*8192),(500,b'Loading model')]:
            with self.subTest(body=body[:40]), patch.object(ai,'HTTPConnection') as client:
                response=client.return_value.getresponse.return_value
                response.status=status
                response.read.return_value=body
                with self.assertRaisesRegex(ValueError,f'모델 목록 요청 실패 · HTTP {status}') as error:
                    ai.check('localhost')
                self.assertNotIn('private',str(error.exception))

    def test_loading_and_busy_inference_do_not_replay(self):
        for backend in (None,'studio','ollama'):
            for body,expected in [(b'Model is loading...','모델 로딩 중.*다시 시도'),
                                  (b'{"status":"loading model"}','모델 로딩 중.*다시 시도'),
                                  (b'{"error":"server busy"}','실패 · HTTP 503')]:
                with self.subTest(backend=backend,body=body), patch.object(ai,'HTTPConnection') as client:
                    conn=client.return_value
                    response=conn.getresponse.return_value
                    response.status=503
                    response.read.return_value=body
                    with self.assertRaisesRegex(ValueError,expected):
                        ai.completion(ai.address('localhost'),'demo','private',None,
                                      benchmark=backend is not None,backend=backend)
                    conn.request.assert_called_once()

    def test_loading_on_tunnel_and_structured_inference(self):
        import ax_fleet
        import sprint_proposal
        for module,request in [(ax_fleet,lambda:ax_fleet.request('models','credential')),
                               (ai,lambda:sprint_proposal.complete(ai.address('localhost'),'demo',False,'private'))]:
            with self.subTest(module=module), patch.object(module,'HTTPConnection') as client:
                response=client.return_value.getresponse.return_value
                response.status=503
                response.read.return_value=b'{"error":"Loading model"}'
                with self.assertRaisesRegex(ValueError,'모델 로딩 중.*다시 시도'):
                    request()
                client.return_value.request.assert_called_once()

    def test_auth(self):
        with patch.object(ai,'listing',side_effect=[(401,None),(200,{'data':[{'id':'org/Qwen:35b'}, {'id':'!bad'}]})]),patch.object(ai,'key',return_value='secret'):
            result=ai.check('localhost')
            self.assertEqual(result['models'],['org/Qwen:35b'])
            self.assertNotIn('secret',json.dumps(result))
            self.assertTrue(result['auth'])

    def test_block(self):
        with patch.object(ai,'listing') as request,patch.object(ai.network,'read_profile',return_value=('public',{'valid':True})):
            with self.assertRaises(ValueError):
                ai.check('localhost')
            request.assert_not_called()
        with patch.object(ai,'listing',return_value=(302,None)):
            with self.assertRaises(ValueError):
                ai.check('localhost')

    def test_sync(self):
        base='http://127.0.0.1:8080/v1'
        result=dict(base=base,device='local',auth=True,models=['foo'])
        path=self.home/'.omp/agent/models.yml'
        path.parent.mkdir(parents=True)
        existing={'providers':{'custom':{'apiKey':'existing','name':'한글\ufffd','models':[{'name':'다른 모델'}]}}}
        path.write_text(json.dumps(existing,ensure_ascii=False))
        with patch.object(ai,'check',return_value=result):
            row=ai.register(base,'foo',True)
            with self.assertRaises(ValueError):
                ai.register(base,'foo',True)
            with self.assertRaises(ValueError):
                ai.register(base,'gone',True)
            with self.assertRaises(ValueError):
                ai.register(base,'foo',False)
        self.assertIn('security find-generic-password',path.read_text())
        self.assertEqual(path.stat().st_mode & 0o777,0o600)
        ai.remove(row['provider'],ai.catalog()[0])
        self.assertEqual(json.loads(path.read_text()),existing)

    def test_lossy_or_read_only_catalog_can_be_listed_but_not_rewritten(self):
        base=ai.address('localhost')
        name=ai.provider(base)
        providers=json.dumps({name:ai.entry(base,['old'],False)}).encode()
        path=self.home/'.omp/agent/models.yml'
        path.parent.mkdir(parents=True)
        for extra,mode in ((b'"other":"before\xffafter"',0o600),
                           (b'"other":1,"other":2',0o600),
                           (b'"other":[{"key":1,"\\u006bey":2}]',0o600),
                           (b'"other":"private"',0o444)):
            original=b'{'+extra+b',"providers":'+providers+b'}'
            path.write_bytes(original)
            path.chmod(mode)
            previous=ai.catalog()[0]
            self.assertEqual(ai.registered(base),['old'])
            with patch.object(ai,'check',return_value=dict(base=base,models=['old','new'],auth=False)):
                for operation in (lambda:ai.remove(name,previous),lambda:ai.register(base,'new',False)):
                    with self.subTest(extra=extra,mode=mode):
                        with self.assertRaisesRegex(ValueError,'보존'):
                            operation()
                        self.assertEqual(path.read_bytes(),original)
                        self.assertEqual(path.stat().st_mode & 0o777,mode)

    def test_protect(self):
        path=self.home/'.omp/agent/models.yml'
        path.parent.mkdir(parents=True)
        path.write_text('providers: {}')
        with self.assertRaises(ValueError):
            ai.catalog()
        self.assertEqual(path.read_text(),'providers: {}')

    def test_tailnet_membership_before_http(self):
        snapshot={'BackendState':'Running','Self':{'TailscaleIPs':['100.100.0.1']},
                  'Peer':{'device':{'Online':True,'HostName':'mini','TailscaleIPs':['100.100.0.2']}}}
        result=ai.subprocess.CompletedProcess([],0,json.dumps(snapshot))
        with patch.object(ai.subprocess,'run',return_value=result),patch.object(Path,'is_file',return_value=True), \
             patch.object(ai,'listing',return_value=(200,{'data':[{'id':'Qwen'}]})) as listing:
            for host in ('100.100.0.1','100.100.0.3'):
                with self.assertRaises(ValueError):
                    ai.check(host)
            listing.assert_not_called()
            self.assertEqual(ai.check('100.100.0.2')['device'],'mini')

    def test_offline(self):
        path=self.home/'.config/maru/fleet.json'
        path.parent.mkdir(parents=True)
        path.write_text('{"offline":true,"devices":[{"role":"brain","id":"mini"}]}')
        with patch.object(ai,'listing') as listing:
            with self.assertRaisesRegex(ValueError,'오프라인'):
                ai.check('localhost')
            listing.assert_not_called()

    def test_unconfigured_development_is_direct_loopback_only(self):
        pending = {'valid':False,'unconfigured':True}
        with patch.object(ai.network,'read_profile',return_value=('personal',pending)):
            self.assertEqual(ai.allowed(ai.address('localhost:8081')), '이 Mac')
            with self.assertRaises(ValueError):
                ai.require_online()
            for address in ['localhost:18765','https://127.0.0.1:18765','100.100.1.2:8081']:
                with self.assertRaises(ValueError):
                    ai.allowed(ai.address(address))
        for key, policy in [('personal',{'valid':False}), ('public',pending), ('si',pending)]:
            with patch.object(ai.network,'read_profile',return_value=(key,policy)),self.assertRaises(ValueError):
                ai.allowed(ai.address('127.0.0.1:11434'))

    def test_validate_before_storage(self):
        for code in (401,403,500):
            with patch.object(ai,'listing',return_value=(code,None)), self.assertRaises(ValueError):
                ai.check('localhost','candidate')
        with patch.object(ai,'listing',side_effect=[(401,None),(200,{'data':[{'id':'test'}]})]),patch.object(ai,'key') as old:
            self.assertEqual(ai.check('localhost','candidate')['models'],['test'])
            old.assert_not_called()

    def test_prevent_peer_address_reuse(self):
        base=ai.address('100.100.0.2')
        peer={'ID':'first','Online':True,'HostName':'mini','TailscaleIPs':['100.100.0.2']}
        response={'BackendState':'Running','Self':{'TailscaleIPs':[]},'Peer':{'a':peer}}
        with patch.object(ai.subprocess,'run',side_effect=lambda *a,**kw:ai.subprocess.CompletedProcess([],0,json.dumps(response))):
            ai.allowed(base,bind=True)
            peer['ID']='different'
            with self.assertRaisesRegex(ValueError,'기기 ID'):
                ai.allowed(base)
