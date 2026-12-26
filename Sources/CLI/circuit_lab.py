"""Local KiCad workflow. Only the private working copy is editable."""
import csv
import datetime
import difflib
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
import xml.etree.ElementTree as ET

APP = Path('/Applications/KiCad/KiCad.app/Contents')
SUPPORT = APP / 'SharedSupport'
CLI = next((p for p in (APP / 'MacOS/kicad-cli', Path('/opt/homebrew/bin/kicad-cli'),
                       Path('/usr/local/bin/kicad-cli')) if os.access(p, os.X_OK)), None)
VIEWER = APP / 'Applications/gerbview.app'
REVIEW_ITEMS = {
    'layers': 'GerbView 앞뒷면·동박층·외곽과 드릴 위치',
    'origin': 'mm 단위·절대 원점·좌표 Y축 방향',
    'parts': 'BOM·실장 좌표 수량과 제외 부품',
    'assembly': '앞뒤 조립도·실크·극성·커넥터 방향',
}
COMMANDS = {'ERC': 'sch erc', 'DRC': 'pcb drc', '회로도': 'sch export pdf',
            'BOM': 'sch export bom', '넷리스트': 'sch export netlist', '조립도': 'pcb export pdf',
            'Gerber': 'pcb export gerbers', '드릴': 'pcb export drill', '좌표': 'pcb export pos',
            'STEP': 'pcb export step', '렌더': 'pcb render'}
EXTENSIONS = {'.kicad_pro', '.kicad_sch', '.kicad_pcb', '.kicad_dru', '.kicad_sym', '.kicad_mod',
              '.kicad_wks', '.kicad_worksheet', '.step', '.stp', '.wrl'}
TABLES = ('sym-lib-table', 'fp-lib-table')
TOKEN = re.compile(r'\(|\)|"(?:[^"\\]|\\.)*"|[^\s()"]+')


class Stop(ValueError):
    pass


def require(ok, message):
    if not ok:
        raise Stop(message)


def digest(file):
    h = hashlib.sha256()
    with file.open('rb') as f:
        for block in iter(lambda: f.read(262144), b''):
            h.update(block)
    return h.hexdigest()


def encode(obj):
    return json.dumps(obj, sort_keys=True, ensure_ascii=False, indent=2)


def revision(obj):
    return hashlib.sha256(encode(obj).encode()).hexdigest()


def save(file, obj):
    tmp = file.with_name(uuid.uuid4().hex)
    tmp.write_text(encode(obj))
    tmp.replace(file)


def inventory(root):
    files, busy, external = {}, [], []
    for base, dirs, names in os.walk(root, onerror=lambda e: require(False, '설계 폴더 읽기 실패')):
        for name in dirs[:]:
            path = Path(base, name)
            if path.is_symlink():
                external.append(str(path.relative_to(root)))
                dirs.remove(name)
            elif name.startswith('.') or name.endswith('-backups'):
                dirs.remove(name)
        for name in names:
            path = Path(base, name)
            key = str(path.relative_to(root))
            if name.startswith(('~$', '_autosave-', '#')) or name.endswith(('.lck', '.lock')) or name == '_autosave':
                busy.append(key)
            elif path.suffix.lower() in EXTENSIONS or name in TABLES:
                if path.is_symlink():
                    external.append(key)
                else:
                    require(path.is_file(), '일반 설계 파일만 지원합니다.')
                    files[key] = digest(path)
    return files, sorted(busy), sorted(external)


def copy_design(root, files, output):
    output.mkdir()
    for key, sha in files.items():
        target = output / key
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(root / key, target, follow_symlinks=False)
        require(not target.is_symlink() and digest(target) == sha, '복사 중 판본 변경')


def run(args, folder, seconds=90):
    env = {'HOME': str(folder), 'KICAD_CONFIG_HOME': str(folder / 'config'),
           'PATH': '/usr/bin:/bin', 'LC_ALL': 'C', 'TMPDIR': tempfile.gettempdir()}
    return subprocess.run(args, cwd=folder, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, timeout=seconds, text=True, errors='replace')


def capabilities():
    if not CLI:
        return '없음', []
    with tempfile.TemporaryDirectory() as d:
        base = Path(d)
        version = run([CLI, 'version'], base).stdout.strip()
        supported = []
        for key, cmd in COMMANDS.items():
            probe = run([CLI, *cmd.split(), '--help'], base)
            if not probe.returncode and '--output' in probe.stdout:
                supported.append(key)
                if key == 'DRC' and '--schematic-parity' in probe.stdout:
                    supported.append('정합성')
        return version, supported


def export(base, name, source, target, *options):
    result = run([CLI, *COMMANDS[name].split(), *options, '--output', target, source], base)
    require(not result.returncode and Path(target).exists(), name + ' 실행 실패 · 판본, 파일 형식과 라이브러리를 확인하세요.')


class Form(list):
    """Keep original spans so a placement edit need not reserialize the board."""
    def children(self, tag):
        return (v for v in self if isinstance(v, Form) and v and v[0] == tag)

    def child(self, tag):
        return next(self.children(tag), Form())

    def value(self, tag, default=''):
        f = self.child(tag)
        return f[1] if len(f) > 1 else default

    def prop(self, key):
        return next((v[2] for v in self.children('property') if len(v) > 2 and v[1] == key), '')


def parse(text):
    stack = [Form()]
    for m in TOKEN.finditer(text):
        s = m.group()
        if s == '(':
            item = Form()
            item.start = m.start()
            stack[-1].append(item)
            stack.append(item)
        elif s == ')':
            require(len(stack) > 1, 'KiCad 괄호 오류')
            stack.pop().end = m.end()
        else:
            stack[-1].append(s[1:-1].replace('\\"', '"').replace('\\\\', '\\') if s.startswith('"') else s)
    require(len(stack) == 1 and len(stack[0]) == 1 and isinstance(stack[0][0], Form), 'KiCad 파일 형식 오류')
    return stack[0][0]


def libraries(root, files):
    details, errors = [], []
    tables, used = {}, set()
    for name in files:
        file = root / name
        if file.suffix == '.kicad_sch':
            schematic = parse(file.read_text())
            for symbol in schematic.children('symbol'):
                used.add((TABLES[0], symbol.value('lib_id')))
            for sheet in schematic.children('sheet'):
                value = sheet.prop('Sheetfile') or sheet.prop('Sheet file')
                path = (file.parent / value.replace('${KIPRJMOD}', str(root))).resolve()
                details.append(name + ' → ' + value)
                if not path.is_relative_to(root) or str(path.relative_to(root)) not in files:
                    errors.append('외부 또는 누락 시트: ' + value)
        elif file.name in TABLES:
            for lib in parse(file.read_text()).children('lib'):
                uri = lib.value('uri')
                details.append(lib.value('name') + ' · ' + uri)
                path = resolve_resource(uri, file.parent)
                tables[file.name, lib.value('name')] = path
                if path is None:
                    errors.append('외부 라이브러리: ' + uri)
                elif not path.exists():
                    errors.append('누락 라이브러리: ' + uri)
                if lib.value('type') != 'KiCad':
                    errors.append('외부 형식 사용 금지: ' + lib.value('name'))
        elif file.suffix == '.kicad_pcb':
            text = file.read_text()
            for identifier in re.findall(r'\(footprint\s+"([^"]+)"', text):
                used.add((TABLES[1], identifier))
            for uri in re.findall(r'\(model\s+"([^"]+)"', text):
                path = resolve_resource(uri, file.parent)
                if path is None:
                    errors.append('외부 3D 모델: ' + uri)
                elif not path.exists():
                    details.append('3D 모델 누락: ' + uri)
    for name in TABLES:
        default = SUPPORT / 'template' / name
        if default.is_file() and any(t == name for t, _ in used):
            for lib in parse(default.read_text()).children('lib'):
                key = (name, lib.value('name'))
                if key not in tables:
                    tables[key] = resolve_resource(lib.value('uri'), root)
    fingerprints, symbols = {}, {}
    for table, identifier in sorted(used):
        lib, sep, part = identifier.partition(':')
        if not sep:
            continue
        path = tables.get((table, lib))
        if path is not None and table == TABLES[1]:
            if Path(part).name != part:
                errors.append('외부 부품 경로: ' + identifier)
                continue
            path = path / (part + '.kicad_mod')
        if not path or not path.is_file() or path.is_symlink():
            errors.append('누락 라이브러리·부품: ' + identifier)
            continue
        if path not in fingerprints:
            fingerprints[path] = digest(path)
            if table == TABLES[0]:
                symbols[path] = {symbol[1] for symbol in parse(path.read_text()).children('symbol')}
        if table == TABLES[0] and part not in symbols[path]:
            errors.append('누락 심볼: ' + identifier)
        details.append(identifier + ' · SHA-256 ' + fingerprints[path])
    return details, sorted(set(errors))


def resolve_resource(uri, project):
    if not uri or '://' in uri or Path(uri).is_absolute():
        return None
    value = uri.replace('${KIPRJMOD}', str(project))
    for key, folder in [('SYMBOL', 'symbols'), ('FOOTPRINT', 'footprints'), ('3DMODEL', '3dmodels')]:
        value = re.sub(r'\$\{KICAD\d+_' + key + r'_DIR\}', str(SUPPORT / folder), value)
    path = (project / value).resolve()
    if '${' not in value and (path.is_relative_to(project) or path.is_relative_to(SUPPORT)):
        return path
    return None


def placements(board):
    result = {}
    for fp in board.children('footprint'):
        ref = fp.prop('Reference') or next((s[2] for s in fp.children('fp_text') if s[1] == 'reference'), '')
        if ref:
            result.setdefault(ref, []).append(fp)
    return result


def position(fp):
    at = fp.child('at') or fp.child('position')
    require(len(at) >= 3, '부품 좌표를 읽지 못했습니다.')
    return at


def move(file, ref, x, y):
    raw = file.read_bytes().decode()
    matches = placements(parse(raw)).get(ref, [])
    require(len(matches) == 1, '고유한 부품 참조를 선택하세요.')
    fp = matches[0]
    require('locked' not in fp and fp.value('locked') != 'yes', '잠긴 부품입니다.')
    at = position(fp)
    require(all(math.isfinite(float(v)) and abs(float(v)) < 2000 for v in (x, y)), '좌표 범위 오류')
    coords = '%.6f %.6f' % (float(x), float(y))
    fragment = re.sub(r'^(\(\w+\s+)\S+\s+[^\s)]+', lambda m: m[1] + coords, raw[at.start:at.end])
    tmp = file.with_name(uuid.uuid4().hex)
    tmp.write_bytes((raw[:at.start] + fragment + raw[at.end:]).encode())
    tmp.replace(file)
    return [ref, at[1], at[2]]


def rules(board, pro, limits, issues):
    lines = []
    layers = [v[1] for v in board.child('layers')[1:] if v[1].endswith('.Cu')]
    lines.append('동박층: ' + ', '.join(layers))
    corners, simple, holes, keepouts = [], True, 0, 0
    for item in board:
        if not isinstance(item, Form):
            continue
        if item.value('layer') == 'Edge.Cuts':
            lines.append('외곽 ' + item[0] + ' ' + ' → '.join(' '.join(item.child(k)[1:3]) for k in ('start', 'end', 'center') if item.child(k)))
            if item[0] in ('gr_rect', 'gr_line'):
                corners.extend(tuple(map(float, item.child(k)[1:3])) for k in ('start', 'end'))
            else:
                simple = False
        if item.child('keepout'):
            keepouts += 1
            lines.append('금지 영역: ' + item.value('name') + ' ' + str(item.child('polygon').child('pts')[1:]))
    for fp in board.children('footprint'):
        if any(isinstance(child, Form) and child.value('layer') == 'Edge.Cuts' for child in fp):
            simple = False
        for pad in fp.children('pad'):
            if pad[2] == 'np_thru_hole' or 'MountingHole' in fp[1]:
                holes += 1
                lines.append('장착홀 ' + fp.prop('Reference') + ' · 부품 원점 ' + ' '.join(position(fp)[1:3]) + ' · 드릴 ' + ' '.join(pad.child('drill')[1:3]))
    settings = pro.get('board', {}).get('design_settings', {}).get('rules', {})
    actual = {'layers': len(layers), 'clearance': settings.get('min_clearance'), 'width': settings.get('min_track_width'),
              'via': settings.get('min_via_diameter'), 'drill': settings.get('min_through_hole_diameter')}
    for key in ('diff_pair_gap', 'diff_pair_width'):
        actual[key] = min((c[key] for c in pro.get('net_settings', {}).get('classes', []) if key in c), default=None)
    lines.append('설계 하한(mm): ' + str(actual))
    actual.update(holes=holes, keepouts=keepouts, max_x=None, max_y=None)
    if simple and corners:
        xs, ys = zip(*corners)
        actual.update(max_x=max(xs) - min(xs), max_y=max(ys) - min(ys))
        lines.append('외곽 폭 × 높이: %.4f × %.4f mm' % (actual['max_x'], actual['max_y']))
    else:
        lines.append('외곽 치수 미확인 · STEP에서 곡선·기구를 대조하세요.')
    for key, value in limits.items():
        require(key in actual and 0 <= float(value) < 2000, '제조 조건 이름·수치를 확인하세요.')
        threshold = float(value)
        if actual[key] is None:
            failed = True
        elif key in ('layers', 'holes', 'keepouts'):
            failed = actual[key] != threshold
        elif key in ('max_x', 'max_y'):
            failed = actual[key] > threshold
        else:
            failed = actual[key] < threshold
        if failed:
            issues.append('제조 조건 불일치: %s %s (요구 %s)' % (key, actual[key], value))
    return lines


def pair_lines(text):
    result = {}
    for line in text.splitlines():
        if line.strip():
            k, eq, v = line.partition('=')
            require(eq and k.strip() and v.strip() and k.strip() not in result, '중복 없이 한 줄에 이름=값으로 입력하세요.')
            result[k.strip()] = v.strip()
    return result


def connections(xml, board, spec, issues):
    netlist = ET.parse(xml)
    pins = {(v.get('lib'), v.get('part')): {p.get('num') for p in v.findall('pins/pin')}
            for v in netlist.findall('libparts/libpart')}
    parts = placements(board)
    lines, seen, power, links, signals, adjacent = [], set(), [], [], {}, {}
    for ref, fps in sorted(parts.items()):
        if len(fps) > 1:
            issues.append('중복 참조 ' + ref)
        fp = fps[0]
        lines.append(ref + ' · ' + fp[1] + ' · ' + fp.value('layer') + ' · ' + ' '.join(position(fp)[1:4]) + (' 잠금' if fp.value('locked') == 'yes' else ''))
    for comp in netlist.findall('components/comp'):
        ref = comp.get('ref')
        if ref in seen:
            issues.append('회로 중복 참조 ' + ref)
        seen.add(ref)
        lib = comp.find('libsource')
        if lib is None:
            continue
        key = (lib.get('lib'), lib.get('part'))
        lines.append('%s · %s:%s · %s · %s' % (ref, *key, comp.findtext('value'), comp.findtext('footprint')))
        if ref in parts:
            pads = {pad[1] for pad in parts[ref][0].children('pad') if pad[1]}
            delta = pins.get(key, set()) ^ pads
            if delta:
                issues.append(ref + ' 심볼/패드 핀 차이 ' + ', '.join(sorted(delta)))
    for net in netlist.findall('nets/net'):
        name = net.get('name')
        nodes = net.findall('node')
        endpoints = [n.get('ref') + '.' + n.get('pin') for n in nodes]
        for pin in endpoints:
            signals[pin] = name
        sources = [p for n, p in zip(nodes, endpoints) if 'power_out' in n.get('pintype', '').lower()]
        if sources or re.search(r'VCC|GND|VDD|VBUS|\dV|^\+', name, re.I):
            power.append((', '.join(sources) or '공급원 확인') + ' → ' + name + ' → ' + ', '.join(p for p in endpoints if p not in sources))
        elif 1 < len(nodes) <= 8:
            refs = {n.get('ref') for n in nodes if n.get('ref') in parts}
            for ref in refs:
                adjacent.setdefault(ref, set()).update(refs - {ref})
        links.append(name + ' : ' + ', '.join(endpoints))
    suggestions = []
    for ref, peers in sorted(adjacent.items()):
        fp = parts[ref][0]
        if not peers or fp.value('locked') == 'yes' or 'locked' in fp:
            continue
        coords = [position(parts[p][0]) for p in peers]
        cx, cy = (sum(float(at[i]) for at in coords) / len(coords) for i in (1, 2))
        here = position(fp)
        distance = math.hypot(cx - float(here[1]), cy - float(here[2]))
        if distance > 5:
            suggestions.append('배치 제안 · %s ↔ %s 신호 경로 단축 검토 · 연결 중심 (%.2f, %.2f) mm, 거리 %.2f mm · 간섭 확인 후 이동' %
                               (ref, ', '.join(sorted(peers)), cx, cy, distance))
    maps = [pair_lines(spec.get(k, '')) for k in ('pinmap', 'firmware')]
    for pin in sorted(set(maps[0]) | set(maps[1])):
        values = [signals.get(pin), maps[0].get(pin), maps[1].get(pin)]
        if len(set(values)) != 1:
            issues.append(pin + ' 설계/요구/펌웨어 불일치: ' + ' / '.join(v or '미확인' for v in values))
    return ['전원 트리 제안', *power, '블록 연결표', *links, *suggestions, '부품·배치(mm, °)', *lines]


def inspect(base, source, board_name, out, spec, features):
    out.mkdir()
    pcb = source / board_name
    sch, project = pcb.with_suffix('.kicad_sch'), pcb.with_suffix('.kicad_pro')
    require(sch.is_file() and project.is_file(), '선택한 PCB와 같은 이름의 루트 회로도 및 프로젝트가 필요합니다.')
    issues, warnings, lines = [], [], []
    for key, file in [('ERC', sch), ('DRC', pcb)]:
        report = out / (key + '.json')
        options = ['--format', 'json']
        if key == 'DRC':
            if '정합성' in features:
                options.append('--schematic-parity')
            else:
                issues.append('회로도 정합성 미지원')
        export(base, key, file, report, *options)
        data = json.loads(report.read_text())
        groups = [s['violations'] for s in data['sheets']] if key == 'ERC' else [data['violations'], data['unconnected_items'], data.get('schematic_parity', [])]
        for group in groups:
            for v in group:
                message = key + ' · ' + v['description'] + ' · ' + ', '.join(i['description'] for i in v.get('items', []))
                (issues if v['severity'] == 'error' or (key == 'DRC' and group is not groups[0]) else warnings).append(message)
        ignored = [rule['key'] for rule in data.get('ignored_checks', [])]
        critical = {'clearance', 'shorting_items', 'unconnected_items', 'invalid_outline', 'track_width',
                    'hole_size', 'pin_not_connected', 'duplicate_reference', 'power_pin_not_driven'}
        for rule in sorted(critical.intersection(ignored)):
            issues.append(key + ' 필수 검사 비활성: ' + rule)
        lines.append('%s · %s건 · 무시 규칙 %s' % (key, sum(map(len, groups)), ', '.join(ignored)))
    export(base, '회로도', sch, out / 'schematic.pdf')
    export(base, '넷리스트', sch, out / 'net.xml', '--format', 'kicadxml')
    export(base, 'BOM', sch, out / 'bom.csv', '--exclude-dnp', '--fields', 'Reference,Value,Footprint,QUANTITY,DNP',
           '--labels', 'Refs,Value,Footprint,Qty,DNP', '--ref-delimiter', ',', '--ref-range-delimiter', '')
    board = parse(pcb.read_text())
    lines.append('PCB 형식 ' + board.value('version') + ' · 작성 판본 ' + board.value('generator_version', '미상'))
    lines += rules(board, json.loads(project.read_text()), pair_lines(spec.get('limits', '')), issues)
    lines += connections(out / 'net.xml', board, spec, issues)
    lines += ['요구·검토 근거', encode(spec)]
    for key in ('열', '전원', '신호', 'EMC', '실물 시험'):
        evidence = spec.get(key, '').strip()
        decision = spec.get(key + ' 판정', '미확인') if evidence else '미확인'
        lines.append(key + ' 시험: ' + decision)
        if decision == '실패':
            issues.append(key + ' 시험 실패: ' + evidence)
    save(out / 'review.json', dict(issues=issues, warnings=warnings, lines=lines))
    return issues, warnings, lines


def assembly(board, out):
    parts = placements(board)
    require(all(len(v) == 1 for v in parts.values()), '좌표 대조 실패 · PCB 중복 참조')
    population = {key: fp for key, (fp,) in parts.items() if 'dnp' not in fp.child('attr')}
    expected = {key for key, fp in population.items() if 'exclude_from_pos_files' not in fp.child('attr')}
    counts = {'top': 0, 'bottom': 0}
    refs, bom = set(), set()
    with (out / 'positions.csv').open(encoding='utf-8-sig', newline='') as f:
        for row in csv.DictReader(f):
            ref, side = row['Ref'], row['Side']
            require(ref in expected and ref not in refs, '실장 좌표 중복 또는 대상이 아닌 부품: ' + ref)
            fp = population[ref]
            require(side in counts and fp.value('layer') == {'top': 'F.Cu', 'bottom': 'B.Cu'}[side],
                    '실장 면 불일치: ' + ref)
            x, y = map(float, position(fp)[1:3])
            require(abs(float(row['PosX']) - x) <= 0.00001 and abs(float(row['PosY']) + y) <= 0.00001,
                    '실장 좌표 단위·절대 원점 불일치: ' + ref)
            counts[side] += 1
            refs.add(ref)
    require(expected == refs, '실장 좌표 누락: ' + ', '.join(sorted(expected - refs)))
    with (out / 'bom.csv').open(encoding='utf-8-sig', newline='') as f:
        for row in csv.DictReader(f):
            entries = [s.strip() for s in row['Refs'].split(',')]
            require(all(entries) and len(set(entries)) == len(entries) == int(row['Qty']) and bom.isdisjoint(entries),
                    'BOM 중복 참조 또는 수량 불일치: ' + row['Refs'])
            bom.update(entries)
    required = {key for key, fp in population.items() if 'exclude_from_bom' not in fp.child('attr')}
    require(required == bom.intersection(parts), 'PCB와 BOM 실장 대상 불일치: ' + ', '.join(sorted(required ^ (bom & parts.keys()))))
    return ['앞면 %(top)d · 뒷면 %(bottom)d' % counts, 'BOM 수량 %d' % len(bom),
            '좌표 제외: ' + (', '.join(sorted(parts.keys() - refs)) or '없음'),
            'BOM 제외: ' + (', '.join(sorted(parts.keys() - bom)) or '없음'),
            'BOM/좌표 차이 · 별도 부품과 제외 사유 확인: ' + (', '.join(sorted(refs ^ bom)) or '없음')]


def package(base, pcb, out):
    gerber = out / 'gerber'
    gerber.mkdir()
    export(base, 'Gerber', pcb, str(gerber) + '/', '--no-protel-ext')
    export(base, '드릴', pcb, str(gerber) + '/', '--drill-origin', 'absolute', '--excellon-units', 'mm')
    export(base, '좌표', pcb, out / 'positions.csv', '--format', 'csv', '--units', 'mm', '--side', 'both', '--exclude-dnp')
    for side in ('F', 'B'):
        export(base, '조립도', pcb, out / ('assembly-' + side + '.pdf'), '--layers',
               side + '.Fab,' + side + '.SilkS,Edge.Cuts', '--mode-single')
    files, drills = sorted(gerber.glob('*.gbr')), sorted(gerber.glob('*.drl'))
    require(files and drills, 'Gerber 또는 드릴 누락')
    for drill in drills:
        with drill.open('rb') as f:
            header = f.read(4096)
            f.seek(max(0, drill.stat().st_size - 64))
            require(b'METRIC' in header and f.read().strip().endswith(b'M30'), '드릴 단위·종료 확인 실패')
    functions = []
    for file in files:
        with file.open('rb') as f:
            header = f.read(4096)
            f.seek(max(0, file.stat().st_size - 32))
            require(b'%MOMM*%' in header and b'SameCoordinates,Original' in header and
                    f.read().strip().endswith(b'M02*'), 'Gerber 단위·원점·종료 확인 실패')
            functions.extend(re.findall(rb'%TF\.FileFunction,([^*]+)', header))
    for prefix in (b'Copper,L1,Top', b'Profile'):
        require(any(s.startswith(prefix) for s in functions), '앞면 또는 외곽 Gerber 누락')
    require(any(s.startswith(b'Copper,') and b',Bot' in s for s in functions), '뒷면 Gerber 누락')
    board = parse(pcb.read_text())
    copper = sum(layer[1].endswith('.Cu') for layer in board.child('layers')[1:])
    require(sum(s.startswith(b'Copper,') for s in functions) == copper, '동박층 Gerber 수량 불일치')
    return ['Gerber %d개 · 동박 %d층 · 드릴 %d개 · mm · 절대 원점 · 좌표 Y축 반전' % (len(files), copper, len(drills)),
            *assembly(board, out)]


def hashes(folder):
    result = {}
    for f in folder.rglob('*'):
        require(not f.is_symlink(), '패키지 외부 링크 금지')
        if f.is_file():
            result[str(f.relative_to(folder))] = digest(f)
    return result


def compare(before, after):
    lines = []
    for key in ('bom.csv', 'net.xml'):
        def normalized(path):
            return [s for s in (path / key).read_text().splitlines()
                    if not re.search(r'<(date|source|uri)>', s)]
        lines.extend(difflib.unified_diff(normalized(before), normalized(after), '원본/' + key,
                                        '사본/' + key, lineterm=''))
    return lines or ['BOM·넷리스트 변경 없음']


def ipc(pcb):
    # The optional official binding runs isolated, never from a project or plugin path.
    code = '''from kipy import KiCad
import json, pathlib
b = KiCad(client_name="Maru").get_board()
print(json.dumps([str((pathlib.Path(b.get_project().path)/b.name).resolve()),
    {p.reference_field.text.value:[p.position.x/1e6,p.position.y/1e6] for p in b.get_footprints()}]))'''
    for exe in ('/opt/homebrew/bin/python3', '/usr/local/bin/python3', '/usr/bin/python3'):
        if os.access(exe, os.X_OK):
            p = subprocess.run([exe, '-I', '-B', '-c', code], stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, timeout=8)
            if p.returncode == 0:
                name, live = json.loads(p.stdout)
                require(Path(name) == pcb, 'IPC 편집기에 열린 PCB가 선택한 파일과 다릅니다.')
                saved = {k: list(map(float, position(v[0])[1:3])) for k, v in placements(parse(pcb.read_text())).items()}
                diff = sorted(k for k in set(saved) | set(live) if saved.get(k) != live.get(k))
                return ['IPC 배치 차이: ' + (', '.join(diff) or '없음') + ' · 배선 등 다른 편집은 저장 후 닫아 확인하세요.']
    raise Stop('IPC 미연결 · KiCad API 활성화, 열린 PCB와 시스템 Python의 kicad-python 바인딩을 확인하세요.')


def workspace(token):
    require(re.fullmatch('[0-9a-f]{32}', token), '작업 번호 오류')
    path = Path(tempfile.gettempdir()).resolve() / ('maru-circuit-' + token)
    require(not path.is_symlink(), '작업 폴더 링크 금지')
    return path


def verify(root, expected, allow_busy=False):
    files, busy, external = inventory(root)
    require(not external, '외부 링크를 제거하세요: ' + ', '.join(external))
    require(allow_busy or not busy, '편집기에서 저장하고 닫으세요: ' + ', '.join(busy))
    require(revision(files) == expected, '판본 충돌 · 원본 또는 사본이 변경되었습니다. 다시 읽으세요.')
    return files


def review_gerbers(draft, q):
    require(draft.get('opened') and q.get('opening') == draft['opened']['id'], '이 후보의 Gerber와 드릴을 다시 열고 검토하세요 (재열기 필요).')
    require(q.get('confirmed') is True and set(q.get('checks', [])) == REVIEW_ITEMS.keys(),
            'GerbView 표시와 제조 검토 항목을 모두 대조하고 승인하세요.')
    evidence = q.get('evidence', '').strip()
    require(evidence, '실제로 확인한 면·원점·수량과 제외 사유 등 검토 근거를 기록하세요.')
    return dict(approved=True, gerber_reviewed=True, opened=draft['opened'], checklist=REVIEW_ITEMS,
                evidence=evidence, approved_at=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                files=draft['files'], external_transfer=False)


def perform(action, q):
    root = Path(q['root']).resolve(strict=True)
    require(root.is_dir(), '프로젝트 폴더를 선택하세요.')
    files, busy, external = inventory(root)
    boards = sorted(k for k in files if k.endswith('.kicad_pcb'))
    token = q.get('token', '')
    spec = q.get('spec', {})
    is_copy = bool(token)
    if action == 'scan':
        version, features = capabilities()
        info, errors = libraries(root, files)
        return dict(version=version, features=features, boards=boards, revision=revision(files),
                    files=sorted(files), info=info, issues=errors + ['외부 링크 ' + s for s in external],
                    busy=busy)
    board = q['board']
    require(board in boards, '프로젝트의 PCB를 선택하세요.')
    work = workspace(token or uuid.uuid4().hex)
    editing = work / 'edit'
    metadata = work / 'state.json'
    if is_copy:
        require(metadata.is_file() and not metadata.is_symlink() and editing.is_dir() and not editing.is_symlink(), '작업 사본이 없습니다.')
        state = json.loads(metadata.read_text())
        require(state['root'] == str(root) and state['board'] == board, '다른 프로젝트의 사본입니다.')
        if action == 'discard':
            require(not inventory(editing)[1], '사본 편집기를 닫으세요.')
            shutil.rmtree(work)
            return dict(info=['사본과 임시 산출물을 폐기했습니다.'])
        if action == 'ipc':
            return dict(info=ipc(editing / board))
        require(state['revision'] == revision(files), '원본 판본 충돌 · 사본을 별도 보관하거나 폐기하세요.')
    elif action == 'ipc':
        return dict(info=ipc(root / board))
    else:
        require(action in ('copy', 'check'), '먼저 작업 사본을 만드세요.')
        require(q['revision'] == revision(files), '원본 판본이 변경되었습니다. 다시 읽으세요.')
    require(not external and (not busy or action == 'check'), '외부 링크 또는 미저장 가능성 · 저장하고 닫은 뒤 다시 읽으세요.')
    source = editing if is_copy else root
    selected, locks, links = inventory(editing) if is_copy else (files, busy, external)
    require(not links and (not locks or action == 'check'), '사본 편집기를 닫고 외부 링크를 제거하세요.')
    current = revision(selected)
    if action == 'resume':
        return dict(token=token, current=current, folder=str(editing), spec=state.get('spec', {}),
                    info=['저장된 사본과 조건을 불러왔습니다. 제조본은 다시 대조하고 승인하세요.'])
    if action in ('move', 'undo', 'draft', 'approve', 'reopen', 'model', 'save'):
        require(q.get('current') == current, '사본 판본 변경 · 대조를 다시 실행하세요.')
    details, errors = libraries(source, selected)
    require(not any(e.startswith('외부') for e in errors), '외부 경로 또는 누락 시트 차단: ' + ', '.join(errors))
    if action == 'copy':
        require(not is_copy and not work.is_relative_to(root), '사본 중첩 금지')
        work.mkdir(mode=0o700)
        try:
            copy_design(root, files, editing)
            verify(root, current)
            save(metadata, dict(root=str(root), revision=current, board=board, moves={}, spec=spec))
        except (OSError, ValueError):
            shutil.rmtree(work)
            raise
        return dict(token=work.name[-32:], folder=str(editing), current=current, info=['사본 생성 · KiCad에서 사본만 편집하세요.'])
    require(board in selected, '사본의 PCB 이름이 변경되었습니다.')
    pcb = source / board
    if action == 'save':
        state.update(spec=spec)
        state.pop('draft', None)
        state.pop('review', None)
        save(metadata, state)
        return dict(info=['설계 조건과 검토 근거를 임시 사본에 저장했습니다. 다시 대조하세요.'])
    if action in ('move', 'undo'):
        ref = q['ref'].strip()
        if action == 'undo':
            require(ref in state['moves'], '이 부품의 이전 위치가 없습니다.')
            old, expected = state['moves'][ref]
            fps = placements(parse(pcb.read_text())).get(ref, [])
            require(len(fps) == 1 and list(map(float, position(fps[0])[1:3])) == expected, '이 부품 배치가 변경되어 원복할 수 없습니다.')
            move(pcb, *old)
            del state['moves'][ref]
        else:
            require(q.get('confirmed') is True, '배치 변경을 승인하세요.')
            old = move(pcb, ref, q['x'], q['y'])
            state['moves'][ref] = [old, [round(float(q[k]), 6) for k in ('x', 'y')]]
        save(metadata, state)
        return dict(current=revision(inventory(editing)[0]), info=[ref + ' 배치 변경 · 대조와 검사를 다시 실행하세요.'])
    version, features = capabilities()
    require(CLI and version, 'KiCad CLI를 찾지 못했습니다.')
    review_key = revision([current, spec, version, sorted(details)])
    if action == 'draft':
        require(state.get('review') == review_key, '최신 판본·조건으로 먼저 대조하세요.')
        require(q.get('confirmed') is True and state.get('clear'), '필수 오류를 해결하고 설계 검토를 승인하세요.')
    if action in ('approve', 'reopen'):
        draft = state.get('draft', {})
        require(draft.get('review') == review_key
                and q.get('draft') == draft.get('id'), '검사 판본·조건이 다릅니다. 제조 후보를 다시 생성하세요.')
        folder = work / draft['id']
        require(not folder.is_symlink() and hashes(folder) == draft['files'], '제조 후보 파일 변경 감지')
        require(not errors and state.get('clear'), '필수 오류를 해결한 다음 다시 검사하세요.')
        if action == 'reopen':
            draft.pop('opened', None)
            save(metadata, state)
            require(VIEWER.is_dir(), 'GerbView를 찾지 못했습니다.')
            names = sorted(k for k in draft['files'] if k.startswith('gerber/') and k.endswith(('.gbr', '.drl')))
            result = subprocess.run(['/usr/bin/open', '-n', '-a', VIEWER, *(folder / name for name in names)],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
            require(not result.returncode, 'GerbView 열기 실패')
            require(hashes(folder) == draft['files'], '열기 중 제조 후보 파일 변경 감지')
            draft['opened'] = dict(id=uuid.uuid4().hex, files=names, requested_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
            save(metadata, state)
            return dict(opening=draft['opened']['id'], checklist=REVIEW_ITEMS, files=names,
                        info=['GerbView에 열기를 요청했습니다. 화면에 모든 층과 드릴이 표시되는지 직접 확인하세요.'])
        approval = review_gerbers(draft, q)
        dest = Path(q['destination']).resolve(strict=True)
        require(dest.is_dir() and not dest.is_relative_to(root) and not dest.is_relative_to(work), '원본·사본 밖의 새 저장 위치를 선택하세요.')
        target = dest / ('KiCad-' + draft['id'])
        require(not target.exists(), '이미 확정한 패키지입니다.')
        with tempfile.TemporaryDirectory(dir=dest) as tmp:
            staged = Path(tmp) / 'package'
            shutil.copytree(folder, staged, symlinks=True)
            require(hashes(staged) == draft['files'], '복사 중 제조 파일 변경')
            verify(root, state['revision'])
            verify(editing, current)
            save(staged / 'approval.json', approval)
            staged.rename(target)
        state.pop('draft')
        save(metadata, state)
        return dict(folder=str(target), info=['제조본 확정 · 발주 또는 전송 권한은 포함되지 않습니다.'])
    require(action in ('check', 'review', 'draft', 'model'), '지원하지 않는 작업')
    if not is_copy:
        work.mkdir(mode=0o700)
    folder = work / uuid.uuid4().hex
    with tempfile.TemporaryDirectory(dir=work) as td:
        base = Path(td)
        snap = base / 'design'
        copy_design(source, selected, snap)
        if action == 'model':
            folder.mkdir()
            export(base, 'STEP', snap / board, folder / 'board.step')
            for side in ('top', 'bottom'):
                export(base, '렌더', snap / board, folder / (side + '.png'), '--side', side, '--quality', 'basic')
            info = ['STEP·앞뒷면 렌더 생성 · 장착홀, 높이, 간섭을 실측 조건과 대조하세요.']
            issues, warnings = [], []
        else:
            issues, warnings, info = inspect(base, snap, board, folder, spec, features)
            issues.extend(errors)
            if action == 'review':
                original = base / 'original'
                copy_design(root, files, original)
                _, _, old = inspect(base, original, board, folder / 'original', spec, features)
                changes = list(difflib.unified_diff(old, info, '원본', '사본', lineterm='')) + compare(folder / 'original', folder)
                info = ['변경 파일: ' + ', '.join(sorted(k for k in set(files) | set(selected) if files.get(k) != selected.get(k))), *changes, *info]
                state.update(review=review_key, clear=not issues, spec=spec)
            if action == 'draft':
                require(not issues, '필수 오류를 해결하고 설계 검토를 승인하세요.')
                info = package(base, snap / board, folder)
                save(folder / 'manifest.json', dict(version=version, source=selected, board=board, libraries=details,
                                                     inspection=info, files=hashes(folder), requirements=spec))
        verify(root, revision(files), action == 'check')
        if is_copy:
            verify(editing, current)
    result = dict(current=current, info=info, issues=issues, warnings=warnings, folder=str(folder))
    if action == 'review':
        state.pop('draft', None)
        save(metadata, state)
    if action == 'draft':
        state['draft'] = dict(id=folder.name, review=review_key, files=hashes(folder))
        save(metadata, state)
        result['draft'] = folder.name
    return result


if __name__ == '__main__':
    os.umask(0o077)
    try:
        print(encode(perform(sys.argv[1], json.load(sys.stdin))))
    except Stop as exc:
        sys.exit(str(exc))
    except subprocess.TimeoutExpired:
        sys.exit('KiCad 응답 시간 초과')
    except (OSError, ValueError, KeyError, IndexError, TypeError, AttributeError, ET.ParseError, csv.Error):
        sys.exit('설계 파일·입력 형식 또는 폴더 접근 권한을 확인하세요.')
