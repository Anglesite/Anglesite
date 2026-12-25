from pf_lab import *
s=site(); c=PF('carol'); id=c.search('@'+HANDLE)[1]['accounts'][0]['id']; P=json.load(open(LAB+'/posts.json'))
L={p['url']:p['id'] for p in c.posts(id)}; jpg=L[P['jpg']]
print('like',c.m('POST',f'/api/v1/statuses/{jpg}/favourite')[0]); print('boost',c.m('POST',f'/api/v1/statuses/{jpg}/reblog')[0])
st,r,h=c.m('POST','/api/v1/statuses',form=dict(status='COMMENT from Pixelfed',in_reply_to_id=jpg,visibility='public')); print('comment',st,(r.get('uri'),r.get('url')) if isinstance(r,dict) else r)
nt=lambda: s.m('GET','/api/v1/notifications?limit=40')[1]
wait(lambda: {'favourite','mention'}<= {n['type'] for n in nt()},15,1)
for n in nt(): print('  site notification',n['type'],n['account']['acct'],(n.get('status') or {}).get('content','')[:60])
