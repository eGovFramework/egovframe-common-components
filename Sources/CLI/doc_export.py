"""Offline Markdown deliverables. stdin: {filename stem: Markdown}; stdout: new directory."""
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata
from contextlib import contextmanager
from datetime import datetime
from pathlib import Path
from xml.sax.saxutils import escape
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile


XML = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
REL = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
MANIFEST = 'SHA256SUMS.txt'


def split_row(line):
    line = line.strip()
    if line.startswith('|'):
        line = line[1:]
    if line.endswith('|') and not line.endswith('\\|'):
        line = line[:-1]
    return [cell.strip().replace('\\|', '|') for cell in re.split(r'(?<!\\)\|', line)]


def parse(markdown):
    lines = markdown.splitlines()
    if lines:
        lines[0] = lines[0].removeprefix('\ufeff')
    blocks = []
    fence = None
    i = 0
    while i < len(lines):
        line = lines[i]
        i += 1
        level = 0
        marker = re.match(r'^ {0,3}(`{3,}|~{3,})', line)
        if fence:
            if marker and marker[1].startswith(fence) and not line[marker.end():].strip():
                fence = None
                continue
        elif marker:
            fence = marker[1]
            continue
        elif '|' in line and i < len(lines) and '|' in lines[i]:
            header, rule = split_row(line), split_row(lines[i])
            if len(header) == len(rule) and all(re.fullmatch(r':?-+:?', cell) for cell in rule):
                rows = [header]
                i += 1
                while i < len(lines) and '|' in lines[i]:
                    rows.append(split_row(lines[i]))
                    i += 1
                width = max(map(len, rows))
                if width > 16384:
                    raise ValueError('표가 Excel의 최대 열 수를 초과합니다.')
                for row in rows:
                    row.extend([''] * (width - len(row)))
                blocks.append(dict(level=-1, rows=rows))
                continue
        if not fence:
            heading = re.match(r'^ {0,3}(#{1,6})\s+(.*)', line)
            if heading:
                level, line = len(heading[1]), heading[2]
        blocks.append(dict(level=level, rows=[[line]]))
    return blocks


def printable(blocks):
    # Split very wide tables into readable column bands on fixed-width pages only.
    for block in blocks:
        rows = block['rows']
        if len(rows[0]) <= 8:
            yield block
        else:
            for start in range(0, len(rows[0]), 8):
                yield dict(level=-1, rows=[row[start:start + 8] for row in rows])


def relationships(items):
    entries = ''.join(f'<Relationship Id="rId{i}" Type="{REL}/{kind}" Target="{path}"/>'
                      for i, (kind, path) in enumerate(items, 1))
    return f'<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">{entries}</Relationships>'


def office(path, parts, types):
    overrides = ''.join(f'<Override PartName="/{name}" ContentType="application/vnd.openxmlformats-officedocument.{kind}+xml"/>'
                        for name, kind in types.items())
    parts['[Content_Types].xml'] = (
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        f'<Default Extension="xml" ContentType="application/xml"/>{overrides}</Types>')
    parts['_rels/.rels'] = relationships([('officeDocument', next(iter(types)))])
    with ZipFile(path, 'x', ZIP_DEFLATED) as package:
        for name, body in parts.items():
            package.writestr(name, XML + body)


def word_paragraph(text, level=0):
    size = 36 if level == 1 else 28 if level else 22
    bold = '<w:b/>' if level else ''
    return ('<w:p><w:r><w:rPr><w:rFonts w:eastAsia="맑은 고딕"/>'
            f'{bold}<w:sz w:val="{size}"/></w:rPr><w:t xml:space="preserve">{escape(text)}</w:t></w:r></w:p>')


def docx(path, blocks):
    body = []
    for block in blocks:
        rows = block['rows']
        if block['level'] != -1:
            body.append(word_paragraph(rows[0][0], block['level']))
            continue
        width = 9360 // len(rows[0])
        borders = ''.join(f'<w:{side} w:val="single" w:sz="4" w:color="AAAAAA"/>'
                          for side in ('top', 'left', 'bottom', 'right', 'insideH', 'insideV'))
        grid = f'<w:gridCol w:w="{width}"/>' * len(rows[0])
        body.append(f'<w:tbl><w:tblPr><w:tblW w:w="9360" w:type="dxa"/><w:tblBorders>{borders}</w:tblBorders></w:tblPr><w:tblGrid>{grid}</w:tblGrid>')
        for i, row in enumerate(rows):
            body.append('<w:tr>' if i else '<w:tr><w:trPr><w:tblHeader/></w:trPr>')
            for cell in row:
                body.append(f'<w:tc><w:tcPr><w:tcW w:w="{width}" w:type="dxa"/></w:tcPr>{word_paragraph(cell, 0 if i else 2)}</w:tc>')
            body.append('</w:tr>')
        body.append('</w:tbl><w:p/>')
    document = ('<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>'
                + ''.join(body) + '</w:body></w:document>')
    office(path, {'word/document.xml': document}, {'word/document.xml': 'wordprocessingml.document.main'})


def column(index):
    label = ''
    while index:
        index, digit = divmod(index - 1, 26)
        label = chr(65 + digit) + label
    return label


def excel_literal(text):
    # Prevent Excel from interpreting literal _xHHHH_ sequences as escaped characters.
    return re.sub(r'_(?=x[0-9a-fA-F]{4}_)', '_x005F_', text)


def check_excel_cell(runs, *, spreadsheetml=False):
    # Each SpreadsheetML escape represents one UTF-16 unit, regardless of XML size.
    units = 0
    for text in runs:
        if spreadsheetml and '_x' in text:
            text = re.sub(r'_x[0-9a-fA-F]{4}_', ' ', text)
        units += len(text.encode('utf-16-le')) // 2
        if units > 32767:
            raise ValueError('Excel의 셀 길이(32,767자) 한도를 초과합니다.')


def xlsx(path, blocks):
    namespace = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
    data = []
    columns = 1
    for block in blocks:
        for row in block['rows']:
            number = len(data) + 1
            if number > 1048576:
                raise ValueError('Excel의 행 수 한도를 초과합니다.')
            columns = max(columns, len(row))
            cells = []
            for index, text in enumerate(row, 1):
                check_excel_cell((text,))
                value = escape(excel_literal(text))
                cells.append(f'<c r="{column(index)}{number}" t="inlineStr"><is><t xml:space="preserve">{value}</t></is></c>')
            data.append(f'<row r="{number}">' + ''.join(cells) + '</row>')
    parts = {
        'xl/workbook.xml': f'<workbook xmlns="{namespace}" xmlns:r="{REL}"><sheets><sheet name="산출물" sheetId="1" r:id="rId1"/></sheets></workbook>',
        'xl/_rels/workbook.xml.rels': relationships([('worksheet', 'worksheets/sheet1.xml')]),
        'xl/worksheets/sheet1.xml': (f'<worksheet xmlns="{namespace}"><cols><col min="1" max="{columns}" width="36" customWidth="1"/></cols>'
                                    '<sheetData>' + ''.join(data) + '</sheetData></worksheet>')}
    office(path, parts, {'xl/workbook.xml': 'spreadsheetml.sheet.main',
                         'xl/worksheets/sheet1.xml': 'spreadsheetml.worksheet'})


HWP = 'http://www.hancom.co.kr/hwpml/2011'


def hwp_header():
    languages = ('HANGUL', 'LATIN', 'HANJA', 'JAPANESE', 'OTHER', 'SYMBOL', 'USER')
    fonts = ''.join(f'<hh:fontface lang="{lang}" fontCnt="1"><hh:font id="0" face="맑은 고딕" type="TTF" isEmbedded="0"/></hh:fontface>' for lang in languages)
    def metric(name, value):
        return f'<hh:{name} ' + ' '.join(f'{lang.lower()}="{value}"' for lang in languages) + '/>'
    metrics = ''.join(metric(name, value) for name, value in [('fontRef', 0), ('ratio', 100), ('spacing', 0), ('relSz', 100), ('offset', 0)])
    def border_fill(index, style):
        edges = ''.join(f'<hh:{side}Border type="{style}" width="0.12 mm" color="#888888"/>'
                        for side in ('left', 'right', 'top', 'bottom'))
        return (f'<hh:borderFill id="{index}" threeD="0" shadow="0" centerLine="NONE" breakCellSeparateLine="0">'
                '<hh:slash type="NONE" Crooked="0" isCounter="0"/><hh:backSlash type="NONE" Crooked="0" isCounter="0"/>'
                f'{edges}<hh:diagonal type="SOLID" width="0.1 mm" color="#000000"/></hh:borderFill>')
    margins = ''.join(f'<hc:{side} value="0" unit="HWPUNIT"/>' for side in ('intent', 'left', 'right', 'prev', 'next'))
    return f'''<hh:head xmlns:hh="{HWP}/head" xmlns:hc="{HWP}/core" version="1.5" secCnt="1">
<hh:beginNum page="1" footnote="1" endnote="1" pic="1" tbl="1" equation="1"/>
<hh:refList><hh:fontfaces itemCnt="7">{fonts}</hh:fontfaces>
<hh:borderFills itemCnt="2">{border_fill(1, 'NONE')}{border_fill(2, 'SOLID')}</hh:borderFills>
<hh:charProperties itemCnt="2"><hh:charPr id="0" height="1100" textColor="#000000" shadeColor="none" useFontSpace="0" useKerning="0" symMark="NONE" borderFillIDRef="1">{metrics}</hh:charPr>
<hh:charPr id="1" height="1500" textColor="#000000" shadeColor="none" useFontSpace="0" useKerning="0" symMark="NONE" borderFillIDRef="1">{metrics}<hh:bold/></hh:charPr></hh:charProperties>
<hh:tabProperties itemCnt="1"><hh:tabPr id="0" autoTabLeft="0" autoTabRight="0"/></hh:tabProperties>
<hh:paraProperties itemCnt="1"><hh:paraPr id="0" tabPrIDRef="0" condense="0" fontLineHeight="0" snapToGrid="1" suppressLineNumbers="0" checked="0">
<hh:align horizontal="LEFT" vertical="BASELINE"/><hh:heading type="NONE" idRef="0" level="0"/>
<hh:breakSetting breakLatinWord="BREAK_WORD" breakNonLatinWord="BREAK_WORD" widowOrphan="0" keepWithNext="0" keepLines="0" pageBreakBefore="0" lineWrap="BREAK"/>
<hh:autoSpacing eAsianEng="0" eAsianNum="0"/><hh:margin>{margins}</hh:margin><hh:lineSpacing type="PERCENT" value="160" unit="HWPUNIT"/>
<hh:border borderFillIDRef="1" offsetLeft="0" offsetRight="0" offsetTop="0" offsetBottom="0" connect="0" ignoreMargin="0"/></hh:paraPr></hh:paraProperties>
<hh:styles itemCnt="1"><hh:style id="0" type="PARA" name="바탕글" engName="Normal" paraPrIDRef="0" charPrIDRef="0" nextStyleIDRef="0" langID="1042" lockForm="0"/></hh:styles>
</hh:refList></hh:head>'''


def hwp_paragraph(content, bold=False):
    return ('<hp:p id="2147483648" paraPrIDRef="0" styleIDRef="0" pageBreak="0" columnBreak="0" merged="0">'
            f'<hp:run charPrIDRef="{int(bold)}">{content}</hp:run></hp:p>')


def hwp_table(rows, number):
    width = 48000 // len(rows[0])
    table = [f'''<hp:tbl id="{number}" zOrder="{number}" numberingType="TABLE" textWrap="TOP_AND_BOTTOM" textFlow="BOTH_SIDES" lock="0" dropcapstyle="None" pageBreak="CELL" repeatHeader="1" rowCnt="{len(rows)}" colCnt="{len(rows[0])}" cellSpacing="0" borderFillIDRef="2" noAdjust="0">
<hp:sz width="{width * len(rows[0])}" widthRelTo="ABSOLUTE" height="{len(rows)*2400}" heightRelTo="ABSOLUTE" protect="0"/>
<hp:pos treatAsChar="1" affectLSpacing="0" flowWithText="1" allowOverlap="0" holdAnchorAndSO="0" vertRelTo="PARA" horzRelTo="COLUMN" vertAlign="TOP" horzAlign="LEFT" vertOffset="0" horzOffset="0"/>
<hp:outMargin left="0" right="0" top="0" bottom="0"/><hp:inMargin left="250" right="250" top="100" bottom="100"/>''']
    for i, row in enumerate(rows):
        table.append('<hp:tr>')
        for j, cell in enumerate(row):
            content = hwp_paragraph(f'<hp:t>{escape(cell)}</hp:t>', i == 0)
            table.append(f'''<hp:tc name="" header="{int(i == 0)}" hasMargin="0" protect="0" editable="1" dirty="0" borderFillIDRef="2">
<hp:subList id="" textDirection="HORIZONTAL" lineWrap="BREAK" vertAlign="CENTER" linkListIDRef="0" linkListNextIDRef="0" textWidth="0" textHeight="0" hasTextRef="0" hasNumRef="0">{content}</hp:subList>
<hp:cellAddr colAddr="{j}" rowAddr="{i}"/><hp:cellSpan colSpan="1" rowSpan="1"/><hp:cellSz width="{width}" height="2400"/><hp:cellMargin left="250" right="250" top="100" bottom="100"/></hp:tc>''')
        table.append('</hp:tr>')
    return ''.join(table) + '</hp:tbl><hp:t/>'


def hwpx(path, blocks, markdown):
    section = [f'<hs:sec xmlns:hs="{HWP}/section" xmlns:hp="{HWP}/paragraph">']
    section.append(hwp_paragraph('''<hp:secPr id="" textDirection="HORIZONTAL" spaceColumns="1134" tabStop="8000" outlineShapeIDRef="0" memoShapeIDRef="0" textVerticalWidthHead="0" masterPageCnt="0">
<hp:grid lineGrid="0" charGrid="0" wonggojiFormat="0"/><hp:startNum pageStartsOn="BOTH" page="0" pic="0" tbl="0" equation="0"/>
<hp:pagePr landscape="WIDELY" width="59528" height="84188" gutterType="LEFT_ONLY"><hp:margin header="2834" footer="2834" gutter="0" left="5664" right="5664" top="4252" bottom="4252"/></hp:pagePr>
</hp:secPr><hp:ctrl><hp:colPr id="" type="NEWSPAPER" layout="LEFT" colCount="1" sameSz="1" sameGap="0"/></hp:ctrl><hp:t/>'''))
    for number, block in enumerate(blocks, 1):
        rows = block['rows']
        content = hwp_table(rows, number) if block['level'] == -1 else f'<hp:t>{escape(rows[0][0])}</hp:t>'
        section.append(hwp_paragraph(content, block['level'] > 0))
    section.append('</hs:sec>')
    parts = {
        'version.xml': '<hv:HCFVersion xmlns:hv="http://www.hancom.co.kr/hwpml/2011/version" tagetApplication="WORDPROCESSOR" major="5" minor="1" micro="0" buildNumber="1" os="2" xmlVersion="1.5" application="MARU" appVersion="1.0"/>',
        'META-INF/container.xml': '<ocf:container xmlns:ocf="urn:oasis:names:tc:opendocument:xmlns:container"><ocf:rootfiles><ocf:rootfile full-path="Contents/content.hpf" media-type="application/hwpml-package+xml"/></ocf:rootfiles></ocf:container>',
        'META-INF/manifest.xml': '<odf:manifest xmlns:odf="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"/>',
        'settings.xml': '<ha:HWPApplicationSetting xmlns:ha="http://www.hancom.co.kr/hwpml/2011/app"><ha:CaretPosition listIDRef="0" paraIDRef="0" pos="0"/></ha:HWPApplicationSetting>',
        'Contents/content.hpf': f'''<opf:package xmlns:opf="http://www.idpf.org/2007/opf/" version="" unique-identifier="" id="">
<opf:metadata><opf:title>{escape(path.stem)}</opf:title><opf:language>ko</opf:language></opf:metadata>
<opf:manifest><opf:item id="header" href="Contents/header.xml" media-type="application/xml"/><opf:item id="section0" href="Contents/section0.xml" media-type="application/xml"/><opf:item id="settings" href="settings.xml" media-type="application/xml"/></opf:manifest>
<opf:spine><opf:itemref idref="header" linear="yes"/><opf:itemref idref="section0" linear="yes"/></opf:spine></opf:package>''',
        'Contents/header.xml': hwp_header(), 'Contents/section0.xml': ''.join(section)}
    with ZipFile(path, 'x', ZIP_DEFLATED) as package:
        package.writestr('mimetype', 'application/hwp+zip', compress_type=ZIP_STORED)
        for name, body in parts.items():
            package.writestr(name, XML + body)
        package.writestr('Preview/PrvText.txt', markdown)


@contextmanager
def pdf_renderer():
    base = Path(__file__).resolve().parent
    if base.name == 'Resources' and base.parent.name == 'Contents':
        yield base.parent / 'Helpers' / 'MaruDocPDF'
    else:
        with tempfile.TemporaryDirectory() as temp:
            helper = Path(temp) / 'MaruDocPDF'
            subprocess.run(['/usr/bin/swiftc', '-parse-as-library', str(base.parent / 'Helpers' / 'DocPDF.swift'), '-o', str(helper)], check=True)
            yield helper


def checksum(file):
    digest = hashlib.sha256()
    with file.open('rb') as source:
        for chunk in iter(lambda: source.read(256 * 1024), b''):
            digest.update(chunk)
    return f'{digest.hexdigest()}  {file.name}\n'


def unique_keys(pairs):
    values = dict(pairs)
    if len(values) != len(pairs):
        raise ValueError('문서 파일명이 중복됩니다.')
    return values


def validate(values):
    if not isinstance(values, dict) or not values:
        raise ValueError('내보낼 문서를 {파일명: Markdown 본문} 형식으로 입력하세요.')
    documents = {}
    seen = set()
    for stem, text in values.items():
        stem = unicodedata.normalize('NFC', stem)
        if (not stem.strip() or stem != stem.strip() or stem.startswith('.') or stem.casefold() in seen
                or re.search(r'[\\/:\x00-\x1f\x7f\ufffe\uffff]', stem) or len(stem.encode()) > 245):
            raise ValueError('중복되거나 유효하지 않은 문서 파일명입니다.')
        if not isinstance(text, str) or not text.strip() or re.search(r'[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]', text):
            raise ValueError('문서 본문이 비어 있거나 허용되지 않는 제어 문자가 포함되어 있습니다.')
        seen.add(stem.casefold())
        documents[stem] = text
    return documents


def export(parent, documents):
    documents = validate(documents)
    if not parent.is_dir():
        raise ValueError('저장할 상위 폴더를 선택하세요.')
    with pdf_renderer() as helper:
        output = Path(tempfile.mkdtemp(prefix=datetime.now().strftime('MARU-%Y%m%d-%H%M%S-'), dir=str(parent.resolve())))
        try:
            files = []
            for stem, text in documents.items():
                blocks = parse(text)
                pages = list(printable(blocks))
                md, word, book, hangul, pdf = [output / f'{stem}.{ext}' for ext in ('md', 'docx', 'xlsx', 'hwpx', 'pdf')]
                with md.open('xb') as stream:
                    stream.write(text.encode())
                docx(word, pages)
                xlsx(book, blocks)
                hwpx(hangul, pages, text)
                with pdf.open('xb') as stream:
                    subprocess.run([str(helper)], input=json.dumps(pages, ensure_ascii=False).encode(), stdout=stream, check=True)
                files.extend([md, word, book, hangul, pdf])
            files.sort(key=lambda path: path.name)
            sums = ''.join(map(checksum, files))
            archive = output / 'MARU.zip'
            with ZipFile(archive, 'x') as package:
                for file in files:
                    package.write(file, file.name, compress_type=ZIP_DEFLATED if file.suffix == '.md' else ZIP_STORED)
                package.writestr(MANIFEST, sums)
            with (output / MANIFEST).open('x', encoding='utf-8') as stream:
                stream.write(sums + checksum(archive))
            return output
        except BaseException:
            shutil.rmtree(output)
            raise


if __name__ == '__main__':
    try:
        if len(sys.argv) != 2:
            raise ValueError('사용법: maru doc-export <저장할 상위 폴더> < 문서.json')
        print(export(Path(sys.argv[1]), json.load(sys.stdin, object_pairs_hook=unique_keys)))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f'문서 내보내기 실패: {error}')
