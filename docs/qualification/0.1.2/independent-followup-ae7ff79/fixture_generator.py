"""Independent tiny TIFF corpus; stdlib generator, GDAL numeric oracle.

All products stay beneath this script's /tmp/imageio-012-independent-review* root.
No imageio fixture/writer helpers are used. Consumer imports package root only.
"""
from pathlib import Path
import struct, zlib, json, subprocess, re, sys, hashlib

ROOT = Path(__file__).resolve().parent
FIX = ROOT / 'fixtures'
FIX.mkdir(exist_ok=True)

def make(name, *, big=False, little=True, channels=3, depth=16,
         w=3, h=2, rps=1, tiled=False, predictor=False, signed=False,
         depth_values=None, depth_type=3, planar=1, truncate_depth=False,
         integer_type=4, depth_count=None, zlib_level=0, compress=False, pattern=None):
    endian = '<' if little else '>'
    order = 'little' if little else 'big'
    inline = 8 if big else 4
    unit = depth // 8
    def value(x,y,c):
        if pattern == 'wrap': return ([65535,0,257][x%3]+c*17+y*257) & ((1<<depth)-1)
        if signed and x == y == 0: return [0xffff,0x8000,0x8001][c % 3]
        if depth == 8: return (x*37 + y*83 + c*59 + 251) & 255
        if x == 0: return [255,511,1023][c % 3] + y*519
        if x == 1: return [256,512,1024][c % 3] + y*519
        return ((x*331+y*1021+c*0x1234+254) ^ (x*29+c*17)) & 65535
    values = [value(x,y,c) for y in range(h) for x in range(w) for c in range(channels)]
    def block(x0,y0,bw,bh):
        nums = [value(x,y,c) if x<w and y<h else 0
                for y in range(y0,y0+bh) for x in range(x0,x0+bw) for c in range(channels)]
        if predictor:
            original = nums[:]
            for y in range(bh):
                for x in range(1,bw):
                    for c in range(channels):
                        i=(y*bw+x)*channels+c
                        nums[i]=(original[i]-original[i-channels]) % (1 << depth)
        raw=b''.join(n.to_bytes(unit,order) for n in nums)
        # Stored Deflate remains a real zlib stream, keeping compressed size
        # above raw size to isolate Predictor-2 from the old size guard.
        return zlib.compress(raw,level=zlib_level) if predictor or compress else raw
    if tiled:
        blocks=[block(x,y,16,16) for y in range(0,h,16) for x in range(0,w,16)]
    else:
        blocks=[block(0,y,w,min(rps,h-y)) for y in range(0,h,rps)]
    data_start=2048
    offsets=[]
    position=data_start
    for b in blocks: offsets.append(position);position+=len(b)
    bits=depth_values if depth_values is not None else [depth]*channels
    tags={256:(4,[w]),257:(4,[h]),258:(depth_type,bits),
          259:(3,[8 if predictor or compress else 1]),262:(3,[2 if channels>=3 else 1]),
          277:(3,[channels]),284:(3,[planar])}
    if channels in (2,4): tags[338]=(3,[0])  # Extra component has unspecified semantics.
    if tiled:
        tags.update({322:(4,[16]),323:(4,[16]),324:(integer_type,offsets),325:(integer_type,[len(b) for b in blocks])})
    else:
        tags.update({273:(integer_type,offsets),278:(4,[rps]),279:(integer_type,[len(b) for b in blocks])})
    if predictor: tags[317]=(3,[2])
    if signed: tags[339]=(3,[2]*channels)
    file=bytearray(position)
    file[:2]=b'II' if little else b'MM'
    def pack(pos,fmt,*args):
        blob=struct.pack(endian+fmt,*args);file[pos:pos+len(blob)]=blob
    if big:
        pack(2,'HHHQ',43,8,0,16);pack(16,'Q',len(tags));entry_start=24;entry_size=20
    else:
        pack(2,'HI',42,8);pack(8,'H',len(tags));entry_start=10;entry_size=12
    external=entry_start+entry_size*len(tags)+(8 if big else 4)
    for i,(tag,(kind,nums)) in enumerate(sorted(tags.items())):
        p=entry_start+i*entry_size
        n=len(nums) if not(tag==258 and depth_count is not None) else depth_count
        pack(p,'HH',tag,kind)
        pack(p+4,'Q' if big else 'I',n)
        vp=p+(12 if big else 8)
        blob=struct.pack(endian+{3:'H',4:'I',16:'Q'}[kind]*len(nums),*nums)
        if tag==258 and truncate_depth:
            pack(vp,'Q' if big else 'I',len(file)-2)
        elif len(blob)<=inline:
            file[vp:vp+len(blob)]=blob
        else:
            pack(vp,'Q' if big else 'I',external)
            file[external:external+len(blob)]=blob;external+=len(blob)
    assert external<data_start
    p=data_start
    for b in blocks:file[p:p+len(b)]=b;p+=len(b)
    path=FIX/(name+'.tif');path.write_bytes(file)
    windows=[[0,0,w,h],[1,0,min(w-1,2),h],[w-1,h-1,1,1]]
    if tiled:windows.append([15,1,2,2])
    return {'name':name,'path':str(path),'windows':windows,
            'expected_values':values,'width':w,'height':h,'channels':channels,
            'depth':depth,'order':order,'signed':signed}

def generate():
    cases=[
      make('classic-be-u16-c3-multistrip',little=False),
      make('big-be-u16-c4-inline-long2',big=True,little=False,channels=4),
      make('big-le-u8-c2-inline-short2',big=True,channels=2,depth=8,integer_type=3),
      make('big-be-u16-c3-inline-long8',big=True,little=False,integer_type=16,rps=2),
      make('classic-le-u16-c3-tile-seam',w=17,h=3,tiled=True),
      make('big-be-u16-c4-tile-seam',big=True,little=False,channels=4,w=17,h=3,tiled=True),
      make('classic-le-u16-c3-predictor2',predictor=True),
      make('big-be-u16-c3-predictor2',big=True,little=False,predictor=True),
      make('classic-le-i16-c3',signed=True),
      make('classic-le-u16-c1-predictor2-control',channels=1,predictor=True),
      make('classic-le-i16-c1-control',channels=1,signed=True),
      make('mixed-depths',depth_values=[16,8,16]),
      make('wrong-depth-count',depth_values=[16,16]),
      make('wrong-depth-type',depth_type=4),
      make('truncated-external-depths',truncate_depth=True),
      make('zero-depth',depth_values=[0,0,0]),
      make('unsupported-depth',depth_values=[12,12,12]),
      make('planar-rejected',planar=2),
      make('huge-depth-count',depth_count=0xffffffff),
    ]
    (ROOT/'requests.json').write_text(json.dumps(cases,indent=2)+'\n')
    oracle=[]
    with (ROOT/'oracle.log').open('w') as log:
        subprocess.run(['gdalinfo','--version'],stdout=log,check=True)
        for case in cases[:11]:
            path=Path(case['path']);out=path.with_suffix('.bin')
            cmd=['gdal_translate','-q','-of','ENVI','-co','INTERLEAVE=BIP',str(path),str(out)]
            log.write(repr(cmd)+'\n');log.flush()
            subprocess.run(cmd,stdout=log,stderr=log,check=True)
            header=out.with_suffix('.hdr').read_text()
            order='little' if re.search(r'byte order\s*=\s*0',header) else 'big'
            unit=case['depth']//8
            data=out.read_bytes()
            actual=[int.from_bytes(data[i:i+unit],order,signed=case['signed']) for i in range(0,len(data),unit)]
            expected=[n-65536 if case['signed'] and n>=32768 else n for n in case['expected_values']]
            assert actual==expected,(case['name'],actual,expected)
            oracle.append({'name':case['name'],'gdal_exact':True,'samples':len(actual),'sha256':hashlib.sha256(path.read_bytes()).hexdigest()})
    (ROOT/'oracle.json').write_text(json.dumps(oracle,indent=2)+'\n')
    print('GENERATED',len(cases),'fixtures; GDAL exact native scalar controls:',len(oracle))

def evaluate(output):
    requests={c['name']:c for c in json.loads((ROOT/'requests.json').read_text())}
    results=[]
    for result in json.loads(Path(output).read_text()):
        c=requests[result['name']]
        r={'name':c['name'],'inspect_ok':result['inspect_ok'],'bits':result['bits'],'windows':[]}
        for win in result['windows']:
            w=dict(win);raw=w.pop('data')
            if w['decoded_ok']:
                unit=c['depth']//8
                actual=[int.from_bytes(bytes(raw[i:i+unit]),c['order']) for i in range(0,len(raw),unit)]
                x,y,width,height=w['xywh'];channels=c['channels']
                expected=[c['expected_values'][(yy*c['width']+xx)*channels+cc] for yy in range(y,y+height) for xx in range(x,x+width) for cc in range(channels)]
                w['exact_unsigned_bits']=actual==expected
                w['layout_ok']=(w['sample_stride']==channels*unit and w['row_stride']==width*channels*unit and w['plane_stride']==0 and w['layout']=='interleaved' and w['origin']==[x,y])
                w['size_ok']=w['plan_bytes']==w['reported_bytes']==len(raw)==width*height*channels*unit
                if actual!=expected:
                    first=next(i for i,(a,b) in enumerate(zip(actual,expected)) if a!=b)
                    w['first_mismatch']={'index':first,'expected':expected[first],'actual':actual[first]}
                if c['signed']:w['signed_misclassified']=w['format']=='u16'
            r['windows'].append(w)
        results.append(r)
    dest=Path(output).with_suffix('.summary.json');dest.write_text(json.dumps(results,indent=2)+'\n')
    for r in results:
        print(r['name'], 'inspect='+str(r['inspect_ok']),'; '.join('decode='+w['decode_error']+(' exact='+str(w['exact_unsigned_bits']) if w['decoded_ok'] else '')+(' MISMATCH='+str(w['first_mismatch']) if 'first_mismatch' in w else '') for w in r['windows']))

if __name__=='__main__':
    if len(sys.argv)==1:generate()
    else:evaluate(sys.argv[1])
