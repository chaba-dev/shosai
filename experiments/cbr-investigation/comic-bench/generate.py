import io, random, zipfile, subprocess, pathlib, json
from PIL import Image, ImageDraw

root = pathlib.Path(__file__).resolve().parent
rar = root / 'rar/rar'
rng = random.Random(20261130)
pool = []
for i in range(32):
    # Unique scan-like grayscale screentone, panels and ink strokes. No padding.
    w, h = (2400, 1700) if i % 17 == 0 else (1600, 2400)
    image = Image.frombytes('L', (w, h), rng.randbytes(w*h))
    image = image.point(lambda x: 210 + x//6)
    d = ImageDraw.Draw(image)
    for p in range(6):
        x, y = 40 + (p%2)*(w//2), 40 + (p//2)*(h//3)
        d.rectangle((x, y, x+w//2-70, y+h//3-70), outline=0, width=6)
        for _ in range(65):
            xx, yy = x+rng.randrange(w//2-80), y+rng.randrange(h//3-80)
            d.line((xx, yy, min(xx+rng.randrange(10,150),w-1), min(yy+rng.randrange(10,150),h-1)), fill=rng.randrange(100), width=2)
    stream=io.BytesIO(); image.save(stream, 'JPEG', quality=40)
    pool.append(stream.getvalue())
print('page bytes', min(map(len,pool)), max(map(len,pool)), flush=True)
manifest=[]
large={}
for label, count, quality in [('manga200',200,None), ('volume500',200,True), ('manga1000',1000,None)]:
    source=root/label; source.mkdir(exist_ok=True)
    for i in range(count):
        data=pool[i%len(pool)]
        if quality and i%len(pool) not in large:
            # Tune real JPEG encoding, never padding, to ~500 MiB total.
            im=Image.open(io.BytesIO(data)).resize((2400,3600))
            best=None
            for q in range(90,101):
                out=io.BytesIO(); im.save(out,'JPEG',quality=q)
                candidate=out.getvalue()
                if best is None or abs(len(candidate)-2620000)<abs(len(best)-2620000): best=candidate
            large[i%len(pool)]=best
        if quality: data=large[i%len(pool)]
        (source/f'page{i+1}.jpg').write_bytes(data)
    for method,name in [(zipfile.ZIP_STORED,'stored'),(zipfile.ZIP_DEFLATED,'deflated')]:
        path=root/f'{label}-{name}.cbz'
        with zipfile.ZipFile(path,'w',compression=method,compresslevel=6 if method else None) as z:
            for f in sorted(source.iterdir(), key=lambda f:int(f.stem[4:])): z.write(f,f.name)
        manifest.append({'file':path.name,'bytes':path.stat().st_size,'pages':count})
    # Natural page order deliberately differs from physical lexical order.
    names=sorted(f.name for f in source.iterdir())
    for solid in (False,True):
        path=root/f'{label}-{"solid" if solid else "nonsolid"}.cbr'
        subprocess.run([str(rar),'a','-cfg-','-ma5','-m3','-mmt1','-md1m','-s' if solid else '-s-','-idq',str(path),*names],cwd=source,check=True)
        manifest.append({'file':path.name,'bytes':path.stat().st_size,'pages':count})
    print(json.dumps(manifest[-4:]),flush=True)
(root/'manifest.json').write_text(json.dumps(manifest,indent=2))
