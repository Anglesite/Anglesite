import sys; from lab import *
class PF(Masto):
    """Pixelfed: the Mastodon API with a Bearer token"""
    def __init__(s,name): s.host='pixelfed.test'; s.name=name; s.t=open(LAB+f'/pf/{name}.tok').read().strip(); s.actor=f'https://pixelfed.test/users/{name}'
    def m(s,method,path,**k):
        h=dict(k.pop('headers',{})); h.update({'authorization':'Bearer '+s.t,'accept':'application/json'}); return req(method,f'https://{s.host}{path}',headers=h,**k)
    def search(s,q): return s.m('GET','/api/v2/search?resolve=true&limit=5&q='+urllib.parse.quote(q))
    def upload(s,path,ct,alt=''):
        bd=uuid.uuid4().hex
        d=(f'--{bd}\r\nContent-Disposition: form-data; name="description"\r\n\r\n{alt}\r\n--{bd}\r\nContent-Disposition: form-data; name="file"; filename="{os.path.basename(path)}"\r\nContent-Type: {ct}\r\n\r\n').encode()+open(path,'rb').read()+f'\r\n--{bd}--\r\n'.encode()
        return s.m('POST','/api/v1/media',data=d,headers={'content-type':'multipart/form-data; boundary='+bd})
def sql(q): return subprocess.run(['docker','exec','pf-db','mariadb','-upixelfed','-plab-db','pixelfed','-t','-e',q],capture_output=True,text=True).stdout
def sig(n=20,uri='/inbox'):
    """Deliveries from the site to Pixelfed, from the Caddy log"""
    r=[]
    for l in open(LAB+'/caddy/logs/pixelfed.log'):
        j=json.loads(l); q=j['request']
        if q['method']=='POST' and uri in q['uri']: r.append((round(j['ts'],1),q['uri'],j['status'],'rfc9421' if 'Signature-Input' in q['headers'] else 'cavage'))
    return r[-n:]
