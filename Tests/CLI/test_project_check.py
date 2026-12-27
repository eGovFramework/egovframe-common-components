import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import project_check as pc


class ProjectCheckTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.project = self.root/'si'/'app'
        self.project.mkdir(parents=True)

    def write(self, name, text):
        path = self.project/name
        path.parent.mkdir(exist_ok=True,parents=True)
        path.write_text(text)
        return path

    def test_lfs_filters_require_tool_only_for_active_rules(self):
        for rule,expected in [('# *.bin filter=lfs',False),('*.log filter=lfs-sample',False),
                              ('*.gguf filter=lfs diff=lfs -text',True)]:
            self.write('.gitattributes',rule)
            with patch.object(pc.shutil,'which',return_value=None):
                rows=pc.inspect(self.project,{})['rows']
            self.assertEqual([(r['required'],r['state']) for r in rows if r['label']=='Git LFS'],
                             [(True,'missing')] if expected else [])

    def test_node_and_private_configuration(self):
        self.write('package.json',json.dumps({'engines':{'node':'>=18 <21'},'packageManager':'pnpm@9.1.2',
            'dependencies':{'vue':'^3.2.0','pg':'9'},'scripts':{'test':'echo PRIVATE; touch unexpected','postinstall':'echo PRIVATE'}}))
        self.write('node_modules/vue/package.json','{"version":"2.7.0"}')
        self.write('.env.example','DATABASE_URL=PRIVATE\nexport MARU_KEY="PRIVATE"\n# PASSWORD=PRIVATE')
        self.write('.env','NEVER_REVEAL=PRIVATE')
        self.write('.mcp.json','{"mcpServers":{"server":{"command":"PRIVATE"}}}')
        self.write('.github/workflows/test.yml','PRIVATE')
        self.write('AGENTS.md','PRIVATE')
        with patch.dict(os.environ,MARU_KEY='PRIVATE'), patch.object(pc.subprocess,'Popen',side_effect=AssertionError):
            report = pc.inspect(self.project,{'node':'22.0.0','pnpm':'9.1.2'})
        rendered = json.dumps(report)
        self.assertNotIn('PRIVATE',rendered)
        self.assertNotIn('NEVER_REVEAL',rendered)
        self.assertNotIn('PASSWORD',rendered)
        self.assertEqual([c['command'] for c in report['commands']],['pnpm run test'])
        rows = {r['label']:r for r in report['rows']}
        for label in ('Node.js','vue'):
            self.assertEqual(rows[label]['state'],'different')
        self.assertEqual(rows['CI/CD']['state'],'unknown')
        for label in ('MARU_KEY','pnpm','MCP','작업 지침'):
            self.assertEqual(rows[label]['state'],'ready')
        self.assertEqual(rows['PostgreSQL']['route'],13)
        self.assertFalse(report['java'])

    def test_wrapper_only_after_fresh_approval(self):
        self.write('pom.xml','<java.version>17</java.version><groupId>org.egovframe</groupId>')
        wrapper = self.write('mvnw','#!/bin/sh\necho "$1" > result\nexit 7\n')
        wrapper.chmod(0o700)
        report = pc.inspect(self.project,{'java':'temurin-17.0.8'})
        self.assertTrue(report['java'])
        self.assertIn('eGovFrame',report['stack'])
        self.assertNotIn('Tomcat',report['stack'])
        cmd = report['commands'][1]
        with self.assertRaises(ValueError):
            pc.run(self.project,cmd['id'],'')
        with self.assertRaises(ValueError):
            pc.run(self.project,'0',cmd['token'])
        wrapper.write_text(wrapper.read_text()+'# changed\n')
        with self.assertRaises(ValueError):
            pc.run(self.project,cmd['id'],cmd['token'])
        self.assertFalse((self.project/'result').exists())
        updated = pc.inspect(self.project,{})['commands'][1]
        result = pc.run(self.project,updated['id'],updated['token'])
        self.assertEqual(result['code'],7)
        self.assertEqual((self.project/'result').read_text(),'test\n')

    def test_approval_covers_test_edits_additions_and_removals(self):
        self.write('pyproject.toml','[project]\nname="demo"')
        self.write('tests/test_a.py','')
        test = self.write('tests/test_z.py','raise Exception("a")')
        def approval():
            return pc.inspect(self.project,{})['commands'][0]
        first = approval()
        original = test.stat()
        test.write_text('raise Exception("b")')
        os.utime(test,ns=(original.st_atime_ns,original.st_mtime_ns))
        with self.assertRaisesRegex(ValueError,'다시 점검'):
            pc.run(self.project,first['id'],first['token'])
        edited = approval()
        extra = self.write('tests/helpers/data.csv','one')
        added = approval()
        self.assertNotEqual(added['token'],edited['token'])
        extra.unlink()
        self.assertNotEqual(added['token'],approval()['token'])
        self.write('tests/__pycache__/test_a.pyc','ignored')
        self.assertEqual(edited['token'],approval()['token'])

    def test_incomplete_test_tree_cannot_authorize_execution(self):
        self.write('pyproject.toml','[project]\nname="demo"')
        test = self.write('tests/test_demo.py','pass')
        with patch.object(pc.modules,'MAX_DEPTH',0):
            report = pc.inspect(self.project,{})
            self.assertFalse(report['commands'])
            self.assertIn('차단',report['commandBlock'])
        (test.parent/'test_link.py').symlink_to(test)
        self.assertFalse(pc.inspect(self.project,{})['commands'])

    def test_only_the_declared_test_module_owns_nested_tests(self):
        self.write('pyproject.toml','[project]\nname="demo"')
        self.write('tests/pyproject.toml','[project]\nname="checks"')
        self.write('tests/integration/test_bad.py','raise AssertionError()')
        command, = pc.inspect(self.project,{})['commands']
        self.assertEqual(command['module'],'tests')

    def test_pytest_comments_do_not_switch_runners(self):
        self.write('test_demo.py','import unittest')
        self.write('requirements.txt','# no pytest dependency needed\nrequests # not pytest')
        project = self.write('pyproject.toml','[project]\nname="demo" # pytest')
        report = pc.inspect(self.project,{})
        command, = report['commands']
        self.assertNotIn('pytest',command['argv'])
        self.assertNotIn('pytest',[r['label'] for r in report['rows']])
        project.write_text('[project]\ndependencies=["demo @ https://example.org/w#v", "pytest"]')
        command, = pc.inspect(self.project,{})['commands']
        self.assertEqual(command['argv'][-2:],('-m','pytest'))

    def test_empty_requirements_cannot_hide_a_pipfile_test_dependency(self):
        self.write('requirements.txt','')
        self.write('Pipfile','[dev-packages]\npytest = "*"')
        command, = pc.inspect(self.project,{})['commands']
        self.assertEqual(command['argv'][-2:],('-m','pytest'))

    def test_multiple_manifests_links_and_ranges(self):
        self.write('pyproject.toml','[project]\nrequires-python = ">=3.10,<3.13"\ndependencies = ["pytest","ruff"]')
        self.write('mise.toml','[tools]\nnode = "20"\n[env]\njava = "PRIVATE"')
        self.write('Package.swift','// swift-tools-version: 5.9\n.testTarget()')
        self.write('go.mod','module demo\ngo 1.22')
        self.write('Cargo.toml','[package]')
        self.write('Demo.csproj','<Project/>')
        self.write('CMakeLists.txt','project(demo)\nenable_testing()')
        self.write('compose.yml','services:\n  model:\n    image: ollama/ollama')
        self.write('Brewfile','brew "libpq"\nsystem "touch unexpected"')
        (self.project/'pom.xml').symlink_to(self.project/'go.mod')
        report = pc.inspect(self.project,{'python':'3.11.0','node':'22.1.0'})
        self.assertFalse(report['java'])
        self.assertTrue({'Swift','Rust','Go','C/C++','Docker','.NET','로컬 LLM'} <= set(report['stack']))
        rows = {r['label']:r for r in report['rows']}
        self.assertEqual(rows['Python']['state'],'ready')
        self.assertEqual(rows['Node.js']['state'],'different')
        self.assertEqual(rows['libpq']['route'],10)
        self.assertFalse((self.project/'unexpected').exists())

    def test_default_java_template_and_commented_node_pin_agree_with_runtime(self):
        java = 'temurin-21.0.13.1+2.0.LTS'
        self.write('pom.xml','<project><java.version>21</java.version></project>')
        self.write('mise.toml','[tools]\njava = "'+java+'"\n')
        self.write('package.json','{}')
        self.write('.nvmrc','22 # test\n')
        requirements = {}
        pc.runtime.inspect(self.project,{},requirements)
        with patch.object(pc.shutil,'which',return_value=None):
            rows = {r['label']:r for r in pc.inspect(self.project,{'java':java,'node':'22.1.0'})['rows']}
        for key,label,pin in [('java','JDK',java),('node','Node.js','22')]:
            self.assertIn(pin,requirements[key])
            self.assertEqual(rows[label]['state'],'ready')
            self.assertIn(pin,[e['requested'] for e in rows[label]['evidence']])

    def test_pin_file_comments_preserve_line_and_ambiguous_values_are_not_ready(self):
        self.write('package.json','{}')
        def node(text):
            self.write('.nvmrc',text)
            return next(r for r in pc.inspect(self.project,{'node':'22.1.0'})['rows'] if r['label']=='Node.js')
        row = node('# lts\n\nv20 # pinned\n')
        self.assertEqual((row['state'],row['evidence'][0]['line']),('different',3))
        for text in ('22\n20\n','# only a comment\n','','22.0.0-rc.1 # test'):
            self.assertEqual(node(text)['state'],'unknown',text)

    def test_apple_shims_need_selected_tools_and_sdk(self):
        self.write('App.swift','import Foundation')
        self.write('helper.c','int main(void) { return 0; }')
        self.write('Makefile','ci:\n\ttrue\n')
        root = self.root/'CommandLineTools'
        def inspect():
            with patch.object(pc.sys,'platform','darwin'), patch.object(pc,'_developer_dir',return_value=root), \
                 patch.object(pc.shutil,'which',side_effect=lambda name:'/usr/bin/'+name if name in ('swift','clang','make','xcodebuild') else None):
                report = pc.inspect(self.project,{})
                return {r['label']:r['state'] for r in report['rows']}, report['commands']
        rows, commands = inspect()
        self.assertEqual([rows[name] for name in ('Swift','Clang','Make','Xcode · macOS SDK')],['unknown']*4)
        self.assertFalse(commands[0]['available'])
        for name in ('swift','clang','make'):
            tool = root/'usr/bin'/name
            tool.parent.mkdir(parents=True,exist_ok=True)
            tool.touch(mode=0o755)
        sdk = root/'SDKs/MacOSX.sdk'
        sdk.mkdir(parents=True)
        (sdk/'SDKSettings.json').write_text('{}')
        rows, commands = inspect()
        self.assertEqual([rows[name] for name in ('Swift','Clang','Make','Xcode · macOS SDK')],['ready']*4)
        self.assertTrue(commands[0]['available'])
        self.write('App.xcodeproj/project.pbxproj','{}')
        rows, commands = inspect()
        self.assertEqual(rows['Xcode · macOS SDK'],'configure')
        self.assertFalse(next(c for c in commands if c['command']=='xcodebuild build')['available'])

    def test_sources_folder_declares_toolchains(self):
        self.write('Makefile','build:\n\ttrue\ntest-cli:\n\ttrue\n')
        for name in ('App/Main.swift','CLI/tool.py','CLI/hook.ts','Helpers/run.c'):
            self.write('Sources/'+name,'')
        self.write('tests/CLI/test_tool.py','')
        report = pc.inspect(self.project,{})
        self.assertEqual(report['stack'],['Node.js','Python','Swift','C/C++'])
        rows = {r['label']:r for r in report['rows']}
        self.assertEqual({k:(rows[k]['source'],rows[k]['required']) for k in ('Python','Swift','Clang')},
                         {'Python':('Sources/CLI/tool.py',True),'Swift':('Sources/App/Main.swift',True),
                          'Clang':('Sources/Helpers/run.c',False)})
        self.assertEqual([c['command'] for c in report['commands']],['make build','make test-cli'])

    def test_sources_scan_finds_deep_code_but_ignores_links_and_bundled_scripts(self):
        outside = self.root/'outside'
        outside.mkdir()
        (outside/'App.swift').touch()
        self.write('Sources/Web/page.js','')
        self.write('Sources/App/Deep/tool.py','')
        (self.project/'Sources/Linked').symlink_to(outside)
        (self.project/'Sources/App.swift').symlink_to(outside/'App.swift')
        self.assertEqual(pc.inspect(self.project,{})['stack'],['Python'])
        (self.project/'Sources').rename(self.root/'moved')
        (self.project/'Sources').symlink_to(self.root/'moved')
        self.assertEqual(pc.portfolio.source_files(self.project),({},[]))

    def test_manifest_makes_helper_scripts_optional(self):
        self.write('Package.swift','// swift-tools-version: 5.9')
        self.write('Sources/App/generate.py','')
        self.write('Sources/App/hook.ts','')
        rows = {r['label']:r for r in pc.inspect(self.project,{})['rows']}
        self.assertEqual({k:rows[k]['required'] for k in ('Swift','Python','Node.js')},
                         {'Swift':True,'Python':False,'Node.js':False})
        self.write('CMakeLists.txt','project(demo)')
        self.assertIn('Node.js',pc.inspect(self.project,{})['stack'])
        self.write('Sources/App/hook.ts','<?xml version="1.0"?><TS version="2.1"/>')
        self.assertNotIn('Node.js',pc.inspect(self.project,{})['stack'])

    def test_nested_dotnet_project_matches_inventory(self):
        self.write('Sources/App/App.csproj','<Project/>')
        report = pc.inspect(self.project,{})
        self.assertIn('.NET',report['stack'])
        self.assertEqual([c['command'] for c in report['commands']],
                         ['dotnet build','dotnet test'])
        self.assertEqual({c['module'] for c in report['commands']},{'Sources/App'})
        self.write('Demo.sln','Microsoft Visual Studio Solution File')
        self.assertEqual([c['command'] for c in pc.inspect(self.project,{})['commands']],['dotnet build','dotnet test'])

    @unittest.skipIf(os.geteuid()==0,'root can read every folder')
    def test_unreadable_source_folder_keeps_other_results(self):
        self.write('package.json','{}')
        self.write('Sources/App/Main.swift','')
        private = self.write('Sources/Private/tool.py','').parent
        private.chmod(0)
        self.addCleanup(private.chmod,0o700)
        report = pc.inspect(self.project,{})
        self.assertEqual(report['stack'],['Node.js','Swift'])
        self.assertEqual([(r['source'],r['state'],r['required']) for r in report['rows'] if r['label']=='소스 폴더'],
                         [('Sources/Private','unknown',False)])
        item = pc.portfolio.describe(('si',self.project),{})
        self.assertFalse(item['attention'])
        self.assertTrue({'Node','Swift'} <= set(item['stack']))

    def test_missing_policy_explains_connection(self):
        import studio
        with patch.object(studio.w,'BASE',self.root), patch.object(studio.w,'repo',side_effect=ValueError()):
            with self.assertRaisesRegex(ValueError,'chezmoi-dotfiles를 연결'):
                pc.main([str(self.project)])

    def test_custom_xcode_and_unverified_version(self):
        self.write('Package.swift','// swift-tools-version: 6.0')
        root = self.root/'Xcode Beta.app/Contents/Developer'
        tool = root/'Toolchains/XcodeDefault.xctoolchain/usr/bin/swift'
        tool.parent.mkdir(parents=True)
        tool.touch(mode=0o755)
        sdk = root/'Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk'
        sdk.mkdir(parents=True)
        (sdk/'SDKSettings.json').write_text('{}')
        with patch.object(pc,'_developer_dir',return_value=root), patch.object(pc.sys,'platform','darwin'), \
             patch.object(pc.shutil,'which',return_value='/usr/bin/swift'):
            report = pc.inspect(self.project,{})
        rows = {row['label']:row for row in report['rows']}
        self.assertEqual(rows['Swift']['state'],'unknown')
        self.assertEqual(rows['Xcode · macOS SDK']['state'],'ready')
        self.assertTrue(report['commands'][0]['available'])

    def test_venv_and_ci_are_independent_of_required_total(self):
        self.write('test_sample.py','import unittest')
        before = pc.inspect(self.project,{'python':'3.11'})
        self.write('.venv/bin/python','#!/bin/sh\nexit 1\n').chmod(0o755)
        self.write('.github/workflows/ci.yml','name: CI')
        after = pc.inspect(self.project,{'python':'3.11'})
        for report, state in ((before,'configure'),(after,'ready')):
            rows = {r['label']:r for r in report['rows']}
            self.assertEqual((report['ready'],report['required']),(1,1))
            self.assertEqual(rows['가상환경']['state'],state)
            self.assertEqual(rows['CI/CD']['state'],'unknown')
        self.assertEqual(after['commands'][0]['argv'][0],'.venv/bin/python')

    def test_reject_outside_and_unapproved_paths(self):
        import studio
        (self.root/'si/link').symlink_to(self.project)
        with patch.object(studio,'policy',return_value={'projects':['si']}),patch.object(pc.portfolio,'project_root',return_value=self.root):
            for path in (self.root,self.project.parent,self.root/'si/link',self.project/'..'):
                with self.assertRaises(ValueError):
                    pc.main([str(path)])
            with self.assertRaises(ValueError):
                pc.main(['run',str(self.project),'0'])


if __name__=='__main__':
    unittest.main()
