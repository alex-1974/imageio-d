from pathlib import Path
import subprocess, json, hashlib

root=Path(__file__).resolve().parent
deps=[Path('/home/alexander/.dub/packages')/n/v/n/'source' for n,v in [('compression-d','0.3.0'),('transport-d','0.2.1'),('containers-d','0.3.1'),('error-d','0.4.2')]]
cases=json.loads((root/'requests.json').read_text())
assert len(cases)==5
receipt=[]
for label,compiler in [('dmd-floor','dmd-2.111.0'),('ldc-upper','ldc-1.43.0')]:
    exe=root/('consumer-'+label)
    cmd=[compiler,'-i','-O','-g','-of='+str(exe),'-od='+str(root/('obj-'+label))]+['-I'+str(p) for p in [root/'candidate/source',*deps]]+[str(root/'consumer.d')]
    with (root/('build-'+label+'.log')).open('w') as log:
        log.write(repr(cmd)+'\n');log.flush()
        subprocess.run([compiler,'--version'],cwd=root,stdout=log,stderr=log,check=True)
        subprocess.run(cmd,cwd=root,stdout=log,stderr=log,check=True)
    with (root/(label+'.json')).open('w') as out,(root/('runtime-'+label+'.log')).open('w') as err:
        subprocess.run([str(exe),str(root/'requests.json')],cwd=root,stdout=out,stderr=err,check=True)
    results=json.loads((root/(label+'.json')).read_text())
    assert len(results)==5
    summary=[];scalars=0
    for case,result in zip(cases,results):
        assert case['name']==result['name']
        assert result['inspect_ok'] and result['bits']==16
        for win in result['windows']:
            if case['name'].startswith('zero-sampleformat'):
                assert not win['plan_ok'] and not win['decoded_ok'],(label,case['name'],win)
                assert win['plan_error']==win['decode_error']=='unsupportedLayout'
                assert win['data']==[]
            else:
                assert win['plan_ok'] and win['decoded_ok']
                x,y,width,height=win['xywh'];channels=case['channels'];unit=case['depth']//8
                raw=bytes(win['data'])
                actual=[int.from_bytes(raw[i:i+unit],case['order']) for i in range(0,len(raw),unit)]
                expected=[case['expected_values'][(yy*case['width']+xx)*channels+c] for yy in range(y,y+height) for xx in range(x,x+width) for c in range(channels)]
                assert actual==expected
                assert win['format']=='u16' and win['layout']=='interleaved'
                assert win['sample_stride']==channels*unit and win['row_stride']==width*channels*unit and win['plane_stride']==0
                assert win['reported_bytes']==win['plan_bytes']==len(raw)
                assert win['origin']==[x,y]
                scalars+=len(actual)
        summary.append({'name':case['name'],'passed':True,'windows':len(result['windows']),'plan_errors':sorted(set(w['plan_error'] for w in result['windows'])),'decode_errors':sorted(set(w['decode_error'] for w in result['windows']))})
    (root/(label+'.summary.json')).write_text(json.dumps({'cases':summary,'positive_roi_scalars':scalars},indent=2)+'\n')
    receipt.append({'endpoint':label,'compiler':compiler,'build_command':cmd,'passed':True,'fixtures':5,'requests':sum(len(c['windows']) for c in cases),'positive_roi_scalars':scalars,'flags':'-i -O -g; assertions/bounds enabled'})
    (root/'run-receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
    print(label,'PASS: four retained malformed type-zero fixtures reject; absent-tag unsigned fixture exact;',scalars,'positive ROI scalars',flush=True)
