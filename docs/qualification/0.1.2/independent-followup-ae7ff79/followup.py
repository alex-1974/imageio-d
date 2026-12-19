"""Small independent followup; original public consumer and retained generator.
Only the frozen Git archive supplies imageio source. No DUB or shared builds.
"""
from pathlib import Path
import json, struct, subprocess, re, sys, hashlib
import fixture_generator as g

ROOT=Path(__file__).resolve().parent

def tags(data):
    little=data[:2]==b'II'
    order='little' if little else 'big'
    big=int.from_bytes(data[2:4],order)==43
    width=8 if big else 4
    ifd=int.from_bytes(data[8:16] if big else data[4:8],order)
    count=int.from_bytes(data[ifd:ifd+(8 if big else 2)],order)
    start=ifd+(8 if big else 2)
    found={}
    for i in range(count):
        p=start+i*(20 if big else 12)
        tag=int.from_bytes(data[p:p+2],order)
        kind=int.from_bytes(data[p+2:p+4],order)
        n=int.from_bytes(data[p+4:p+(12 if big else 8)],order)
        vp=p+(12 if big else 8)
        found[tag]=(kind,n,vp,p)
    return order,big,width,found

def numbers(data,tag):
    order,big,inline,found=tags(data)
    kind,n,vp,p=found[tag]
    unit={3:2,4:4,16:8}[kind]
    pos=vp if n*unit<=inline else int.from_bytes(data[vp:vp+inline],order)
    return [int.from_bytes(data[pos+i*unit:pos+(i+1)*unit],order) for i in range(n)]

def format_case(base,name,values,kind=3,count=None,truncated=False):
    case=dict(base,name=name)
    data=bytearray(Path(base['path']).read_bytes())
    order,big,inline,found=tags(data)
    _,_,vp,p=found[339]
    n=len(values) if count is None else count
    data[p+2:p+4]=kind.to_bytes(2,order)
    data[p+4:p+(12 if big else 8)]=n.to_bytes(8 if big else 4,order)
    # Physical bytes are SHORT-like even when the declared type is invalid.
    blob=b''.join(x.to_bytes(2,order) for x in values)
    data[vp:vp+inline]=bytes(inline)
    if truncated:
        data[vp:vp+inline]=(len(data)-2).to_bytes(inline,order)
    elif len(blob)<=inline:
        data[vp:vp+len(blob)]=blob
    else:
        pos=len(data)
        data.extend(blob)
        data[vp:vp+inline]=pos.to_bytes(inline,order)
    case['path']=str(g.FIX/(name+'.tif'))
    Path(case['path']).write_bytes(data)
    return case

def generate():
    g.generate()
    old={x['name']:x for x in json.loads((ROOT/'requests.json').read_text())}
    cases=[]
    def add(c,expected):
        c['expect']=expected;cases.append(c);return c
    for name in ['classic-be-u16-c3-multistrip','classic-le-u16-c3-predictor2','big-be-u16-c3-predictor2']:
        add(old[name],'positive')
    for name in ['classic-le-i16-c3','classic-le-i16-c1-control']:
        add(old[name],'reject')
    compact=[]
    for name,options in [
      ('compact-le-strip-wrap',dict(w=19,h=3,rps=2,predictor=True,pattern='wrap')),
      ('compact-big-be-strip-wrap',dict(big=True,little=False,channels=4,w=19,h=3,rps=2,predictor=True,pattern='wrap')),
      ('compact-le-tile-seam',dict(w=17,h=3,tiled=True,predictor=True)),
      ('compact-big-be-tile-seam-wrap',dict(big=True,little=False,channels=4,w=17,h=3,tiled=True,predictor=True,pattern='wrap')),
      ('compact-le-strip-no-predictor',dict(w=19,h=3,rps=2,compress=True,pattern='wrap')),
      ('compact-be-u8-strip',dict(little=False,w=19,h=3,rps=2,depth=8,predictor=True,pattern='wrap')),
    ]:
        case=add(g.make(name,zlib_level=9,**options),'positive')
        data=Path(case['path']).read_bytes()
        tag=325 if options.get('tiled') else 279
        counts=numbers(data,tag)
        if options.get('tiled'):
            raw=[16*16*case['channels']*(case['depth']//8)]*len(counts)
        else:
            raw=[case['width']*min(options['rps'],case['height']-y)*case['channels']*(case['depth']//8) for y in range(0,case['height'],options['rps'])]
        assert all(0<a<b for a,b in zip(counts,raw)),(name,counts,raw)
        compact.append({'name':name,'encoded_block_bytes':counts,'decoded_block_bytes':raw})
    base=old['classic-le-i16-c3']
    add(format_case(base,'explicit-unsigned-external',[1,1,1]),'positive')
    bigbase=g.make('big-be-signed-template',big=True,little=False,signed=True)
    add(format_case(bigbase,'explicit-unsigned-big-inline',[1,1,1]),'positive')
    for name,values,kind,count,truncated in [
      ('mixed-sampleformat',[1,2,1],3,None,False),
      ('float-sampleformat',[3,3,3],3,None,False),
      ('undefined-sampleformat',[4,4,4],3,None,False),
      ('zero-sampleformat-values',[0,0,0],3,None,False),
      ('wrong-sampleformat-count',[1,1],3,None,False),
      ('zero-sampleformat-count',[],3,0,False),
      ('wrong-sampleformat-type',[1,1,1],4,None,False),
      ('zero-sampleformat-type',[2,2,2],0,None,False),
      ('zero-sampleformat-type-and-count',[],0,0,False),
      ('truncated-sampleformat',[1,1,1],3,None,True),
    ]:
        add(format_case(base,name,values,kind,count,truncated),'reject')
    for name,values,kind,count in [
      ('zero-sampleformat-type-big-be',[2,2,2],0,None),
      ('zero-sampleformat-type-and-count-big-be',[],0,0),
      ('zero-sampleformat-count-big-be',[],3,0),
      ('huge-sampleformat-count-big-be',[1,1,1],3,0xffffffffffffffff),
    ]:
        add(format_case(bigbase,name,values,kind,count),'reject')
    # An uncompressed strip with one byte missing must still fail, even
    # though its Deflate counterpart may legitimately be smaller than raw.
    case=dict(old['classic-be-u16-c3-multistrip'],name='uncompressed-short-bytecount',expect='reject')
    case['windows']=[[0,0,case['width'],case['height']],[1,0,2,1],[case['width']-1,0,1,1]]
    data=bytearray(Path(case['path']).read_bytes())
    order,big,inline,found=tags(data)
    kind,n,vp,p=found[279];unit={3:2,4:4,16:8}[kind]
    pos=vp if n*unit<=inline else int.from_bytes(data[vp:vp+inline],order)
    data[pos:pos+unit]=(numbers(data,279)[0]-1).to_bytes(unit,order)
    case['path']=str(g.FIX/(case['name']+'.tif'));Path(case['path']).write_bytes(data)
    cases.append(case)
    (ROOT/'followup-requests.json').write_text(json.dumps(cases,indent=2)+'\n')
    (ROOT/'compact-block-sizes.json').write_text(json.dumps(compact,indent=2)+'\n')
    oracle=[]
    with (ROOT/'followup-oracle.log').open('w') as log:
        subprocess.run(['gdalinfo','--version'],stdout=log,check=True)
        for case in cases:
            if case['expect']!='positive':continue
            path=Path(case['path']);out=path.with_suffix('.oracle')
            subprocess.run(['gdal_translate','-q','-of','ENVI','-co','INTERLEAVE=BIP',str(path),str(out)],stdout=log,stderr=log,check=True)
            hdr=out.with_suffix('.hdr').read_text();order='little' if re.search(r'byte order\s*=\s*0',hdr) else 'big'
            raw=out.read_bytes();unit=case['depth']//8
            actual=[int.from_bytes(raw[i:i+unit],order) for i in range(0,len(raw),unit)]
            assert actual==case['expected_values'],case['name']
            oracle.append({'name':case['name'],'exact_source_scalars':len(actual),'file_sha256':hashlib.sha256(path.read_bytes()).hexdigest()})
    (ROOT/'followup-oracle.json').write_text(json.dumps(oracle,indent=2)+'\n')
    print('Followup cases:',len(cases),'GDAL positive controls:',len(oracle),'compact cases:',len(compact))

def evaluate(label):
    cases=json.loads((ROOT/'followup-requests.json').read_text())
    results=json.loads((ROOT/(label+'.json')).read_text())
    summary=[];samples=0
    assert len(cases)==len(results)
    for case,result in zip(cases,results):
        assert case['name']==result['name']
        failure=[]
        for win in result['windows']:
            if case['expect']=='reject':
                if win['decoded_ok']:failure.append('unexpected successful decode')
                if 'sampleformat' in case['name'] or case['signed'] and case['expect']=='reject':
                    if win['plan_ok']:failure.append('unexpected successful plan')
                continue
            assert win['decoded_ok'] and win['plan_ok'],(label,case['name'],win)
            unit=case['depth']//8;raw=bytes(win['data'])
            actual=[int.from_bytes(raw[i:i+unit],case['order']) for i in range(0,len(raw),unit)]
            x,y,width,height=win['xywh'];channels=case['channels']
            expected=[case['expected_values'][(yy*case['width']+xx)*channels+c] for yy in range(y,y+height) for xx in range(x,x+width) for c in range(channels)]
            assert actual==expected,(label,case['name'],win['xywh'],actual,expected)
            assert win['sample_stride']==channels*unit and win['row_stride']==width*channels*unit and win['plane_stride']==0
            assert win['format']==('u8' if unit==1 else 'u16')
            assert win['reported_bytes']==win['plan_bytes']==len(raw)
            assert win['origin']==[x,y] and win['layout']=='interleaved'
            samples+=len(actual)
        summary.append({'name':case['name'],'expected':case['expect'],'passed':not failure,'observed_issues':sorted(set(failure)),'plan_errors':sorted(set(w['plan_error'] for w in result['windows'])),'decode_errors':sorted(set(w['decode_error'] for w in result['windows']))})
    (ROOT/(label+'.summary.json')).write_text(json.dumps({'exact_roi_scalars':samples,'cases':summary},indent=2)+'\n')
    print(label,'exact ROI scalars:',samples,'unexpected cases:',[c['name'] for c in summary if not c['passed']])

if __name__=='__main__':
    if len(sys.argv)==1:generate()
    else:evaluate(sys.argv[1])
