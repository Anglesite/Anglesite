from lab import *
s=site(); out={}
st,jpg,b=s.upload(LAB+'/site/photo.jpg','image/jpeg'); print('upload jpg',st,jpg)
st,webp,b=s.upload(LAB+'/site/photo.webp','image/webp'); print('upload webp',st,webp)
posts={
 'text':dict(content=['TEXT first line\nsecond line & <b>not bold</b> https://example.test/a']),
 'html':dict(content=[{'html':'<p>HTML with <strong>bold</strong> and <a href="https://example.test/x">a link</a>.</p><p>Two paragraphs.</p>'}]),
 'article':dict(name=['ARTICLE title'],content=['ARTICLE body text that is longer than the title.']),
 'jpg':dict(content=['JPG photo post'],photo=[{'value':jpg,'alt':'Alt text of the JPEG'}]),
 'webp':dict(content=['WEBP photo post'],photo=[{'value':webp,'alt':'Alt text of the WebP'}]),
 'photoonly':dict(photo=[{'value':jpg,'alt':'Photo with no caption'}]),
}
for k,v in posts.items():
    st,loc,b=s.micropub(v); out[k]=loc; print(k,st,loc)
json.dump(out,open(LAB+'/posts.json','w'))
time.sleep(12)
ob=s.outbox(); print('outbox',len(ob.get('orderedItems',[])))
for x in ob['orderedItems'][:6]: print(json.dumps(x['object'])[:700])
