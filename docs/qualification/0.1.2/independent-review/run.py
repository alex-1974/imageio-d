from pathlib import Path
import subprocess, json, os
root=Path(__file__).resolve().parent
deps=[Path('/home/alexander/.dub/packages')/n/v/n/'source' for n,v in [('compression-d','0.3.0'),('transport-d','0.2.1'),('containers-d','0.3.1'),('error-d','0.4.2')]]
runs=[('dmd-floor','dmd-2.111.0','candidate'),('dmd-latest','dmd-2.113.0','candidate'),('ldc-floor','ldc-1.41.0','candidate'),('ldc-latest','ldc-1.43.0','candidate'),('baseline-dmd-floor','dmd-2.111.0','baseline'),('baseline-ldc-latest','ldc-1.43.0','baseline')]
receipt=[]
for label,compiler,revision in runs:
    exe=root/('consumer-'+label)
    cmd=[compiler,'-i','-O','-g','-of='+str(exe),'-od='+str(root/('obj-'+label))]+['-I'+str(p) for p in [root/revision/'source',*deps]]+[str(root/'consumer.d')]
    with (root/('build-'+label+'.log')).open('w') as log:
        log.write(repr(cmd)+'\n');log.flush()
        subprocess.run([compiler,'--version'],cwd=root,stdout=log,stderr=log,check=True)
        subprocess.run(cmd,cwd=root,stdout=log,stderr=log,check=True)
    with (root/(label+'.json')).open('w') as out, (root/('runtime-'+label+'.log')).open('w') as err:
        subprocess.run([str(exe),str(root/'requests.json')],cwd=root,stdout=out,stderr=err,check=True)
    with (root/(label+'-evaluation.log')).open('w') as out:
        subprocess.run(['python3',str(root/'probe.py'),str(root/(label+'.json'))],cwd=root,stdout=out,stderr=out,check=True)
    receipt.append({'label':label,'compiler':compiler,'revision':revision,'build_command':cmd,'flags':'-i -O -g; assertions/bounds enabled','completed':True})
    (root/'run-receipt.json').write_text(json.dumps(receipt,indent=2)+'\n')
    print('COMPLETED',label,flush=True)
