from pf_lab import *
s=site(); c=PF('carol'); id=c.search('@'+HANDLE)[1]['accounts'][0]['id']; t0=time.time()
c.m('POST',f'/api/v1/accounts/{id}/follow'); wait(lambda:c.actor in str(s.followers()),12,1); print('site has follower',s.followers())
j=s.upload(LAB+'/site/photo.jpg','image/jpeg')[1]; st,loc,b=s.micropub(dict(content=['SHIPPED photo'],photo=[{'value':j,'alt':'a'}]))
s.mpa(dict(action='update',url=loc,replace=dict(content=['SHIPPED edited']))); 
st,m,h=c.upload(LAB+'/site/photo.jpg','image/jpeg','x'); st,cp,h=c.m('POST','/api/v1/statuses',js={'status':'@'+HANDLE+' MENTION from carol','media_ids':[m['id']],'visibility':'public'}); print('carol mention',st)
nt=lambda:[n for n in s.m('GET','/api/v1/notifications?limit=40')[1] if n['type']=='mention']
n=wait(nt,15,1); print('site mention',bool(n))
if n:
    x=n[0]['status']['id']; print('like',s.m('POST',f'/api/v1/statuses/{x}/favourite')[0],'boost',s.m('POST',f'/api/v1/statuses/{x}/reblog')[0],'reply',s.m('POST','/api/v1/statuses',js=dict(status='@carol@pixelfed.test SHIPPED reply',in_reply_to_id=x,visibility='public'))[0])
a=s.m('GET','/api/v1/accounts/search?resolve=true&q='+urllib.parse.quote('@carol@pixelfed.test'))[1][0]; print('site follows carol',s.m('POST',f"/api/v1/accounts/{a['id']}/follow")[0])
s.mpa(dict(action='delete',url=loc)); time.sleep(10)
g=c.get(cp['id'])[1]; print('carol sees likes',g['favourites_count'],'boosts',g['reblogs_count'],'replies',len(c.m('GET',f"/api/v1/statuses/{cp['id']}/context")[1]['descendants']))
print('rel',{k:v for k,v in c.rel(id).items() if k in('following','requested')},'| site follow of carol',{k:v for k,v in s.m('GET',f"/api/v1/accounts/relationships?id[]={a['id']}")[1][0].items() if k in('following','requested')})
print('SHIPPED on Pixelfed','SHIPPED' in sql("select caption from statuses")); r=[x for x in sig(50) if x[0]>t0]; print(len(r),'deliveries',{(x[2],x[3]) for x in r})
