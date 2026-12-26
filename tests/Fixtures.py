import pathlib,sqlite3,zipfile,sys,tempfile
d=pathlib.Path(sys.argv[1]).resolve()
d.mkdir(exist_ok=True,parents=True)
with tempfile.TemporaryDirectory() as tmp:
 db=pathlib.Path(tmp)/'anki.db'
 con=sqlite3.connect(db)
 con.execute('create table notes(id integer primary key,flds text)')
 con.executemany('insert into notes(flds) values(?)',[(s,) for s in ['<b>河流</b>\x1friver','{{c1::春}}去{{c2::秋}}来\x1f季节','<img src="pic.jpg">\x1fpicture']])
 con.commit()
 con.close()
 raw=db.read_bytes()
 compressed=pathlib.Path(__file__).with_name("collection.anki21b.zst").read_bytes()
 for f in ['collection.anki2','collection.anki21','collection.anki21b']:
  with zipfile.ZipFile(d/(f+'.apkg'),'w',zipfile.ZIP_DEFLATED) as package:
   package.writestr(f,compressed if f.endswith('b') else raw)
   if f.endswith('b'):package.writestr('collection.anki2',b'fallback')
