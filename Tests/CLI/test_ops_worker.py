import json
import os
from pathlib import Path
import plistlib
import socket
import subprocess
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch

import ops_worker as worker


class TargetWorker(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.prefix = self.root / 'brew'
        self.home = self.root / 'home'
        self.apps = self.root / 'Applications'
        self.home.mkdir()
        self.apps.mkdir()
        self.make_executable(self.prefix / 'bin/brew')
        self.replace(worker, '_PREFIX', self.prefix)
        self.replace(worker, '_LEGACY', self.root / 'legacy')
        self.replace(worker, '_HOME', self.home)
        self.replace(worker, '_APPLICATIONS', self.apps)
        self.replace(worker, '_query', side_effect=lambda cmd, *args: b'17179869184\n' if cmd.endswith('sysctl') else b'')
        self.replace(os, 'statvfs', return_value=SimpleNamespace(f_bavail=32768, f_frsize=1 << 20))
        self.popen = self.replace(subprocess, 'Popen')
        self.replace(Path, 'is_socket', return_value=False)
        exists = os.path.lexists
        self.replace(os.path, 'lexists', side_effect=lambda p: self.root in p.parents and exists(p))

    def replace(self, obj, attr, *args, **kwargs):
        item = patch.object(obj, attr, *args, **kwargs)
        self.addCleanup(item.stop)
        return item.start()

    @staticmethod
    def make_executable(path):
        path.parent.mkdir(exist_ok=True, parents=True)
        path.touch(mode=0o755)

    def test_untrusted_ids_stop_before_probe(self):
        for ids in (['--force'], ['slack', 'slack'], [['grafana']], 'ntfy', ['prometheus', 'grafana;pwd']):
            with self.assertRaises(ValueError):
                worker.run(ids, True)
        with self.assertRaises(ValueError):
            worker.run(['grafana'], 'yes')
        worker._query.assert_not_called()
        self.popen.assert_not_called()

    def test_listener_inventory_and_error_redaction(self):
        worker._query.side_effect = [b'17179869184', b'tcp4 0 0 127.0.0.1.3000 *.* LISTEN\n'
                                     b'tcp6 0 0 ::1.3000 *.* LISTEN\ntcp46 0 0 *.80 *.* LISTEN\n'
                                     b'tcp4 0 0 127.0.0.1.30 127.0.0.1.5432 ESTABLISHED\n']
        result = worker.run(['ntfy'])
        self.assertEqual(result['memory'], 16384)
        self.assertEqual(result['used'], [80, 3000])
        self.assertEqual(list(result['tools']), ['ntfy'])
        for failure in ([b'private'], [b'17179869184', b'tcp4 0 0 private *.* LISTEN'], OSError('private')):
            worker._query.side_effect = failure
            with self.assertRaises(ValueError) as caught:
                worker.run(['grafana'])
            self.assertNotIn('private', str(caught.exception))

    def test_manual_installations_and_unlinked_traces(self):
        self.make_executable(self.prefix / 'opt/grafana-alloy/bin/alloy')
        self.make_executable(self.home / '.local/bin/node_exporter')
        bundle = self.home / 'Applications/Microsoft Teams.app/Contents'
        self.make_executable(bundle / 'MacOS/MSTeams')
        (bundle / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': 'MSTeams'}))
        (self.prefix / 'bin/brew').unlink()
        result = worker.run(['alloy', 'node-exporter', 'teams'], True)
        self.assertEqual({row['state'] for row in result['tools'].values()}, {'ready'})
        self.popen.assert_not_called()

    def test_app_without_declared_executable_is_not_ready_or_overwritten(self):
        bundle = self.apps / 'Slack.app/Contents'
        (bundle / 'MacOS').mkdir(parents=True)
        info = bundle / 'Info.plist'
        self.make_executable(bundle / 'MacOS/Helper')
        for data in (b'bad plist', plistlib.dumps({'CFBundleExecutable': 'Slack'}),
                     plistlib.dumps({'CFBundleExecutable': '/bin/sh'})):
            info.write_bytes(data)
            self.assertEqual(worker.run(['slack'])['tools']['slack']['state'], 'blocked')
        self.popen.assert_not_called()

    def test_install_rechecks_resources_only_for_missing_packages(self):
        self.make_executable(self.prefix / 'bin/grafana')
        resources = self.replace(worker, '_resources')
        for memory, free, used in ((4095, 4096, []), (4096, 2047, []), (4096, 2048, [9090])):
            resources.return_value = dict(memory=memory, free=free, used=used)
            with self.assertRaises(ValueError):
                worker.run(['grafana', 'ntfy', 'prometheus'], True)
        self.popen.assert_not_called()
        resources.return_value = dict(memory=4096, free=1024, used=[3000])
        self.popen.return_value.__enter__.return_value.wait.side_effect = (
            lambda timeout: self.make_executable(self.prefix / 'bin/ntfy'))
        self.assertEqual(worker.run(['grafana', 'ntfy'], True)['tools']['ntfy']['state'], 'ready')

    def test_orbstack_socket_without_default_docker_socket(self):
        path = self.home / '.orbstack/run/docker.sock'
        with patch.object(Path, 'is_socket', lambda p: p == path):
            self.replace(worker, '_engine', return_value=(200, {'Os': 'linux', 'Arch': 'arm64'}))
            self.assertEqual(worker._local_engine(), path)

    def test_existing_files_and_missing_engine_block_entire_selection(self):
        (self.prefix / 'Caskroom/slack').mkdir(parents=True)
        (self.prefix / 'etc').mkdir()
        (self.prefix / 'etc/prometheus.yml').write_text('private')
        (self.apps / 'Telegram.app').symlink_to(self.root / 'gone')
        self.make_executable(self.prefix / 'bin/alloy')
        for key in ('slack', 'telegram', 'prometheus', 'alloy', 'teams', 'matrix'):
            self.assertEqual(worker.run([key])['tools'][key]['state'], 'blocked')
            with self.assertRaises(ValueError):
                worker.run(['grafana', key], True)
        self.popen.assert_not_called()

    def test_missing_only_clean_brew_and_postcheck(self):
        self.make_executable(self.prefix / 'bin/ntfy')

        def finish(timeout):
            self.make_executable(self.prefix / 'bin/node_exporter')
            return 0

        proc = self.popen.return_value.__enter__.return_value
        proc.wait.side_effect = finish
        with patch.dict(os.environ, {'HOMEBREW_CASK_OPTS': '--force', 'BASH_ENV': 'private', 'PATH': 'private'}):
            result = worker.run(['ntfy', 'node-exporter'], True)
        self.assertEqual(result['tools']['node-exporter']['state'], 'ready')
        self.popen.assert_called_once()
        cmd = self.popen.call_args.args[0]
        self.assertEqual(cmd[1:], ['install', '--formula', 'homebrew/core/node_exporter'])
        self.assertNotIn('private', self.popen.call_args.kwargs['env'].values())
        self.assertNotIn('HOMEBREW_CASK_OPTS', self.popen.call_args.kwargs['env'])
        with self.assertRaisesRegex(ValueError, '설치 결과'):
            worker.run(['mattermost'], True)
        self.assertIn('homebrew/cask/mattermost', self.popen.call_args.args[0])

    def test_https_redirect_and_admin_ports_block_install_but_not_existing_caddy(self):
        resources = self.replace(worker, '_resources')
        for port in (80, 443, 2019):
            resources.return_value = dict(memory=8192, free=4096, used=[port])
            with self.assertRaisesRegex(ValueError, '포트'):
                worker.run(['caddy'], True)
        self.make_executable(self.prefix / 'bin/caddy')
        self.assertEqual(worker.run(['caddy'], True)['tools']['caddy']['state'], 'ready')
        self.popen.assert_not_called()

    def test_preserves_existing_log_and_certificate_configuration(self):
        for key, name in (('vector', 'vector/vector.yaml'), ('alloy', 'config.alloy'),
                          ('certbot', 'letsencrypt/cli.ini'), ('caddy', 'Caddyfile')):
            path = self.prefix / 'etc' / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('private')
            self.assertEqual(worker.run([key])['tools'][key]['state'], 'blocked')
            with self.assertRaises(ValueError):
                worker.run([key], True)
        self.popen.assert_not_called()

    def test_brew_env_override_prevents_automatic_installation(self):
        path = self.home / '.homebrew/brew.env'
        path.parent.mkdir()
        path.write_text('HOMEBREW_CASK_OPTS=--force')
        with self.assertRaises(ValueError):
            worker.run(['slack'], True)
        self.popen.assert_not_called()

    def engine_responses(self, responses):
        # In-memory socket pairs exercise the HTTP wire format without a listening port.
        peers = []
        clients = []
        for status, data in responses:
            client, peer = socket.socketpair()
            self.addCleanup(client.close)
            self.addCleanup(peer.close)
            clients.append(client)
            peers.append(peer)
            body = json.dumps(data).encode() + b'\r\n'
            peer.sendall(b'HTTP/1.1 %d status\r\nContent-Length: %d\r\n\r\n' % (status, len(body)) + body)
        self.replace(socket.socket, 'connect')
        self.replace(socket, 'socket', side_effect=clients)
        Path.is_socket.return_value = True
        return peers

    def test_local_image_pull_is_anonymous_and_never_creates_containers(self):
        peers = self.engine_responses([(200, {'Os': 'linux', 'Arch': 'arm64'}),
                                       (404, {'message': 'No such image'}), (200, {'status': 'Downloaded'}),
                                       (200, {'Os': 'linux', 'Architecture': 'arm64'})])
        with patch.dict(os.environ, {'DOCKER_HOST': 'tcp://private', 'DOCKER_CONTEXT': 'private'}):
            result = worker.run(['ntfy-server'], True)
        self.assertEqual(result['tools']['ntfy-server']['state'], 'ready')
        requests = [peer.recv(4096) for peer in peers]
        self.assertEqual([req.split()[0] for req in requests], [b'GET', b'GET', b'POST', b'GET'])
        self.assertIn(b'/images/create?fromImage=binwiederhier/ntfy&tag=latest&platform=linux/arm64', requests[2])
        for pattern in (b'private', b'Authorization', b'X-Registry-Auth', b'/containers'):
            self.assertNotIn(pattern, b''.join(requests))
        self.popen.assert_not_called()

    def test_wrong_architecture_and_engine_errors_never_trigger_pull(self):
        self.replace(worker, '_local_engine', return_value=self.root / 'engine')
        engine = self.replace(worker, '_engine')
        for response in ((200, {'Os': 'linux', 'Architecture': 'amd64'}), (403, {'message': 'private'}),
                         (500, {}), OSError('private')):
            engine.side_effect = [response]
            with self.assertRaises(ValueError) as caught:
                worker.run(['uptime-kuma'], True)
            self.assertNotIn('private', str(caught.exception))

    def test_stream_error_even_with_http_success_is_redacted(self):
        self.engine_responses([(200, {'Os': 'linux', 'Arch': 'arm64'}), (404, {'message': 'No such image'}),
                               (200, {'errorDetail': {'message': 'private'}})])
        with self.assertRaises(ValueError) as caught:
            worker.run(['matrix'], True)
        self.assertNotIn('private', str(caught.exception))
