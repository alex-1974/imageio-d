"""Public native TIFF carry/endian/layout and rejected SampleFormat controls.

Fixtures originate from the separately commissioned reader's independent
stdlib TIFF generator. GDAL checks positive native values; imageio is never
used to encode its own oracle. Run with the built public consumer executable.
"""
from pathlib import Path
import json
import re
import subprocess
import sys
import tempfile
import fixture_generator as fixture

with tempfile.TemporaryDirectory(prefix='imageio-native-tiff-') as directory:
    root = Path(directory)
    fixture.ROOT = root
    fixture.FIX = root / 'fixtures'
    fixture.FIX.mkdir()
    fixture.generate()
    cases = json.loads((root / 'requests.json').read_text())
    positive = {c['name'] for c in cases[:8] + cases[9:10]}
    for big in [False, True]:
        for little in [False, True]:
            for channels in [1, 2, 3, 4]:
                for tiled in [False, True]:
                    for level in [0, 9]:
                        name = f'pred-{big}-{little}-{channels}-{tiled}-{level}'
                        cases.append(fixture.make(name, big=big, little=little,
                            channels=channels, tiled=tiled, predictor=True,
                            w=17 if tiled else 9, h=3, zlib_level=level))
                        positive.add(name)
    for values, kind, accepted in [([1,1,1],3,True), ([1,2,1],3,False),
            ([3,3,3],3,False), ([4,4,4],3,False), ([0,0,0],3,False),
            ([1,1],3,False), ([1,1,1],4,False)]:
        name = f'format-{values}-{kind}'
        cases.append(fixture.make(name, format_values=values, format_type=kind))
        if accepted:
            positive.add(name)
    scalar_count = 0
    # A present invalid type zero must not be confused with an absent tag.
    for big in [False, True]:
        for little in [False, True]:
            for empty in [False, True]:
                case = fixture.make(f'format-type-zero-{big}-{little}-{empty}',
                    big=big,little=little,format_values=[] if empty else [2,2,2])
                path = Path(case['path'])
                data = bytearray(path.read_bytes())
                order = 'little' if little else 'big'
                offset, size, count_size = (16,20,8) if big else (8,12,2)
                count = int.from_bytes(data[offset:offset+count_size],order)
                for i in range(count):
                    p = offset + count_size + i*size
                    if int.from_bytes(data[p:p+2],order)==339:
                        data[p+2:p+4]=b'\0\0'
                        break
                else:
                    raise AssertionError('missing negative SampleFormat tag')
                path.write_bytes(data)
                cases.append(case)
    for case in cases:
        if case['name'] not in positive:
            continue
        path = Path(case['path'])
        raw = path.with_suffix('.oracle')
        subprocess.check_call(['gdal_translate','-q','-of','ENVI','-co',
            'INTERLEAVE=BIP',str(path),str(raw)])
        header = raw.with_suffix('.hdr').read_text()
        order = 'little' if re.search(r'byte order\s*=\s*0',header) else 'big'
        data = raw.read_bytes()
        unit = case['depth'] // 8
        actual = [int.from_bytes(data[i:i+unit],order) for i in range(0,len(data),unit)]
        assert actual == case['expected_values'], case['name']
        scalar_count += len(actual)
    # Include independently generated invalid coordinates, not only valid crops.
    boundary = dict(cases[0], name='invalid-region', windows=
        [[0,0,0,1], [cases[0]['width'],0,1,1], [0,0,1,0], [2**62,0,1,1]])
    cases.append(boundary)
    requests = root / 'all-requests.json'
    requests.write_text(json.dumps(cases))
    results = json.loads(subprocess.check_output([str(Path(sys.argv[1]).resolve()),
        str(requests)],text=True))
    assert len(results) == len(cases)
    comparisons = 0
    for case, result in zip(cases, results):
        assert case['name'] == result['name']
        for win in result['windows']:
            if case['name'] not in positive:
                assert not win['decoded_ok'], case['name']
                if case['signed'] or case['name'].startswith('format-'):
                    assert not win['plan_ok'] and win['decode_error']=='unsupportedLayout'
                if case['name'] == 'invalid-region':
                    assert not win['plan_ok'] and win['decode_error']=='invalidRegion'
                continue
            assert win['decoded_ok'] and win['plan_ok'], (case['name'],win)
            unit = case['depth'] // 8
            raw = bytes(win['data'])
            actual = [int.from_bytes(raw[i:i+unit],case['order'])
                for i in range(0,len(raw),unit)]
            x,y,width,height = win['xywh']
            channels = case['channels']
            expected = [case['expected_values'][(yy*case['width']+xx)*channels+c]
                for yy in range(y,y+height) for xx in range(x,x+width) for c in range(channels)]
            assert actual == expected, (case['name'],win['xywh'])
            assert win['sample_stride']==channels*unit
            assert win['row_stride']==width*channels*unit and win['plane_stride']==0
            assert win['layout']=='interleaved' and win['origin']==[x,y]
            assert win['format']==('u8' if unit==1 else 'u16')
            assert win['reported_bytes']==win['plan_bytes']==len(raw)
            comparisons += len(actual)
    print(f'NATIVE_TIFF_REVIEW_REGRESSION=PASS; {len(cases)} cases, '
        f'{len(positive)} GDAL native controls/{scalar_count} scalars, '
        f'{comparisons} decoded whole/ROI scalar comparisons')

    # Technical metadata only: do not traverse/admit child directories. These
    # independent byte-level fixtures separately exercise absent vs present0.
    metadata = []
    expected_metadata = []
    for big in [False, True]:
        for little in [False, True]:
            for count in [None, 0, 1, 2, 'invalid-type-zero']:
                present = count is not None
                size = 1 if count == 'invalid-type-zero' else count
                case = fixture.make(f'subifd-{big}-{little}-{count}', big=big,
                    little=little, format_values=([0]*size if present else None),format_type=4)
                if present:
                    path = Path(case['path']); data = bytearray(path.read_bytes())
                    order = 'little' if little else 'big'
                    offset, stride, count_size = (16,20,8) if big else (8,12,2)
                    entries = int.from_bytes(data[offset:offset+count_size],order)
                    for i in range(entries):
                        p = offset + count_size + i*stride
                        if int.from_bytes(data[p:p+2],order)==339:
                            data[p:p+2]=(330).to_bytes(2,order)
                            if count == 'invalid-type-zero': data[p+2:p+4]=bytes(2)
                            break
                    else: raise AssertionError('missing generator tag')
                    path.write_bytes(data)
                metadata.append(case); expected_metadata.append((present,size or 0))
    requests.write_text(json.dumps(metadata))
    results = json.loads(subprocess.check_output([str(Path(sys.argv[1]).resolve()),str(requests)],text=True))
    assert len(results)==len(metadata)==20
    for case,result,expected in zip(metadata,results,expected_metadata):
        assert result['inspect_ok'] and (result['has_sub_ifds'],result['sub_ifd_count'])==expected,case['name']
        for window in result['windows']:
            assert window['plan_ok'] and window['decoded_ok'],case['name']
            assert (window['plan_has_sub_ifds'],window['plan_sub_ifd_count'])==expected,case['name']
            assert (window['decoded_has_sub_ifds'],window['decoded_sub_ifd_count'])==expected,case['name']
    print('SUBIFD_METADATA=PASS;20 classic/BigTIFF endian/presence/count controls; no child traversal')
