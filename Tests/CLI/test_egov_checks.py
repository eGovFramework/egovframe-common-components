import hashlib
from io import BytesIO
import unittest
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory
from unittest.mock import patch
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

import baseline
import egov_checks as egov
import environment_choices


SQL_SESSION = 'org/apache/ibatis/session/SqlSession'


def class_file(name, source=b'Sample.java', *, field=b'I', method=b'(Ljava/lang/String;I)Ljava/util/List;',
               access=0x0601, interfaces=(13,), other_interface=b'java/io/Serializable'):
    """Java 8 interface with Closeable (#13) and another interface (#25) in its pool."""
    def utf8(value):
        return pack('>BH', 1, len(value)) + value

    return b''.join((
        pack('>IHHH', 0xcafebabe, 0, 52, 27),
        pack('>BH', 7, 2), utf8(name.encode()),
        pack('>BH', 7, 4), utf8(b'java/lang/Object'),
        utf8(b'close'), utf8(b'()V'), utf8(b'SourceFile'), utf8(source),
        utf8(b'DEFAULT'), utf8(field), utf8(b'select'), utf8(method),
        pack('>BH', 7, 14), utf8(b'java/io/Closeable'),
        pack('>BHH', 12, 5, 6), pack('>BHH', 11, 13, 15),  # Closeable.close:()V
        utf8(b'release'), utf8(b'(Ljava/io/Closeable;)V'), utf8(b'Code'),
        utf8(b'MODE'), utf8(b'Ljava/lang/String;'), utf8(b'ConstantValue'),
        pack('>BH', 8, 24), utf8(b'SIMPLE'),
        pack('>BH', 7, 26), utf8(other_interface),
        pack('>4H', access, 1, 3, len(interfaces)), pack(f'>{len(interfaces)}H', *interfaces),
        pack('>H', 2),
        pack('>4H', 0x0019, 9, 10, 0),
        pack('>5HIH', 0x0019, 20, 21, 1, 22, 2, 23),  # String MODE = "SIMPLE"
        pack('>H', 3),
        pack('>4H', 0x0401, 5, 6, 0),
        pack('>4H', 0x0401, 11, 12, 0),
        pack('>5HIHHI', 0x0009, 17, 18, 1, 19, 19, 1, 1, 7),  # static release(Closeable)
        b'\x2a\xb9\x00\x10\x01\x00\xb1', pack('>HH', 0, 0),  # arg.close(); return
        pack('>HHIH', 1, 7, 2, 8),
    ))


class MyBatisPreparation(unittest.TestCase):
    def setUp(self):
        sandbox = TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.home = Path(sandbox.name)
        self.target = self.home/'.m2/repository/org/mybatis/mybatis/3.5.19/mybatis-3.5.19.jar'
        jar = BytesIO()
        with ZipFile(jar, 'w', ZIP_DEFLATED) as archive:
            archive.writestr(SQL_SESSION+'.class', class_file(SQL_SESSION))
        self.data = jar.getvalue()
        env = patch.multiple(egov, HOME=self.home, _MYBATIS_BYTES=len(self.data),
                             _MYBATIS_SHA256=hashlib.sha256(self.data).hexdigest())
        online = patch.object(egov.local_ai, 'require_online')
        https = patch.object(egov, 'HTTPSConnection')
        env.start()
        self.online = online.start()
        self.https = https.start()
        for ctx in (env, online, https):
            self.addCleanup(ctx.stop)
        self.response = self.https.return_value.getresponse.return_value.__enter__.return_value
        self.response.status = 200
        self.response.read.return_value = self.data

    def test_preview_is_local_and_only_an_approved_binary_becomes_ready(self):
        plan = egov.prepare_mybatis()
        self.assertIn('https://repo.maven.apache.org/maven2/org/mybatis/mybatis/3.5.19/mybatis-3.5.19.jar',
                      plan['message'])
        with self.assertRaises(ValueError):
            egov.prepare_mybatis('wrong')
        self.https.assert_not_called()
        self.assertFalse((self.home/'.m2').exists())
        egov.prepare_mybatis(plan['token'])
        self.assertEqual(self.target.read_bytes(), self.data)
        self.assertEqual(egov.inspect(['mybatis'], None)['mybatis'][0], 'ready')
        row = next(row for row in egov.jar_inventory() if row['label'] == 'MyBatis')
        self.assertEqual((row['filename'], row['version'], row['state']), (self.target.name, '3.5.19', 'ready'))
        with self.assertRaises(ValueError):
            egov.prepare_mybatis(plan['token'])
        self.assertEqual(list(self.target.parent.iterdir()), [self.target])

    def test_offline_profile_and_redirect_or_corruption_do_not_publish(self):
        token = egov.prepare_mybatis()['token']
        self.online.side_effect = ValueError('오프라인')
        with self.assertRaisesRegex(ValueError, '오프라인'):
            egov.prepare_mybatis(token)
        self.https.assert_not_called()
        self.online.side_effect = None
        for status, body in [(302, self.data), (200, self.data[:-1]), (200, b'X'+self.data[1:])]:
            self.response.status = status
            self.response.read.return_value = body
            with self.assertRaises(ValueError):
                egov.prepare_mybatis(token)
            self.assertFalse(self.target.exists())

    def test_invalid_class_is_not_published_even_when_download_digest_matches(self):
        jar = BytesIO()
        with ZipFile(jar, 'w') as archive:
            archive.writestr(SQL_SESSION+'.class', b'')
        data = jar.getvalue()
        self.response.read.return_value = data
        with patch.multiple(egov, _MYBATIS_BYTES=len(data), _MYBATIS_SHA256=hashlib.sha256(data).hexdigest()):
            token = egov.prepare_mybatis()['token']
            with self.assertRaisesRegex(ValueError, '필수 클래스'):
                egov.prepare_mybatis(token)
        self.assertEqual(list(self.target.parent.iterdir()), [])

    def test_redirected_or_changed_cache_invalidates_confirmation(self):
        token = egov.prepare_mybatis()['token']
        cache = self.home/'.m2'
        cache.mkdir()
        with self.assertRaises(ValueError):
            egov.prepare_mybatis(token)
        (cache/'repository').symlink_to(self.home)
        with self.assertRaises(ValueError):
            egov.prepare_mybatis()
        self.https.assert_not_called()

    def test_existing_versions_and_concurrent_download_are_not_replaced(self):
        self.target.parent.mkdir(parents=True)
        previous = self.target.parent.parent/'3.5.18/mybatis-3.5.18.jar'
        previous.parent.mkdir()
        previous.write_bytes(self.data)
        token = egov.prepare_mybatis()['token']

        def concurrent_download(limit):
            self.target.write_bytes(b'other writer')
            return self.data

        self.response.read.side_effect = concurrent_download
        with self.assertRaises(ValueError):
            egov.prepare_mybatis(token)
        self.assertEqual(self.target.read_bytes(), b'other writer')
        self.assertEqual(previous.read_bytes(), self.data)
        self.assertEqual(list(self.target.parent.iterdir()), [self.target])


class EgovChecks(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        paths = patch.multiple(egov, HOME=self.root, BREW=self.root/'brew', SYSTEM={'log': self.root/'bin/log'})
        paths.start()
        self.addCleanup(paths.stop)

    def executable(self, name):
        path = self.root/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
        path.chmod(0o700)

    def jar(self, artifact, version, suffix='.jar', entry='org/springframework/web/servlet/DispatcherServlet',
            data=None, compression=ZIP_STORED):
        directory = self.root/'.m2/repository'/artifact/version
        directory.mkdir(parents=True, exist_ok=True)
        path = directory/f'{Path(artifact).name}-{version}{suffix}'
        with ZipFile(path, 'w', compression) as jar:
            jar.writestr(entry+'.class', class_file(entry) if data is None else data)
        return path

    def test_invalid_sql_session_is_unconfirmed_in_both_baseline_views(self):
        valid = class_file(SQL_SESSION)
        for case, data in [
            ('empty', b''),
            ('final interface', class_file(SQL_SESSION, access=0x0611)),
            ('duplicate interface', class_file(SQL_SESSION, interfaces=(13, 13))),
            ('duplicate interface name', class_file(SQL_SESSION, interfaces=(13, 25),
                                                    other_interface=b'java/io/Closeable')),
            ('invalid return type', valid.replace(b'()V', b'()X')),
            ('duplicate method', valid.replace(pack('>4H', 0x0401, 11, 12, 0), pack('>4H', 0x0401, 5, 6, 0))),
            ('duplicate method text', class_file(SQL_SESSION, method=b'()V').replace(b'\x00\x06select', b'\x00\x05close')),
            ('duplicate field', valid.replace(pack('>5HIH', 0x0019, 20, 21, 1, 22, 2, 23),
                                              pack('>4H', 0x0019, 9, 10, 0))),
            ('zero method name', valid.replace(pack('>4H', 0x0401, 5, 6, 0), pack('>4H', 0x0401, 0, 6, 0))),
        ]:
            with self.subTest(case=case):
                self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=data, compression=ZIP_DEFLATED)
                self.assert_unconfirmed_in_both_views()

    def assert_unconfirmed_in_both_views(self):
        jars = baseline.main(['si', 'jars'])
        row = next(row for row in jars if row['label'] == 'MyBatis')
        self.assertEqual((row['filename'], row['state']), ('mybatis-3.5.18.jar', 'unknown'))
        self.assertIn('필수 클래스 확인 불가', row['detail'])

        policies = Path(__file__).resolve().parents[2]/'Resources/Policies'
        local = dict(profile='si', revision='local', rows=[])
        with patch.object(baseline.w, 'BASE', policies), patch.object(baseline, 'policy_root', return_value=None), \
             patch.object(baseline, 'local_report', return_value=(local, {'java': '17'})), \
             patch.object(baseline, 'EXPORTS', self.root/'reports'), \
             patch.object(environment_choices, 'ROOT', self.root/'environment'), \
             patch.object(egov.runtime, '_query', return_value=''):
            report = baseline.main(['si'])
        summary = next(row for row in report['rows'] if row['id'] == 'mybatis')
        self.assertEqual(summary['state'], 'unknown')
        self.assertIn('바이너리 확인 불가', summary['detail'])

    def test_distinct_direct_interfaces_remain_valid(self):
        data = class_file(SQL_SESSION, interfaces=(13, 25))
        self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=data, compression=ZIP_DEFLATED)
        row = next(row for row in baseline.main(['si', 'jars']) if row['label'] == 'MyBatis')
        self.assertEqual(row['state'], 'ready')
        self.assertEqual(egov.inspect(['mybatis'], {})['mybatis'][0], 'ready')

    def test_overloaded_methods_remain_valid(self):
        data = class_file(SQL_SESSION).replace(b'\x00\x06select', b'\x00\x05close')
        self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=data)
        self.assertEqual(egov.inspect(['mybatis'], {})['mybatis'][0], 'ready')

    def test_member_indices_must_reference_the_right_constant_pool_types(self):
        valid = class_file(SQL_SESSION)
        for case, fmt, original, corrupt in [
            ('field name', '>4H', (0x0019, 9, 10, 0), (0x0019, 3, 10, 0)),
            ('field descriptor', '>4H', (0x0019, 9, 10, 0), (0x0019, 9, 0, 0)),
            ('string constant', '>BH', (8, 24), (8, 13)),
            ('method name', '>4H', (0x0401, 11, 12, 0), (0x0401, 27, 12, 0)),
            ('method descriptor', '>4H', (0x0401, 11, 12, 0), (0x0401, 11, 13, 0)),
            ('attribute name', '>HHI', (1, 19, 19), (1, 16, 19)),
            ('interface owner', '>BHH', (11, 13, 15), (11, 14, 15)),
            ('name and type', '>BHH', (11, 13, 15), (11, 13, 6)),
            ('reference descriptor', '>BHH', (12, 5, 6), (12, 5, 10)),
        ]:
            with self.subTest(case=case):
                data = valid.replace(pack(fmt, *original), pack(fmt, *corrupt))
                self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=data)
                self.assertEqual(egov.inspect(['mybatis'], {})['mybatis'][0], 'unknown')

    def test_descriptors_must_consume_exactly_one_complete_signature(self):
        for field in (b'', b'V', b'II', b'()I', b'[V', b'Ljava.lang.String;', b'L/foo;', b'['*256+b'I'):
            with self.subTest(field=field):
                self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=class_file(SQL_SESSION, field=field))
                self.assertEqual(egov.inspect(['mybatis'], {})['mybatis'][0], 'unknown')
        for method in (b'I', b'(I', b'()', b'(V)I', b'([)I', b'()VV', b'(I)[V', b'()Ljava/lang/String',
                       b'(Lfoo//Bar;)I', b'(L;)V', b'()[I;', b'('+b'D'*127+b'I)V'):
            with self.subTest(method=method):
                self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=class_file(SQL_SESSION, method=method))
                self.assertEqual(egov.inspect(['mybatis'], {})['mybatis'][0], 'unknown')

    def test_primitive_object_and_array_descriptors_are_accepted(self):
        for field, method in [(b'J', b'(BCDFIJSZ)V'), (b'Ljava/lang/String;', b'([J[[D)[I'),
                              (b'[[I', b'(Ljava/lang/Object;[[Ljava/lang/String;)[Lorg/example/Row$Item;'),
                              (b'['*255+b'I', b'('+b'D'*126+b'[J[D)V')]:
            with self.subTest(field=field, method=method):
                data = class_file(SQL_SESSION, field=field, method=method)
                self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=data)
                self.assertEqual(egov.inspect(['mybatis'], {})['mybatis'][0], 'ready')

    def test_invalid_or_truncated_class_never_certifies_a_release(self):
        valid = class_file(SQL_SESSION)
        for case, payload in [('random', b'x'*len(valid)), ('fake header', valid[:10]+bytes(len(valid)-10)),
                              ('wrong class', class_file('other/SqlSession')), ('truncated pool', valid[:25]),
                              ('truncated method', valid[:-14]), ('truncated attribute', valid[:-1])]:
            with self.subTest(case=case):
                self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=payload)
                self.assertEqual(egov.inspect(['mybatis'], {})['mybatis'][0], 'unknown')

    def test_bad_crc_cannot_hide_behind_a_structurally_valid_class(self):
        path = self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION)
        path.write_bytes(path.read_bytes().replace(b'Sample.java', b'Broken.java'))
        self.assertEqual(egov.inspect(['mybatis'], {})['mybatis'][0], 'unknown')

    def test_bounded_deflated_class_and_compatible_summary(self):
        valid = class_file(SQL_SESSION)
        self.jar('org/mybatis/mybatis', '3.5.18', entry=SQL_SESSION, data=valid, compression=ZIP_DEFLATED)
        self.jar('org/mybatis/mybatis', '3.5.19', entry=SQL_SESSION,
                 data=class_file(SQL_SESSION, b'Samples.java'), compression=ZIP_DEFLATED)
        with patch.object(egov, '_CLASS_LIMIT', len(valid)):
            rows = [r for r in baseline.main(['si', 'jars']) if r['label'] == 'MyBatis']
            self.assertEqual({r['version']: r['state'] for r in rows}, {'3.5.18': 'ready', '3.5.19': 'unknown'})
            state, detail = egov.inspect(['mybatis'], {})['mybatis']
            self.assertEqual(state, 'ready')
            self.assertIn('3.5.18', detail)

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
        self.jar('org/mybatis/mybatis', '3.5.19', entry=SQL_SESSION)
        self.jar('org/junit/jupiter/junit-jupiter-api', '5.11.1', entry='org/junit/jupiter/api/Test')
        for state, detail in egov.inspect(['spring-mvc', 'rte', 'mybatis', 'junit'], None).values():
            self.assertEqual(state, 'ready')
            self.assertIn('Maven 캐시', detail)
            self.assertIn('구동 미확인', detail)

    def test_junit_requires_a_matching_valid_class_not_just_a_nonempty_file(self):
        artifact = 'org/junit/jupiter/junit-jupiter-api'
        path = self.jar(artifact, '5.10.0')
        self.assertEqual(egov.inspect(['junit'], {})['junit'][0], 'unknown')
        path.write_bytes(b'x')
        self.assertEqual(egov.inspect(['junit'], {})['junit'][0], 'unknown')
        self.jar(artifact, '5.10.0', entry='org/junit/jupiter/api/Test', data=b'x')
        self.assertEqual(egov.inspect(['junit'], {})['junit'][0], 'unknown')
        self.jar('junit/junit', '4.13.2', entry='org/junit/Test')
        state, detail = egov.inspect(['junit'], {})['junit']
        self.assertEqual(state, 'ready')
        self.assertIn('4.13.2', detail)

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
        self.jar(base+'egovframe-rte-ptl-mvc', '5.0.3', entry=entry, data=b'')
        self.jar(base+'org.egovframe.rte.ptl.mvc', '4.3.0', entry=entry)
        self.jar(base+'egovframe-rte-fdl-cmmn', '5.0.2', entry=entry)
        self.jar(base+'egovframe-rte-private-name', '5.0.2', entry=entry)
        self.jar('org/mybatis/mybatis', '3.0-private-name', entry=SQL_SESSION)
        rows = egov.jar_inventory()
        self.assertEqual({row['filename']: row['state'] for row in rows if row['filename']},
                         {'egovframe-rte-ptl-mvc-5.0.2.jar': 'ready',
                          'egovframe-rte-ptl-mvc-5.0.3.jar': 'unknown',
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
