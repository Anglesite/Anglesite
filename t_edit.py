from pf_lab import *
s=site(); c=PF('carol'); id=c.search('@'+HANDLE)[1]['accounts'][0]['id']; P=json.load(open(LAB+'/posts.json'))
L={p['url']:p['id'] for p in c.posts(id)}; g=lambda k:c.get(L[P[k]])
print('edit text',s.mpa(dict(action='update',url=P['edit'],replace=dict(content=['EDIT after'])))[0])
st,src,h=req('GET',S+'/micropub?q=source&url='+urllib.parse.quote(P['two']),headers={'authorization':'Bearer '+s.mp}); ph=src['properties']['photo']; print('photos before',len(ph),len(g('two')[1]['media_attachments']))
print('remove one photo',s.mpa(dict(action='update',url=P['two'],replace=dict(photo=[ph[0]])))[0])
ok=wait(lambda: 'EDIT after' in json.dumps(g('edit')[1]) and len(g('two')[1]['media_attachments'])==1,20,1); print('all seen',ok)
print('edit ->',g('edit')[1].get('content')); t=g('two')[1]; print('two ->',[(m['description'],m['url'][-12:]) for m in t['media_attachments']],t['content'])
print(sig(8)); 
