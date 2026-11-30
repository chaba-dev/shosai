import pathlib,json,statistics,csv
root=pathlib.Path(__file__).resolve().parent
groups={};raw=[]
for path in sorted((root/'results').glob('*.log')):
    for line in path.read_text().splitlines():
        if line.startswith(('COMIC_RESULT ','PROFILE_RESULT ')):
            item=json.loads(line.split(' ',1)[1]);item['log']=path.name
            raw.append(item)
            if line.startswith('COMIC_RESULT '):
                phase=path.name.split('-cbz-')[0] if '-cbz-' in path.name else path.name.split('-cbr-')[0]
                groups.setdefault((phase,item['file']),[]).append(item)
rows=[]
for (phase,file),items in groups.items():
    row={'phase':phase,'file':file,'runs':len(items),'bytes':(root/file).stat().st_size}
    for key in ['snapshotMs','admissionMs','engineOpenMs','firstRenderMs','firstPageMs','farMs','backMs','rssStart','rssOpen','rssPeak','pages']:
        values=[x[key] for x in items if key in x]
        if values: row[key]=statistics.median(values)
    turns=[v for x in items for v in x.get('turnMs',[])]
    if turns: row['turnMedianMs']=statistics.median(turns);row['turnMaxMs']=max(turns)
    if any(x.get('budgetExceeded') for x in items):row['budgetExceeded']=True
    errors=[x['error'] for x in items if 'error' in x]
    if errors:row['errors']=' | '.join(errors)
    rows.append(row)
(root/'raw-results.json').write_text(json.dumps(raw,indent=2))
(root/'summary.json').write_text(json.dumps(rows,indent=2))
if rows:
    fields=list(dict.fromkeys(k for row in rows for k in row))
    with (root/'summary.csv').open('w') as f:
        writer=csv.DictWriter(f,fieldnames=fields);writer.writeheader();writer.writerows(rows)
for row in rows:print(json.dumps(row))
