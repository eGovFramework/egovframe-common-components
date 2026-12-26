import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import project_check as pc


class ContributionChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.root = self.base/'work'
        self.root.mkdir()

    def put(self,name,text=''):
        path = self.root/name
        path.parent.mkdir(parents=True,exist_ok=True)
        path.write_text(text)
        return path

    def inspect(self,**versions):
        with patch.object(pc,'_developer_dir',return_value=None), patch.object(pc.shutil,'which',return_value=None), \
                patch.object(pc.subprocess,'Popen',side_effect=AssertionError('executed project code')):
            return pc.inspect(self.root,versions)

    def test_independent_modules_and_inherited_pin_conflict(self):
        self.put('.tool-versions','# managed\nnodejs 20\njava 17')
        self.put('apps/api/pom.xml','<project>\n<java.version>21</java.version>\n</project>')
        self.put('apps/web/package.json','{"engines":{"node":"^18 || ^20"},"scripts":{"test":"touch PRIVATE"}}')
        self.put('apps/jobs/pyproject.toml','[project]\nrequires-python = ">=3.10,!=3.12.*,<3.13"')
        self.put('apps/jobs/.python-version','3.12')
        self.put('apps/other/.python-version','3.11')
        self.put('apps/other/pyproject.toml','[project]\nrequires-python = "~=3.11.0"')
        result = self.inspect(node='20.1.0',java='21',python='3.11.2')
        rows = {(r['module'],r['label']):r for r in result['rows']}
        self.assertEqual(rows['apps/web','Node.js']['state'],'ready')
        self.assertEqual(rows['apps/other','Python']['state'],'ready')
        api = rows['apps/api','JDK']
        self.assertEqual([(e['file'],e['line']) for e in api['evidence']],[('.tool-versions',3),('apps/api/pom.xml',2)])
        for r in (api,rows['apps/jobs','Python']):
            self.assertTrue(r['required'])
            self.assertEqual(r['state'],'different')
            self.assertIn('충돌',r['action'])
        self.assertNotIn('PRIVATE',json.dumps(result))
        self.assertEqual(result['required'],sum(r['required'] for r in rows.values()))

    def test_workspace_local_dependencies_and_nested_manager_selection(self):
        self.put('package.json','{"packageManager":"pnpm@9","workspaces":["packages/*"]}')
        self.put('packages/base/package.json','{"name":"@app/base"}')
        self.put('packages/ui/package.json','{"name":"ui","dependencies":{"@app/base":"workspace:*"},"scripts":{"test":"PRIVATE"}}')
        self.put('other/package.json','{"name":"other","scripts":{"test":"PRIVATE"}}')
        self.put('.git/HEAD','ref: refs/heads/review')
        branch = self.put('.git/refs/heads/review','1'*40)
        result = self.inspect()
        self.assertEqual(result['dependencies']['packages/ui'],['packages/base'])
        self.assertEqual({c['module']:c['command'] for c in result['commands']},
                         {'packages/ui':'pnpm run test','other':'npm run test'})
        branch.write_text('2'*40)
        self.assertNotEqual(result['commands'][0]['token'],self.inspect()['commands'][0]['token'])
        self.put('package.json','{"packageManager":"pnpm@9","workspaces":["../../PRIVATE"]}')
        unsafe = self.inspect()
        self.assertNotIn('PRIVATE',json.dumps(unsafe))
        self.assertFalse(unsafe['commands'])
        self.assertTrue(any('분석 일부' in r['detail'] for r in unsafe['rows']))

    def test_egov_jar_and_servlet_conflicts_are_not_install_failures(self):
        self.put('api/pom.xml','<project><!--<java.version>8</java.version>-->\n<java.version>17</java.version>'
                  '<groupId>org.egovframe</groupId><artifactId>javax.servlet</artifactId>'
                  '<artifactId>jakarta.servlet</artifactId></project>')
        for version in ('3.10','4.0'):
            self.put(f'api/lib/egovframe-common-{version}.jar')
        rows = {r['label']:r for r in self.inspect(java='temurin-17.0.8')['rows']}
        self.assertEqual(rows['JDK']['state'],'ready')
        self.assertEqual(rows['JAR 버전 충돌']['state'],'different')
        self.assertEqual(rows['Servlet · WAS']['state'],'different')

    def test_static_toolchain_minimums_and_competing_pins(self):
        self.put('Package.swift','// swift-tools-version: 6.0')
        self.put('.swift-version','5.9')
        self.put('Sources/CLI/tools.py','')
        self.put('crates/core/Cargo.toml','[package]\nrust-version = "1.75"')
        self.put('crates/core/rust-toolchain.toml','[toolchain]\nchannel = "1.74"')
        self.put('services/go.mod','module service\ngo 1.21\ntoolchain go1.22.1')
        self.put('ruby/Gemfile','ruby "3.2"')
        self.put('ruby/.ruby-version','3.1')
        self.put('php/composer.json','{"require":{"php":"^8.1","ext-json":"*"}}')
        self.put('php/.php-version','7.4')
        self.put('client/pubspec.yaml','environment:\n  sdk: ">=3.0.0 <4.0.0"\ndependencies:\n  flutter:\n    sdk: flutter')
        result = self.inspect(swift='6.0',go='1.21.3',rust='1.74',ruby='3.1',php='8.2',dart='3.4')
        rows = {r['label']:r for r in result['rows']}
        for name in ('Swift','Rust','Ruby','PHP'):
            self.assertIn('충돌',rows[name]['action'])
        self.assertEqual(rows['Go']['state'],'different')
        self.assertEqual(rows['Dart']['state'],'ready')
        self.assertFalse(rows['Python']['required'])
        self.assertIn('Flutter',result['stack'])

    def test_unknown_policy_and_ci_never_pass_from_local_declarations(self):
        self.put('.github/workflows/test.yml','jobs:\n  build:\n    strategy:\n      matrix:\n        node: [18,20]')
        self.put('.gitlab-ci.yml','include:\n  - remote: https://PRIVATE.invalid/build.yml')
        self.put('CONTRIBUTING.md','PRIVATE\nDCO: Signed-off-by: required.\nSign your commits.\nCLA required')
        result = self.inspect()
        self.assertNotIn('PRIVATE',json.dumps(result))
        rows = result['rows']
        self.assertEqual({r['source'] for r in rows if r['label']=='CI/CD'},
                         {'.github/workflows/test.yml','.gitlab-ci.yml'})
        for name in ('CI/CD','CI 매트릭스','외부 CI 선언','DCO','커밋 서명','CLA'):
            self.assertEqual({r['state'] for r in rows if r['label']==name},{'unknown'})
        self.assertFalse(result['commands'])

    def test_nested_command_reapproval_after_lock_or_worktree_replacement(self):
        self.put('api/package.json','{"scripts":{"test":"touch PRIVATE"}}')
        lock = self.put('api/package-lock.json','{}')
        candidate = self.inspect()['commands'][0]
        self.assertEqual((candidate['source'],candidate['module'],candidate['command']),
                         ('api/package.json','api','npm run test'))
        lock.write_text('{"lockfileVersion":3}')
        updated = self.inspect()['commands'][0]
        self.assertNotEqual(candidate['token'],updated['token'])
        (self.root/'api').rename(self.base/'outside')
        (self.root/'api').symlink_to(self.base/'outside')
        with patch.object(pc.subprocess,'Popen',side_effect=AssertionError), self.assertRaises(ValueError):
            pc.run(self.root,updated['id'],updated['token'])

    def test_hostile_files_not_followed_or_evaluated(self):
        for path in ('vendor/a','build/out','node_modules/lib','nested','target/generated'):
            self.put(path+'/pom.xml','<java.version>17</java.version>')
        self.put('nested/.git','gitdir: PRIVATE')
        self.put('i18n/ko.ts','<!DOCTYPE TS><TS/>')
        self.put('src/binary.swift','\0abc')
        self.put('examples/hello/main.rb','puts "hello"')
        self.put('app/package.json','{"engines":{"node":"$(touch PRIVATE)"},"packageManager":"pnpm@9","scripts":{"test":"touch PRIVATE"}}')
        self.put('app/package-lock.json','{}')
        self.put('app/.mise.toml','[tools]\nnode = "{{ exec(PRIVATE) }}"')
        (self.root/'app'/'gradle').symlink_to(self.root)
        (self.root/'link').symlink_to(self.root/'nested')
        result = self.inspect(node='20')
        self.assertFalse(result['java'])
        self.assertNotIn('Swift',result['stack'])
        self.assertNotIn('PRIVATE',json.dumps(result))
        self.assertFalse(result['commands'])
        rows = {r['label']:r for r in result['rows']}
        self.assertEqual(rows['Node.js']['state'],'unknown')
        self.assertEqual(rows['패키지 관리자']['state'],'configure')
        self.assertFalse(rows['Ruby']['required'])

    def test_source_only_and_language_matrix_offline(self):
        for name in ('src/Main.m','src/Main.kt','src/Main.scala','src/lib.rs','src/lib.go','src/code.cs','src/app.php',
                     'src/test.rb','tools/run.ps1','docs/index.rst','db/schema.sql','notebook.ipynb','web/tool.dart',
                     'app.ino','prj.conf','main.tf','playbook.yml','app.exs','mod.erl','lib.lua','main.R','app.jl',
                     'main.zig','BUILD.bazel','flake.nix','dbt_project.yml','mkdocs.yml','deno.json'):
            self.put(name)
        self.put('scripts/check','#!/usr/bin/env bash\ntouch PRIVATE')
        result = self.inspect()
        self.assertTrue({'Objective-C','Kotlin','Scala','Rust','Go','.NET','Ruby','PHP','Dart','Shell','PowerShell',
                         '문서','SQL','Jupyter','임베디드','Zephyr','Terraform/OpenTofu','Ansible','Elixir','Erlang','Lua',
                         'R','Julia','Zig','Bazel','Nix','dbt','MkDocs','Deno'} <= set(result['stack']))
        self.assertFalse(result['commands'])
        self.assertFalse((self.root/'PRIVATE').exists())

    def test_ranges_differ_by_ecosystem_and_dynamic_syntax_is_unknown(self):
        for key,actual,expr,want in [('node','20.8.0','<=20','ready'),('python','3.11.8','<=3.11','different'),
                                    ('python','3.12.1','~=3.11.0','different'),('node','0.3.0','^0.2.1','different'),
                                    ('node','20.0.0','>=18 || $(secret)','unknown'),('java','21','${release}','unknown')]:
            with self.subTest(expr=expr):
                self.assertEqual(pc.versions.compare(actual,[expr],key),want)

    def test_scan_limits_report_partial_not_missing(self):
        self.put('deep/deeper/lib/pyproject.toml','[project]')
        with patch.object(pc.modules,'MAX_DEPTH',1):
            result = self.inspect()
        self.assertTrue(any(r['state']=='unknown' and '분석 일부' in r['detail'] for r in result['rows']))
        self.assertNotIn('Python',result['stack'])
