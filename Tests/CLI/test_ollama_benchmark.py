import json
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

import local_ai as ai


def response(data,status=200):
    return Mock(status=status,read=Mock(return_value=json.dumps(data).encode()))


class OllamaBenchmark(unittest.TestCase):
    model = 'demo:latest'
    base = ai.address('localhost:11434')

    def setUp(self):
        home = TemporaryDirectory()
        self.addCleanup(home.cleanup)
        target = patch.object(ai,'HOME',Path(home.name))
        target.start()
        self.addCleanup(target.stop)

    def run_benchmark(self,replies,*,base=None,auth=False):
        base = base or self.base
        providers = {ai.provider(base):ai.entry(base,[self.model],auth)}
        models = response(dict(data=[dict(id=self.model,owned_by='ollama')]))
        with patch.object(ai,'catalog',return_value=('',{'providers':providers})), \
             patch.object(ai,'allowed',return_value='device'), patch.object(ai,'key',return_value='private-key'), \
             patch.object(ai,'HTTPConnection') as client, patch.object(ai,'monotonic',side_effect=[0,2,2,6,6,7]):
            conn = client.return_value
            self.requests = conn.request.call_args_list
            conn.getresponse.side_effect = ([response({},401)] if auth else [])+[models]+replies
            return ai.main(['benchmark',base,self.model])['samples']

    def test_native_generation_rate_is_separate_from_wall_clock(self):
        tags = response(dict(models=[dict(name=self.model)]))
        reply = dict(message=dict(content='',thinking='private'),done=True,prompt_eval_count=9,
                     eval_count=40,eval_duration=500_000_000,total_duration=1_500_000_000)
        samples = self.run_benchmark([tags,response(reply),response(dict(reply,eval_duration=0)),
                                      response(dict(reply,eval_count=True,prompt_eval_count=-1))])
        self.assertEqual(samples,[dict(input=9,output=40,seconds=2,tps=20,decodeTPS=80),
                                  dict(input=9,output=40,seconds=4,tps=10,decodeTPS=None),
                                  dict(input=None,output=None,seconds=1,tps=None,decodeTPS=None)])
        self.assertEqual([r.args[:2] for r in self.requests],
                         [('GET','/v1/models'),('GET','/api/tags')]+[('POST','/api/chat')]*3)
        self.assertEqual(ai._usage(self.base,[self.model]),{self.model:dict(requests=2,input=18,output=80)})
        self.assertNotIn('Authorization',str(self.requests))
        for request in self.requests[2:]:
            self.assertEqual(json.loads(request.args[2]),dict(model=self.model,stream=False,options=dict(num_predict=64),
                             messages=[dict(role='user',content=ai.BENCH_PROMPT)]))

    def test_port_or_owner_alone_does_not_select_native_chat(self):
        reply = response(dict(choices=[dict(message=dict(content='answer'))],usage=dict(completion_tokens=12)))
        for base,auth,extra in [(self.base,False,[response(dict(models=[dict(name='other')]))]),
                                (self.base,False,[response({},404)]),(self.base,True,[]),
                                (ai.address('100.80.1.2:11434'),False,[])]:
            with self.subTest(base=base,auth=auth):
                samples = self.run_benchmark(extra+[reply]*3,base=base,auth=auth)
                self.assertEqual([s['tps'] for s in samples],[6,3,12])
                self.assertEqual([r.args[1] for r in self.requests],['/v1/models']*(2 if auth else 1)+
                                 ['/api/tags']*len(extra)+['/v1/chat/completions']*3)

    def test_native_default_tag_is_an_alias_but_different_model_is_not_counted(self):
        tags = response(dict(models=[dict(name=self.model)]))
        reply = dict(model='demo',message=dict(content='answer'),done=True,prompt_eval_count=3,eval_count=4)
        with self.assertRaises(ValueError):
            self.run_benchmark([tags,response(reply),response(dict(reply,model='other:latest'))])
        self.assertEqual([r.args[1] for r in self.requests if r.args[0]=='POST'],['/api/chat']*2)
        self.assertEqual(ai._usage(self.base,[self.model]),{self.model:dict(requests=1,input=3,output=4)})

    def test_native_failure_never_replays_on_openai_route(self):
        tags = response(dict(models=[dict(name=self.model)]))
        with self.assertRaisesRegex(ValueError,'HTTP 503'):
            self.run_benchmark([tags,response({},503)])
        self.assertEqual([r.args[1] for r in self.requests if r.args[0]=='POST'],['/api/chat'])
