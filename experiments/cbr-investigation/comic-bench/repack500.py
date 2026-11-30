import zipfile, subprocess, pathlib, json
root=pathlib.Path(__file__).resolve().parent
source=root/'unique500'
files=[source/f'page{i}.jpg' for i in range(1,191)]
result=[]
for method,name in [(zipfile.ZIP_STORED,'stored'),(zipfile.ZIP_DEFLATED,'deflated')]:
    path=root/f'big500-{name}.cbz'
    with zipfile.ZipFile(path,'w',compression=method,compresslevel=6 if method else None) as z:
        for f in files:z.write(f,f.name)
    result.append({'file':path.name,'bytes':path.stat().st_size,'pages':190,'dimensions':[2400,3600],'jpegQuality':83})
for solid in (False,True):
    path=root/f'big500-{"solid" if solid else "nonsolid"}.cbr'
    subprocess.run([str(root/'rar/rar'),'a','-cfg-','-ma5','-m3','-mmt1','-md1m','-s' if solid else '-s-','-idq',str(path),*sorted(f.name for f in files)],cwd=source,check=True)
    result.append({'file':path.name,'bytes':path.stat().st_size,'pages':190,'dimensions':[2400,3600],'jpegQuality':83})
(root/'big500-manifest.json').write_text(json.dumps(result,indent=2))
print(json.dumps(result),flush=True)
