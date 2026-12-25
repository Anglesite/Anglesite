from pf_lab import *
s=site(); c=PF('carol'); id=c.search('@'+HANDLE)[1]['accounts'][0]['id']; P=json.load(open(LAB+'/posts.json'))
r=s.m('GET','/api/v1/accounts/search?resolve=true&q='+urllib.parse.quote('@carol@pixelfed.test'))[1]; a=r[0]; print('site finds carol',a['acct'],a['display_name'],a['avatar'][-20:])
print('site follows carol',s.m('POST',f"/api/v1/accounts/{a['id']}/follow")[0]); rel=lambda:s.m('GET',f"/api/v1/accounts/relationships?id[]={a['id']}")[1][0]
wait(lambda:rel()['following'],12,1); print({k:rel()[k] for k in('following','requested')}); print(sql("select profile_id,following_id from followers"))
L={p['url']:p['id'] for p in c.posts(id)}
print('boost 2',c.m('POST',f"/api/v1/statuses/{L[P['photoonly']]}/reblog")[0])
st,m,h=c.upload(LAB+'/site/photo.jpg','image/jpeg','carol alt 2'); st,cp,h=c.m('POST','/api/v1/statuses',js={'status':'CAROL second photo','media_ids':[m['id']],'visibility':'public'}); print('carol post',st,cp['uri'])
home=lambda:[p for p in s.m('GET','/api/v1/timelines/home?limit=40')[1] if 'CAROL second' in p['content']]
p=wait(home,15,1); wait(lambda:'reblog' in [n['type'] for n in s.m('GET','/api/v1/notifications?limit=40')[1]],15,1); nt=s.m('GET','/api/v1/notifications?limit=40')[1]; print('site notifications',[(n['type'],n['account']['acct']) for n in nt])
if not p: print('post not in the site timeline'); sys.exit()
p=p[0]; print('in site timeline',p['content'],[(x['type'],x['description']) for x in p['media_attachments']]); x=p['id']
print('site like',s.m('POST',f'/api/v1/statuses/{x}/favourite')[0],'boost',s.m('POST',f'/api/v1/statuses/{x}/reblog')[0])
print('site reply',s.m('POST','/api/v1/statuses',js=dict(status='@carol@pixelfed.test REPLY from the site',in_reply_to_id=x,visibility='public'))[0])
ctx=lambda:c.m('GET',f"/api/v1/statuses/{cp['id']}/context")[1]['descendants']
wait(lambda:c.get(cp['id'])[1]['favourites_count'] and c.get(cp['id'])[1]['reblogs_count'] and ctx(),15,1)
g=c.get(cp['id'])[1]; print('carol sees: likes',g['favourites_count'],'boosts',g['reblogs_count'],'replies',[(d['account']['acct'],d['content']) for d in ctx()])
print('carol notifications',[(n['type'],n['account']['acct']) for n in c.notif()]); print(sig(5))
