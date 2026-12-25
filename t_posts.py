from pf_lab import *
s=site(); c=PF('carol'); id=c.search('@'+HANDLE)[1]['accounts'][0]['id']; P=json.load(open(LAB+'/posts.json'))
j1=s.upload(LAB+'/site/photo.jpg','image/jpeg')[1]; j2=s.upload(LAB+'/site/photo.jpg','image/jpeg')[1]
ph=lambda u,a:{'value':u,'alt':a}
new={'two':dict(content=['TWO photos'],photo=[ph(j1,'first'),ph(j2,'second')]),
 'edit':dict(content=['EDIT before'],photo=[ph(j1,'edit photo')]),
 'draft':{'content':['HIDDEN draft'],'photo':[ph(j1,'x')],'post-status':['draft']},
 'private':{'content':['HIDDEN private'],'photo':[ph(j1,'x')],'visibility':['private']},
 'unlisted':{'content':['HIDDEN unlisted'],'photo':[ph(j1,'x')],'visibility':['unlisted']},
 'contacts':{'content':['HIDDEN contacts'],'photo':[ph(j1,'x')],'visibility':['contacts']}}
for k,v in new.items():
    st,loc,b=s.micropub(v); P[k]=loc; print(k,st,loc,b if st>=300 else '')
json.dump(P,open(LAB+'/posts.json','w'))
wait(lambda: 'EDIT before' in json.dumps(c.posts(id)),20,1); time.sleep(5)
for p in c.posts(id): print(p['id'],p['visibility'],repr(p['content'][:60]),p['url'],[(m['type'],m['description'],m['url'][-12:]) for m in p['media_attachments']])
print('home',[p['content'][:25] for p in c.home()])
print(sql("select id,uri,scope,type,left(caption,30) c from statuses"))
ob=json.dumps(s.outbox()); print('HIDDEN in outbox:', 'HIDDEN' in ob, '| in Pixelfed db:', 'HIDDEN' in sql("select caption from statuses"))
n=[l for l in open(LAB+'/caddy/logs/pixelfed.log')]; print('sigs',{x[3] for x in sig(12)})
