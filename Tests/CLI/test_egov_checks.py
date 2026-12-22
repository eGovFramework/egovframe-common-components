import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from zipfile import ZipFile

import egov_checks as egov


class EgovChecks(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        paths = patch.multiple(egov, HOME=self.root, BREW=self.root/'brew', SYSTEM={'log': self.root/'bin/log'})
        paths.start()
        self.addCleanup(paths.stop)

    def executable(self, name):
        path = self.root/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
        path.chmod(0o700)

    def jar(self, artifact, version, suffix='.jar', entry='org/springframework/web/servlet/DispatcherServlet'):
        directory = self.root/'.m2/repository'/artifact/version
        directory.mkdir(parents=True, exist_ok=True)
        with ZipFile(directory/f'{Path(artifact).name}-{version}{suffix}', 'w') as jar:
            jar.writestr(entry+'.class', b'cached')

    def test_home_java_is_not_the_ide_configuration(self):
        for version, ide, runtime in [('temurin-21.0.8+9', 'ready', 'ready'),
                                      ('zulu-17.0.16+8.0.LTS', 'different', 'ready'),
                                      ('1.8.0', 'different', 'different'),
                                      ('latest', 'unknown', 'unknown')]:
            rows = egov.inspect(['jdk21', 'jdk17'], {'java': version})
            self.assertEqual((rows['jdk21'][0], rows['jdk17'][0]), (ide, runtime))
        with patch.object(egov.runtime, '_query', return_value=None):
            self.assertEqual(egov.inspect(['jdk17'], None)['jdk17'][0], 'unknown')
        with patch.object(egov.runtime, '_query', return_value=''):
            self.assertEqual(egov.inspect(['jdk17'], {})['jdk17'][0], 'missing')

    def test_macos_default_requires_jdk_and_does_not_override_mise_or_ide(self):
        self.executable('bin/java')
        release = self.root/'release'
        release.write_text('JAVA_VERSION="17.0.8"\n')
        with patch.object(egov.runtime, '_query', return_value=str(self.root)):
            self.assertEqual(egov.inspect(['jdk17'], {})['jdk17'][0], 'missing')
            self.executable('bin/javac')
            rows = egov.inspect(['jdk17', 'jdk21'], None)
            self.assertEqual(rows['jdk17'], ('ready', 'macOS 기본 JDK 17'))
            self.assertEqual(rows['jdk21'][0], 'unknown')
            self.assertEqual(egov.inspect(['jdk17'], {'java': '11'})['jdk17'][0], 'different')
            release.write_text('JAVA_VERSION="1.8.0_282"')
            self.assertEqual(egov.inspect(['jdk17'], None)['jdk17'][0], 'different')

    def test_maven_release_requires_binary_not_sources_or_partial_download(self):
        artifact = 'org/springframework/spring-webmvc'
        for suffix in ('-sources.jar', '.jar.lastUpdated', '.pom'):
            self.jar(artifact, '6.2.0', suffix)
        self.assertEqual(egov.inspect(['spring-mvc'], None)['spring-mvc'][0], 'missing')
        self.jar(artifact, '5.3.39')
        self.assertEqual(egov.inspect(['spring-mvc'], None)['spring-mvc'][0], 'different')
        self.jar(artifact, '6.2.0')
        self.jar('org/egovframe/rte/egovframe-rte-psl-dataaccess', '5.0.0', entry='org/egovframe/rte/psl/dataaccess/EgovAbstractMapper')
        self.jar('org/mybatis/mybatis', '3.5.19', entry='org/apache/ibatis/session/SqlSession')
        self.jar('org/junit/jupiter/junit-jupiter-api', '5.11.1')
        for state, detail in egov.inspect(['spring-mvc', 'rte', 'mybatis', 'junit'], None).values():
            self.assertEqual(state, 'ready')
            self.assertIn('Maven 캐시', detail)
            self.assertIn('구동 미확인', detail)

    def test_inventory_missing_and_non_binary_artifacts(self):
        for suffix in ('-sources.jar', '.jar.lastUpdated', '.pom'):
            self.jar('org/springframework/spring-webmvc', '6.2.0', suffix)
        rows = egov.jar_inventory()
        self.assertEqual({row['label'] for row in rows},
                         {'eGovFrame RTE', 'Spring MVC', 'MyBatis', 'JPA', 'JDBC', '내장 WAS'})
        for row in rows:
            self.assertEqual((row['state'], row['filename'], row['version']), ('missing', '', ''))

    def test_inventory_lists_each_binary_and_keeps_compatible_summary(self):
        artifact = 'org/springframework/spring-webmvc'
        for version in ('5.3.39', '6.2.9', '6.2.10', '7.0.0-RC1', '7.0.0'):
            self.jar(artifact, version)
        (self.root/'.m2/repository'/artifact/'7.0.0/spring-webmvc-7.0.0.jar').write_bytes(b'')
        rows = [row for row in egov.jar_inventory() if row['label'] == 'Spring MVC']
        self.assertEqual({row['version']: row['state'] for row in rows},
                         {'5.3.39': 'different', '6.2.9': 'ready', '6.2.10': 'ready',
                          '7.0.0-RC1': 'unknown', '7.0.0': 'unknown'})
        self.assertEqual(len({row['id'] for row in rows}), len(rows))
        for row in rows:
            self.assertEqual(row['filename'], 'spring-webmvc-'+row['version']+'.jar')
        self.assertIn('6.2.10', egov.inspect(['spring-mvc'], {})['spring-mvc'][1])

    def test_inventory_checks_each_rte_module_and_hides_untrusted_names(self):
        base = 'org/egovframe/rte/'
        entry = base+'ptl/mvc/EgovController'
        self.jar(base+'egovframe-rte-ptl-mvc', '5.0.2', entry=entry)
        self.jar(base+'org.egovframe.rte.ptl.mvc', '4.3.0', entry=entry)
        self.jar(base+'egovframe-rte-fdl-cmmn', '5.0.2', entry=entry)
        self.jar(base+'egovframe-rte-private-name', '5.0.2', entry=entry)
        self.jar('org/mybatis/mybatis', '3.0-private-name', entry='org/apache/ibatis/session/SqlSession')
        rows = egov.jar_inventory()
        self.assertEqual({row['filename']: row['state'] for row in rows if row['filename']},
                         {'egovframe-rte-ptl-mvc-5.0.2.jar': 'ready',
                          'org.egovframe.rte.ptl.mvc-4.3.0.jar': 'different',
                          'egovframe-rte-fdl-cmmn-5.0.2.jar': 'unknown'})
        self.assertNotIn('private-name', str(rows))
        self.assertNotIn('/', str(rows))
        self.assertEqual(next(row['state'] for row in rows if row['label'] == 'MyBatis'), 'unknown')

    def test_jdbc_and_jpa_require_matching_classes_not_a_database_client(self):
        self.jar('org/postgresql/postgresql', '42.7.1')
        self.assertEqual(egov.inspect(['jdbc'], {})['jdbc'][0], 'unknown')
        self.jar('org/postgresql/postgresql', '42.7.2', entry='org/postgresql/Driver')
        self.jar('jakarta/persistence/jakarta.persistence-api', '3.1.0', entry='jakarta/persistence/EntityManager')
        rows = egov.inspect(['jdbc', 'jpa'], {})
        self.assertEqual(rows['jdbc'][0], 'ready')
        self.assertEqual(rows['jpa'][0], 'ready')

    @patch.object(egov.runtime, '_query', return_value='')
    def test_tomcat_distinguishes_package_from_embedded_dependency(self, query):
        artifact = 'org/apache/tomcat/embed/tomcat-embed-core'
        for version in ('10.1.9', '10.1.10'):
            self.jar(artifact, version, entry='org/apache/catalina/startup/Tomcat')
        self.assertEqual(egov.inspect(['was'], None, {'was': 'tomcat'})['was'][0], 'missing')
        state, detail = egov.inspect(['was'], None)['was']
        self.assertEqual(state, 'unknown')
        self.assertIn('tomcat-embed-core 10.1.10', detail)
        self.executable('brew/Cellar/tomcat/11.0.1_1/libexec/bin/catalina.sh')
        (self.root/'brew/opt').mkdir()
        (self.root/'brew/opt/tomcat').symlink_to('../Cellar/tomcat/11.0.1_1')
        self.assertIn('Homebrew Tomcat 11.0.1', egov.inspect(['was'], None)['was'][1])
        self.assertEqual(egov.inspect(['was'], None, {'was': 'jetty'})['was'][0], 'missing')
        self.assertEqual(egov.inspect(['was'], None, {'was': 'embedded'})['was'][0], 'unknown')
        jars = 'p123\0\nn/private/secret/tomcat-embed-core-10.1.10.jar\0'
        query.return_value = jars + '\np124\0\nTST=LISTEN\0'
        self.assertEqual(egov.inspect(['was'], None, {'was': 'embedded'})['was'][0], 'unknown')
        query.return_value = jars + '\nTST=LISTEN\0'
        state, detail = egov.inspect(['was'], None, {'was': 'embedded'})['was']
        self.assertEqual(state, 'ready')
        self.assertIn('사용 중', detail)
        self.assertNotIn('secret', detail)

    @patch.object(egov.runtime, '_query', return_value='')
    def test_jetty_and_gradle_packages(self, query):
        self.executable('brew/Cellar/jetty/12.0.1/libexec/bin/jetty.sh')
        (self.root/'brew/opt').mkdir()
        (self.root/'brew/opt/jetty').symlink_to('../Cellar/jetty/12.0.1')
        self.executable('brew/bin/gradle')
        rows = egov.inspect(['was', 'gradle'], {}, {'was': 'jetty'})
        self.assertEqual(rows['was'][0], 'ready')
        self.assertIn('Jetty 12.0.1', rows['was'][1])
        self.assertEqual(rows['gradle'][0], 'ready')

    def test_selected_products_never_borrow_alternative_evidence(self):
        products = {'database': 'mysql', 'web-server': 'caddy', 'container': 'docker'}
        processes = '/private/secret/postgres\n/private/nginx\n/Applications/OrbStack\n'
        with patch.object(egov.runtime, '_query', return_value=processes), patch.object(egov.runtime, '_installed', return_value=False):
            rows = egov.inspect(products, {}, products)
            self.assertTrue(all(state == 'missing' for state, _ in rows.values()))
            rows = egov.inspect(products, {})
            for key, label in [('database', 'PostgreSQL'), ('web-server', 'Nginx'), ('container', 'OrbStack')]:
                self.assertEqual(rows[key][0], 'ready')
                self.assertIn(label, rows[key][1])
                self.assertNotIn('/', rows[key][1])

    def test_cli_and_driver_do_not_certify_servers(self):
        self.executable('brew/bin/psql')
        self.jar('org/postgresql/postgresql', '42.7.2', entry='org/postgresql/Driver')
        self.executable('brew/bin/docker')
        products = {'database': 'postgres', 'container': 'docker'}
        with patch.object(egov.runtime, '_query', return_value='launchd'), patch.object(
                egov.runtime, '_installed', side_effect=lambda root, *paths: any(
                    (root/path).is_file() for path in paths if not path.startswith('/'))):
            rows = egov.inspect(products, {}, products)
            self.assertEqual(rows['database'][0], 'missing')
            self.assertEqual(rows['container'][0], 'unknown')
            self.assertIn('CLI', rows['container'][1])

    def test_system_log_requires_executable(self):
        self.assertEqual(egov.inspect(['log'], None)['log'][0], 'missing')
        self.executable('bin/log')
        self.assertEqual(egov.inspect(['log'], None)['log'][0], 'ready')
