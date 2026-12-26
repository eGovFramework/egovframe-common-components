from pathlib import Path
import shutil
import tempfile
import unittest

import circuit_lab as lab


PCB = '''(kicad_pcb (version 20240108) (generator pcbnew)
(layers (0 "F.Cu" signal) (31 "B.Cu" signal) (44 "Edge.Cuts" user))
(gr_rect (start 10 10) (end 50 50) (stroke (width 0.05) (type solid)) (fill none) (layer "Edge.Cuts")))'''
SCHEMATIC = '''(kicad_sch (version 20231120) (generator eeschema)
(uuid 00000000-0000-4000-8000-000000000000) (paper "A4") (lib_symbols))'''


class CircuitTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve() / '한글 경로'
        self.root.mkdir()
        self.pcb = self.root / '기판.kicad_pcb'
        self.pcb.write_text(PCB)
        self.pcb.with_suffix('.kicad_pro').write_text('{}')
        self.pcb.with_suffix('.kicad_sch').write_text(SCHEMATIC)
        self.q = dict(root=str(self.root), board=self.pcb.name, revision=lab.revision(lab.inventory(self.root)[0]))

    def copy(self):
        self.q.update(lab.perform('copy', self.q))
        self.addCleanup(shutil.rmtree, lab.workspace(self.q['token']), True)
        return Path(self.q['folder']) / self.pcb.name

    def test_missing_library_and_external_sheet_never_opened(self):
        (self.root / 'fp-lib-table').write_text('(fp_lib_table (lib (name "A")(type "KiCad")(uri "${KIPRJMOD}/A.pretty")))')
        self.pcb.with_suffix('.kicad_sch').write_text('(kicad_sch (sheet (property "Sheetfile" "../outside.kicad_sch")))')
        files = lab.inventory(self.root)[0]
        errors = lab.libraries(self.root, files)[1]
        self.assertTrue(any('누락 라이브러리' in e for e in errors))
        self.assertTrue(any('누락 시트' in e for e in errors))
        with self.assertRaisesRegex(lab.Stop, '외부 경로'):
            lab.perform('copy', dict(self.q, revision=lab.revision(files)))

    def test_mechanical_and_firmware_mismatch_are_blockers(self):
        issues = []
        board = lab.parse(PCB)
        lab.rules(board, {}, {'max_y': '40', 'max_x': '39', 'holes': '1'}, issues)
        net = self.root / 'net.xml'
        net.write_text('<export><nets><net name="GND"><node ref="J1" pin="1"/></net></nets></export>')
        lab.connections(net, board, {'pinmap': 'J1.1=GND', 'firmware': 'J1.1=VCC'}, issues)
        self.assertTrue(any('max_x' in v for v in issues))
        self.assertFalse(any('max_y' in v for v in issues))
        self.assertTrue(any('holes' in v for v in issues))
        self.assertTrue(any('J1.1' in v and 'VCC' in v for v in issues))

    def test_missing_symbol_in_existing_library(self):
        (self.root / 'sym-lib-table').write_text('(sym_lib_table (lib (name "A")(type "KiCad")(uri "${KIPRJMOD}/A.kicad_sym")))')
        (self.root / 'A.kicad_sym').write_text('(kicad_symbol_lib (symbol "R"))')
        self.pcb.with_suffix('.kicad_sch').write_text('(kicad_sch (symbol (lib_id "A:R")) (symbol (lib_id "A:C")))')
        self.assertEqual(lab.libraries(self.root, lab.inventory(self.root)[0])[1], ['누락 심볼: A:C'])

    def test_resume_conditions_and_reject_different_original(self):
        pcb = self.copy()
        spec = {'pinmap': 'J1.1=GND'}
        lab.perform('save', dict(self.q, spec=spec))
        pcb.write_text(PCB + '\n')
        resumed = lab.perform('resume', self.q)
        self.assertEqual(resumed['spec'], spec)
        self.assertNotEqual(resumed['current'], self.q['current'])
        self.pcb.write_text(PCB + '\n')
        with self.assertRaisesRegex(lab.Stop, '원본 판본'):
            lab.perform('resume', self.q)

    def test_assembly_positions_grouped_quantities_and_exclusions(self):
        board = lab.parse('''(kicad_pcb
            (footprint "X" (property "Reference" "R1") (at 20 25) (layer "F.Cu"))
            (footprint "X" (property "Reference" "R2") (at 10 15) (layer "B.Cu"))
            (footprint "X" (property "Reference" "R3") (attr dnp)))''')
        pos = self.root / 'positions.csv'
        bom = self.root / 'bom.csv'
        rows = 'Ref,PosX,PosY,Side\nR1,20,-25,top\nR2,10,-15,bottom\n'
        pos.write_text(rows)
        bom.write_text('Refs,Qty\n"R1, R2",2\n')
        report = lab.assembly(board, self.root)
        self.assertIn('BOM 제외: R3', report)
        self.assertIn('앞면 1 · 뒷면 1', report)
        for change in (rows.replace('-25', '25'), rows.replace('bottom', 'top'), rows.replace('R2', 'R1')):
            pos.write_text(change)
            with self.assertRaises(lab.Stop):
                lab.assembly(board, self.root)
        pos.write_text(rows)
        for change in ('"R1, R2",1', 'R1,1\nR1,1', '"R1, R2, R3",3'):
            bom.write_text('Refs,Qty\n' + change)
            with self.assertRaises(lab.Stop):
                lab.assembly(board, self.root)

    def test_approval_bound_to_opening_and_all_review_evidence(self):
        draft = dict(opened=dict(id='session'), files={'gerber/front.gbr': 'verified'})
        q = dict(confirmed=True, opening='session', checks=list(lab.REVIEW_ITEMS), evidence='양면 실장 수량 대조')
        for invalid in (dict(opening='prior'), dict(checks=q['checks'][1:]), dict(evidence=' '), dict(confirmed=False)):
            with self.assertRaises(lab.Stop):
                lab.review_gerbers(draft, {**q, **invalid})
        approved = lab.review_gerbers(draft, q)
        self.assertFalse(approved['external_transfer'])
        self.assertEqual(approved['evidence'], q['evidence'])

    def test_lock_and_conflicts_block_edits(self):
        lock = self.root / '~기판.kicad_pcb.lck'
        lock.touch()
        with self.assertRaisesRegex(lab.Stop, '미저장'):
            lab.perform('copy', self.q)
        lock.unlink()
        pcb = self.copy()
        pcb.write_text(PCB + '\n')
        with self.assertRaisesRegex(lab.Stop, '사본 판본'):
            lab.perform('move', self.q)
        self.pcb.write_text(PCB + '\n')
        with self.assertRaisesRegex(lab.Stop, '원본 판본'):
            lab.perform('review', self.q)
        lab.perform('discard', self.q)
        self.assertFalse(pcb.exists())
        self.assertEqual(self.pcb.read_text(), PCB + '\n')

    def test_placement_undo_preserves_rotation_and_other_footprints(self):
        part = '(footprint "X:Y" (at 12 14 90) (property "Reference" "R1") (pad "1" smd rect (at 0 0)))'
        self.pcb.write_text(PCB[:-1] + part + part.replace('R1', 'R2') + ')')
        self.q.update(revision=lab.revision(lab.inventory(self.root)[0]), ref='R1', x='20.5', y='24')
        original = lab.digest(self.pcb)
        pcb = self.copy()
        with self.assertRaisesRegex(lab.Stop, '승인'):
            lab.perform('move', self.q)
        self.q.update(lab.perform('move', dict(self.q, confirmed=True)))
        self.assertIn('(at 20.500000 24.000000 90)', pcb.read_text())
        self.assertIn(part.replace('R1', 'R2'), pcb.read_text())
        lab.perform('undo', self.q)
        self.assertEqual(lab.parse(pcb.read_text())[0], 'kicad_pcb')
        self.assertIn('(at 12.000000 14.000000 90)', pcb.read_text())
        lab.perform('discard', self.q)
        self.assertEqual(original, lab.digest(self.pcb))

    @unittest.skipUnless(lab.CLI and (lab.SUPPORT / 'template/Arduino_Uno').exists(), 'KiCad template unavailable')
    def test_real_erc_drc_failing_pre10_design_blocks_draft(self):
        shutil.copytree(lab.SUPPORT / 'template/Arduino_Uno', self.root, dirs_exist_ok=True)
        self.q.update(board='Arduino_Uno.kicad_pcb', revision=lab.revision(lab.inventory(self.root)[0]))
        self.copy()
        report = lab.perform('review', self.q)
        for prefix in ('ERC', 'DRC'):
            self.assertTrue(any(s.startswith(prefix) for s in report['issues']))
        with self.assertRaisesRegex(lab.Stop, '필수 오류'):
            lab.perform('draft', dict(self.q, confirmed=True))
        self.assertEqual(lab.revision(lab.inventory(self.root)[0]), self.q['revision'])

    @unittest.skipUnless(lab.CLI, 'KiCad unavailable')
    def test_real_gerbers_reopen_and_tamper_gate(self):
        self.copy()
        self.assertEqual(lab.perform('review', self.q)['issues'], [])
        self.q.update(confirmed=True, destination=str(self.root.parent))
        draft = lab.perform('draft', self.q)
        self.q['draft'] = draft['draft']
        with self.assertRaisesRegex(lab.Stop, '재열기'):
            lab.perform('approve', self.q)
        gbr = next((Path(draft['folder']) / 'gerber').glob('*.gbr'))
        self.assertIn('%MOMM*%', gbr.read_text())
        gbr.write_text('M02*')
        with self.assertRaisesRegex(lab.Stop, '파일 변경'):
            lab.perform('approve', self.q)
        self.assertFalse((self.root.parent / ('KiCad-' + draft['draft'])).exists())
        self.assertEqual(lab.revision(lab.inventory(self.root)[0]), self.q['revision'])
