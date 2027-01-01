# trim_profiles.py <Bambu Studio resources> <out folder>: copies only the profile files needed for the 16 printers x 4 nozzles with each printer's default process, Bambu PLA Basic and Generic PETG.
import json,os,sys,shutil
R,O=sys.argv[1:3]; base=R+'/profiles/BBL/'; idx=json.load(open(R+'/profiles/BBL.json'))
P=["P1S","P2S","X1 Carbon","P1P","A1","A1 mini","H2D","H2S","A2L","X1","X1E","H2C","H2D Pro","H3C","P3C","X2D"]
lists={'m':'machine_list','p':'process_list','f':'filament_list','mm':'machine_model_list'}
path={k:{e['name']:e['sub_path'] for e in idx[l]} for k,l in lists.items()}
cache={}
def load(k,n): return cache.setdefault((k,n),json.load(open(base+path[k][n])))
need=set()
def res(k,n):
    need.add((k,n)); j=load(k,n); o={}
    if j.get('inherits'): o.update(res(k,j['inherits']))
    for i in j.get('include') or []:
        if i in path[k]: o.update(res(k,i))
        else: print('include not in list',k,n,i)
    o.update(j); return o
combos=[]; petg={}
def look(k,n): # like res, but without keeping the files
    j=load(k,n); o={}
    if j.get('inherits'): o.update(look(k,j['inherits']))
    for i in j.get('include') or []:
        if i in path[k]: o.update(look(k,i))
    o.update(j); return o
generic={n:o for n in path['f'] if n.startswith('Generic PETG') and 'CF' not in n and 'HF' not in n for o in [look('f',n)] if o.get('instantiation')=='true'}
for p in P:
    need.add(('mm','Bambu Lab '+p))
    for d in ('0.2','0.4','0.6','0.8'):
        n=f'Bambu Lab {p} {d} nozzle'
        if n not in path['m']: print('no such preset:',n); continue
        m=res('m',n); pr=m['default_print_profile']; fi=m['default_filament_profile']; fi=fi[0] if isinstance(fi,list) else fi
        f=res('f',fi); q=res('p',pr)
        ok=(n in f['compatible_printers'],n in q['compatible_printers'])
        if ok!=(True,True) or not fi.startswith('Bambu PLA Basic'): print('check',n,'|',pr,'|',fi,ok)
        fits=[g for g,o in generic.items() if n in o['compatible_printers']]
        if len(fits)!=1: sys.exit(f'not one Generic PETG for {n}: {fits}')
        petg[n]=fits[0]; res('f',fits[0])
        combos.append((p,d,pr,fi))
out=O+'/profiles/BBL/'; os.makedirs(out,exist_ok=True)
new=dict(idx)
for k,l in lists.items():
    new[l]=[e for e in idx[l] if (k,e['name']) in need]
for k,v in new.items():
    if isinstance(v,list) and k not in lists.values(): print('other list',k,len(v))
size=0
for k,n in need:
    s=base+path[k][n]; t=out+path[k][n]; os.makedirs(os.path.dirname(t),exist_ok=True); shutil.copyfile(s,t); size+=os.path.getsize(s)
json.dump(new,open(O+'/profiles/BBL.json','w'),ensure_ascii=False,indent=1)
# The engine knows each printer's own PLA; for PETG the app has to name the preset.
json.dump({'PETG':petg},open(O+'/filaments.json','w'),ensure_ascii=False,indent=1)
print('files',len(need),{l:len(new[l]) for l in lists.values()},'bytes',size,'+ index',os.path.getsize(O+'/profiles/BBL.json'))
shutil.copytree(R+'/flush',O+'/flush')
os.makedirs(O+'/info'); shutil.copyfile(R+'/info/multi_nozzle_rules.json',O+'/info/multi_nozzle_rules.json')
print('printer and nozzle combinations:',len(combos))
