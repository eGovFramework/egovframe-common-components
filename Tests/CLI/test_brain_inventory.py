import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import brain_inventory as brain
import token_servers as servers


class BrainInventory(unittest.TestCase):
    def test_running_release_and_exact_open_files(self):
        for version,status in [('1.8.1','ready'),('1.8.0','different')]:
            root=str(brain.SPLASH).replace('1.8.1',version)
            files=(f'p42\0\nftxt\0n{root}/engine/splash\0\nf8\0n/models/{brain.MODEL}\0\n'
                   f'f9\0n/models/not-{brain.PROJECTOR}\0\nf10\0n/private\nn/models/{brain.PROJECTOR}\0\n')
            processes=f'41 1 /python3\n42 41 {root}/engine/splash\n43 1 /other/engine/splash\n'
            with patch.object(brain,'query',side_effect=[b'p41\n',processes.encode(),files.encode()]),patch.object(brain,'executable',return_value=True),patch.object(Path,'is_file',return_value=True):
                self.assertEqual(brain.serving(),dict(splash=status,qwen4='ready',mmproj='different'))

    def test_ambiguous_listener_does_not_claim_model(self):
        with patch.object(brain,'query',return_value=b'p42\np43\n'),patch.object(brain,'executable',return_value=True),patch.object(Path,'is_file',return_value=True):
            self.assertEqual(set(brain.serving().values()),{'unknown'})

    def test_launchd_stopped_and_missing(self):
        table=b'PID Status Label\n- 0 local.brain-auto.server\n42 0 local.qwen4-korean\n7 0 local.brain-live.server.other\n'
        with patch.object(brain,'query',return_value=table):
            self.assertEqual(brain.jobs(),{'brain-auto':'different','brain-live':'missing','launchd':'ready','trend':'missing'})

    def test_workbench_rejects_unrelated_listener_and_missing_tuning(self):
        args=[b'python3',bytes(brain.HOME/'.local/share/brain-auto/auto_server.py')]
        with patch.object(Path,'is_file',return_value=True),patch.object(brain,'arguments',return_value=args),patch.object(brain,'owner',return_value=b'11'):
            self.assertEqual(brain.service('brain-auto',b'10'),'different')
            self.assertEqual(brain.service('brain-auto',b'11'),'ready')
            self.assertEqual(brain.tuning(args),'different')
        states=dict.fromkeys(brain.EVIDENCE,'ready')
        for code in ('unknown','different','missing'):
            result=brain.evidence(dict(states,**{'brain-live':code}))
            self.assertEqual(result['brain-workbench'][0],code)
            self.assertIn('Live',result['brain-workbench'][1])
            self.assertNotIn('brain-auto',result)

    def test_lora_flag_is_separate_from_model_or_projector(self):
        def running(pids):
            pids.update(engine=b'2', listener=b'1')
            return dict(qwen4='ready',splash='ready',mmproj='ready')
        for flag,expected in ((b'--lora=/private/path','별도 LoRA 실행'),(b'--mmproj','별도 LoRA 미감지')):
            with patch.object(brain,'serving',side_effect=running),patch.object(brain,'arguments',return_value=[b'engine',flag]),patch.object(brain,'jobs',return_value=dict.fromkeys(brain.JOBS,'missing')),patch.object(brain,'query',return_value=None),patch.object(brain,'health',return_value='ready'):
                rows=brain.evidence(brain.collect())
                self.assertIn(expected,rows['qwen4'][1])
                self.assertNotIn('/private',str(rows))

    def test_policy_denial_prevents_ssh(self):
        with patch.object(servers.local_ai,'require_online',side_effect=ValueError('offline')),patch.object(subprocess,'run') as run:
            with self.assertRaisesRegex(ValueError,'offline'):
                servers.inventory()
            run.assert_not_called()

    def test_ssh_errors_and_untrusted_output_are_not_displayed(self):
        states=dict.fromkeys(brain.EVIDENCE,'ready')
        with patch.object(servers.local_ai,'require_online'),patch.object(servers,'target',return_value=None),patch.object(subprocess,'run') as run:
            run.return_value=subprocess.CompletedProcess([],0,json.dumps(states).encode())
            self.assertEqual(servers.inventory()['health'],('ready','8080 /health HTTP 200'))
            args=run.call_args.args[0]
            self.assertIn('-oStrictHostKeyChecking=yes',args)
            self.assertEqual(args[-5:],['maru-brain','/usr/bin/python3','-I','-B','-'])
            for payload in (dict(states,private='ready'),dict(states,health='private'),dict(states,health=['private']),{},'private'):
                run.return_value=subprocess.CompletedProcess([],0,json.dumps(payload).encode())
                with self.assertRaises(ValueError) as error:
                    servers.inventory()
                self.assertNotIn('private',str(error.exception))
            run.side_effect=[subprocess.CompletedProcess([],255,b'',b'private'),subprocess.TimeoutExpired('private',30)]
            for _ in range(2):
                with self.assertRaises(ValueError) as error:
                    servers.inventory()
                self.assertNotIn('private',str(error.exception))
