from pf_lab import *
b=PF('bob'); c=PF('carol'); s=site(); id=b.search('@'+HANDLE)[1]['accounts'][0]['id']
def st(tag): print(tag,'| rel',{k:v for k,v in b.rel(id).items() if k in('following','requested')},'| site followers',s.followers(),'| sig',sig(1))
f=lambda p,w: p.m('POST',f'/api/v1/accounts/{id}/{w}')[0]
f(b,'follow'); wait(lambda:b.rel(id)['following'],15,.5); st('1 follow')
f(b,'unfollow'); wait(lambda:not s.followers(),15,.5); st('2 unfollow')
f(b,'follow'); wait(lambda:b.rel(id)['following'],15,.5); st('3 follow again')
f(c,'follow'); wait(lambda:c.rel(id)['following'],15,.5); print('carol',c.rel(id)['following'],s.followers())
