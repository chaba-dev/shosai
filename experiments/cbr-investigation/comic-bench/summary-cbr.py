import csv, html, json, pathlib, statistics

root = pathlib.Path(__file__).resolve().parent
rows = []
for path in sorted((root/'results').glob('*.log')):
    for line in path.read_text().splitlines():
        if not line.startswith('COMIC_RESULT '): continue
        r = json.loads(line[13:]); assert r.get('stage') == 'complete' and not r.get('error'), (path,r)
        rows.append(dict(phase=path.name.split('-')[0],file=r['file'],first=r['firstPageMs']/1000,scan=r['engineOpenMs']/1000,snapshot=r['snapshotMs']/1000,admit=r['admissionMs']/1000,render=r['firstRenderMs']/1000,turn=statistics.median(r['turnMs'])/1000,worst=max(r['turnMs'])/1000,far=r['farMs']/1000,back=r['backMs']/1000,rss=r['rssPeak']/1048576))
with (root/'measurements.csv').open('w') as f:
    writer=csv.DictWriter(f,rows[0].keys()); writer.writeheader(); writer.writerows(rows)
print('rows',len(rows))
for file in sorted({r['file'] for r in rows}):
    print(file, ' '.join('%s: %.2f/%.2f/%.2f/%.1f'%(r['phase'],r['first'],r['worst'],r['far'],r['rss']) for r in rows if r['file']==file))
page='''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>CBR release timings</title><style>:root{color-scheme:light dark;font:14px system-ui;color:CanvasText;background:Canvas}body{margin:20px;max-width:850px}h1{font-size:18px}p{font-size:13px}label,select{font:inherit}section{margin:12px 0}h2{font-size:13px;margin:0 0 4px}.r{display:grid;grid-template-columns:85px 1fr 66px;align-items:center;font-size:12px;font-variant-numeric:tabular-nums}.bar{height:8px;background:#999}.fast{background:#3183ac}.v{text-align:right}select{max-width:100%}</style><h1>How long does a synthetic CBR take to open and seek?</h1><p>Linux release engine · one process per case · bars start at zero and share a scale for the selected metric.</p><label>Compare <select id="m"><option value="first">First raster (s)</option><option value="worst">Worst of five turns (s)</option><option value="far">Jump to 90% (s)</option><option value="scan">Engine opening (s)</option><option value="rss">Peak RSS (MiB)</option></select></label><div id="graph"></div><script>const data=DATA;const names={main:'Main',header:'#406 ZIP',hash:'#407 hash',physical:'Physical order',checkpoint:'Checkpoints',prefix:'4 KiB prefix',peek:'Lookahead',all:'Combined'};function draw(){graph.replaceChildren();const k=m.value, max=Math.max(...data.map(r=>r[k]));for(const size of ['unique200','big500','unique1000'])for(const type of ['nonsolid','solid']){const file=size+'-'+type+'.cbr',a=data.filter(r=>r.file===file);if(!a.length)continue;const s=document.createElement('section');const h=document.createElement('h2');h.textContent=({unique200:'200 pages',big500:'190 pages · ~495 MiB',unique1000:'1,000 pages'})[size]+' / '+type;s.append(h);for(const phase of Object.keys(names)){const r=a.find(x=>x.phase===phase);if(!r)continue;const row=document.createElement('div');row.className='r';row.innerHTML=`<span>${names[phase]}</span><div class="bar ${phase==='all'?'fast':''}" style="width:${r[k]/max*100}%"></div><span class="v">${r[k].toFixed(k==='rss'?1:2)}</span>`;s.append(row)}graph.append(s)}}m.onchange=draw;draw()</script></html>'''
display = [r for r in rows if r['phase'] not in ['all','repeat2','repeat3']]
for file in sorted({r['file'] for r in rows}):
    runs=[r for r in rows if r['file']==file and r['phase'] in ['all','repeat2','repeat3']]
    if not runs: continue
    median=dict(phase='all',file=file)
    for key in runs[0].keys()-median.keys():
        median[key]=(max if key=='worst' else statistics.median)(r[key] for r in runs)
    display.append(median)
    print('combined',file,*(round(median[k],3) for k in ['first','scan','turn','worst','far','back','rss']))
page=page.replace('How long does a synthetic CBR take to open and seek?', 'Solid comics still take longest to open').replace('one process per case','combined: median of three fresh processes (worst turn: maximum of 15); controls: one process').replace('Worst of five turns','Worst page turn')
(root/'timings.html').write_text(page.replace('DATA',json.dumps(display)))
