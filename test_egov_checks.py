import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import egov_checks as egov


class EgovChecks(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        paths = patch.multiple(egov, HOME=self.root, APPLICATIONS=self.root/'system-apps',
                               BREW=self.root/'brew', SYSTEM={'log': self.root/'bin/log'})
        paths.start()
        self.addCleanup(paths.stop)

    def executable(self, name):
        path = self.root/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
        path.chmod(0o700)

    def jar(self, artifact, version, suffix='.jar'):
        directory = self.root/'.m2/repository'/artifact/version
        directory.mkdir(parents=True, exist_ok=True)
        (directory/f'{Path(artifact).name}-{version}{suffix}').write_bytes(b'cached')

    def test_home_java_is_not_the_ide_configuration(self):
        for version, ide, runtime in [('temurin-21.0.8+9', 'ready', 'ready'),
                                      ('zulu-17.0.16+8.0.LTS', 'different', 'ready'),
                                      ('1.8.0', 'different', 'different'),
                                      ('latest', 'unknown', 'unknown')]:
            rows = egov.inspect(['jdk21', 'jdk17'], {'java': version})
            self.assertEqual((rows['jdk21'][0], rows['jdk17'][0]), (ide, runtime))
        self.assertEqual(egov.inspect(['jdk17'], None)['jdk17'][0], 'unknown')
        self.assertEqual(egov.inspect(['jdk17'], {})['jdk17'][0], 'missing')

    def test_maven_release_requires_binary_not_sources_or_partial_download(self):
        artifact = 'org/springframework/spring-webmvc'
        for suffix in ('-sources.jar', '.jar.lastUpdated', '.pom'):
            self.jar(artifact, '6.2.0', suffix)
        self.assertEqual(egov.inspect(['spring-mvc'], None)['spring-mvc'][0], 'missing')
        self.jar(artifact, '5.3.39')
        self.assertEqual(egov.inspect(['spring-mvc'], None)['spring-mvc'][0], 'different')
        self.jar(artifact, '6.2.0')
        self.jar('org/egovframe/rte/egovframe-rte-psl-dataaccess', '5.0.0')
        self.jar('org/mybatis/mybatis', '3.5.19')
        self.jar('org/junit/jupiter/junit-jupiter-api', '5.11.1')
        for state, detail in egov.inspect(['spring-mvc', 'rte', 'mybatis', 'junit'], None).values():
            self.assertEqual(state, 'ready')
            self.assertIn('Maven 캐시', detail)
            self.assertIn('구동 미확인', detail)

    def test_tomcat_distinguishes_package_from_embedded_dependency(self):
        artifact = 'org/apache/tomcat/embed/tomcat-embed-core'
        self.jar(artifact, '10.0.27')
        self.assertEqual(egov.inspect(['tomcat'], None)['tomcat'][0], 'different')
        self.jar(artifact, '10.1.9')
        self.jar(artifact, '10.1.10')
        state, detail = egov.inspect(['tomcat'], None)['tomcat']
        self.assertEqual(state, 'ready')
        self.assertIn('tomcat-embed-core 10.1.10', detail)
        self.executable('brew/Cellar/tomcat/11.0.1_1/libexec/bin/catalina.sh')
        (self.root/'brew/opt').mkdir()
        (self.root/'brew/opt/tomcat').symlink_to('../Cellar/tomcat/11.0.1_1')
        self.assertIn('Homebrew Tomcat 11.0.1', egov.inspect(['tomcat'], None)['tomcat'][1])

    def test_local_app_and_executable_evidence(self):
        (self.root/'system-apps/Slack.app').mkdir(parents=True)
        self.executable('Applications/Visual Studio Code.app/Contents/MacOS/Electron')
        self.executable('brew/bin/prometheus')
        self.executable('bin/log')
        rows = egov.inspect(['ide', 'notify', 'monitor', 'log'], None)
        self.assertEqual(rows['notify'][0], 'missing')
        self.assertEqual(rows['ide'][0], 'ready')
        self.assertEqual(rows['log'][0], 'ready')
        self.assertIn('가동 미확인', rows['monitor'][1])
        self.executable('system-apps/Slack.app/Contents/MacOS/Slack')
        self.assertEqual(egov.inspect(['notify'], None)['notify'][0], 'ready')
