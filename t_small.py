from pf_lab import *
s=site(); c=PF('carol'); id=c.search('@'+HANDLE)[1]['accounts'][0]['id']; P=json.load(open(LAB+'/posts.json'))
# delete from a Mastodon app
j=s.upload(LAB+'/site/photo.jpg','image/jpeg')
bd=uuid.uuid4().hex; d=(f'--{bd}\r\nContent-Disposition: form-data; name="description"\r\n\r\napp alt\r\n--{bd}\r\nContent-Disposition: form-data; name="file"; filename="photo.jpg"\r\nContent-Type: image/jpeg\r\n\r\n').encode()+open(LAB+'/site/photo.jpg','rb').read()+f'\r\n--{bd}--\r\n'.encode()
st,m,h=req('POST',S+'/api/v2/media',data=d,headers={'content-type':'multipart/form-data; boundary='+bd,'authorization':'Bearer '+s.ma}); print('app upload',st)
st,p,h=s.m('POST','/api/v1/statuses',js=dict(status='APP photo post',media_ids=[m['id']],visibility='public')); print('app post',st)
f=lambda t:[x for x in c.posts(id) if t in x['content']]
wait(lambda:f('APP photo'),12,1); print('on Pixelfed',[(x['content'],[a['description'] for a in x['media_attachments']]) for x in f('APP photo')])
print('app delete',s.m('DELETE','/api/v1/statuses/'+p['id'])[0]); wait(lambda:not f('APP photo'),12,1); print('still shown',bool(f('APP photo')))
r=req('GET',ACTOR,headers={'accept':'text/html'}); print('profile link as a browser',r[0],r[2].get('content-type'),r[2].get('location'))
# WebP, when the admin permits it
print(subprocess.run(['docker','exec','pixelfed','php','artisan','tinker','--execute',"App\\Services\\ConfigCacheService::put('pixelfed.media_types','image/jpeg,image/jpg,image/png,image/gif,image/webp'); echo config_cache('pixelfed.media_types');"],capture_output=True,text=True).stdout)
w=s.upload(LAB+'/site/photo.webp','image/webp')[1]; print('webp post',s.micropub(dict(content=['WEBP allowed'],photo=[{'value':w,'alt':'webp alt'}]))[0]); wait(lambda:f('WEBP allowed'),12,1); print('WebP when allowed',[(x['content'],x['media_attachments'][0]['description'],x['media_attachments'][0]['url'][-5:]) for x in f('WEBP allowed')])
subprocess.run(['docker','exec','pixelfed','php','artisan','tinker','--execute',"App\\Services\\ConfigCacheService::put('pixelfed.media_types','image/jpeg,image/jpg,image/png,image/gif');"],capture_output=True)
print('unfollow for next phase',c.m('POST',f'/api/v1/accounts/{id}/unfollow')[0]); wait(lambda:c.actor not in str(s.followers()),10,1); print(s.followers())
