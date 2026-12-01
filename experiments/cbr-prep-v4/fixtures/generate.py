import io, random, zipfile, subprocess, pathlib, json, hashlib
from PIL import Image, ImageDraw

root=pathlib.Path(__file__).resolve().parent
manifest=[]
for label,count,w,h,q in [('unique200',200,1600,2400,40),('big500',190,2400,3600,83)]:
    source=root/label; source.mkdir(exist_ok=True)
    for i in range(count):
        rng=random.Random(20261130+i)
        ww,hh=(h,w) if i%17==0 else (w,h)
        image=Image.frombytes('L',(ww,hh),rng.randbytes(ww*hh)).point(lambda x:210+x//6)
        d=ImageDraw.Draw(image)
        for p in range(6):
            x,y=40+(p%2)*(ww//2),40+(p//2)*(hh//3)
            d.rectangle((x,y,x+ww//2-70,y+hh//3-70),outline=0,width=6)
            for _ in range(65):
                xx,yy=x+rng.randrange(ww//2-80),y+rng.randrange(hh//3-80)
                d.line((xx,yy,min(xx+rng.randrange(10,150),ww-1),min(yy+rng.randrange(10,150),hh-1)),fill=rng.randrange(100),width=2)
        image.save(source/f'page{i+1}.jpg','JPEG',quality=q)
    (root/f'{label}-page-hashes.json').write_text(json.dumps({f.name:hashlib.sha256(f.read_bytes()).hexdigest() for f in source.iterdir()},indent=2))
    for method,name in [(zipfile.ZIP_STORED,'stored')]:
        path=root/f'{label}-{name}.cbz'
        with zipfile.ZipFile(path,'w',compression=method,compresslevel=6 if method else None) as z:
            for f in sorted(source.iterdir(),key=lambda f:int(f.stem[4:])):z.write(f,f.name)
        manifest.append({'file':path.name,'bytes':path.stat().st_size,'pages':count,'dimensions':[w,h],'jpegQuality':q})
    names=sorted(f.name for f in source.iterdir())
    for solid in (True,):
        path=root/f'{label}-{"solid" if solid else "nonsolid"}.cbr'
        subprocess.run([str(root/'rar/rar'),'a','-cfg-','-ma5','-m3','-mmt1','-md1m','-s' if solid else '-s-','-idq',str(path),*names],cwd=source,check=True)
        manifest.append({'file':path.name,'bytes':path.stat().st_size,'pages':count,'dimensions':[w,h],'jpegQuality':q})
    print(json.dumps(manifest[-4:]),flush=True)
(root/'unique-manifest.json').write_text(json.dumps(manifest,indent=2))
