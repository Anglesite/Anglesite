import json,os,subprocess,time,base64,hashlib,urllib.request,urllib.parse,ssl,re,http.client,uuid,sys
LAB=os.path.dirname(os.path.abspath(__file__))
ctx=ssl.create_default_context(cafile=LAB+'/certs/bundle.crt')
class NR(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**k): return None
op=urllib.request.build_opener(urllib.request.ProxyHandler({}),urllib.request.HTTPSHandler(context=ctx),NR)
def req(method,url,data=None,headers=None,js=None,form=None,basic=None):
    h=dict(headers or {})
    if js is not None: data=json.dumps(js).encode(); h.setdefault('content-type','application/json')
    if form is not None: data=urllib.parse.urlencode(form,doseq=True).encode(); h['content-type']='application/x-www-form-urlencoded'
    if basic: h['authorization']='Basic '+base64.b64encode(basic.encode()).decode()
    h.setdefault('user-agent','lab')
    r=urllib.request.Request(url,data=data,headers=h,method=method)
    try: x=op.open(r,timeout=60)
    except urllib.error.HTTPError as e: x=e
    b=x.read()
    try: j=json.loads(b)
    except Exception: j=b.decode('utf8','replace')
    return x.status if hasattr(x,'status') else x.code, j, x.headers
def wait(fn,t=40,every=1.5):
    end=time.time()+t
    while True:
        v=fn()
        if v: return v
        if time.time()>end: return None
        time.sleep(every)
S='https://my-site.test'; ACTOR=S+'/users/site'; HANDLE='my-site.test@my-site.test'
PW='lab password'
def pkce():
    v=base64.urlsafe_b64encode(os.urandom(32)).rstrip(b'=').decode()
    return v,base64.urlsafe_b64encode(hashlib.sha256(v.encode()).digest()).rstrip(b'=').decode()
def hidden(html): 
    import html as H
    return [(H.unescape(a),H.unescape(b)) for a,b in re.findall(r'<input type="hidden" name="([^"]*)" value="([^"]*)"',html)]
def login_micropub():
    v,c=pkce(); q=dict(response_type='code',client_id=S+'/',redirect_uri=S+'/cb',state='x1',code_challenge=c,code_challenge_method='S256',scope='create update delete media')
    s,b,h=req('GET',S+'/authorize?'+urllib.parse.urlencode(q)); assert s==200,(s,b)
    s,b,h=req('POST',S+'/indieauth/consent',form=hidden(b)+[('password',PW)],headers={'CF-Connecting-IP':'10.0.0.%d'%(time.time()%250)}); assert s==303,(s,b)
    s,b,h=req('GET',h['location']); assert s in(302,303),(s,b)
    code=urllib.parse.parse_qs(urllib.parse.urlparse(h['location']).query)['code'][0]
    s,b,h=req('POST',S+'/token',form=dict(grant_type='authorization_code',code=code,client_id=S+'/',redirect_uri=S+'/cb',code_verifier=v)); assert s==200,(s,b)
    return b['access_token']
def login_masto():
    ip={'CF-Connecting-IP':'10.1.0.%d'%(time.time()%250)}
    oob='urn:ietf:wg:oauth:2.0:oob'; sc='read write follow'
    s,a,h=req('POST',S+'/api/v1/apps',form=dict(client_name='lab',redirect_uris=S+'/cb',scopes=sc),headers=ip); assert s==200,(s,a)
    s,b,h=req('GET',S+'/oauth/authorize?'+urllib.parse.urlencode(dict(response_type='code',client_id=a['client_id'],redirect_uri=S+'/cb',scope=sc))); assert s==200,(s,b)
    s,b,h=req('POST',S+'/oauth/consent',form=hidden(b)+[('password',PW)],headers=ip); assert s==303,(s,b)
    s,b,h=req('GET',h['location']); assert s in(302,303),(s,b)
    code=urllib.parse.parse_qs(urllib.parse.urlparse(h['location']).query)['code'][0]
    s,b,h=req('POST',S+'/oauth/token',form=dict(grant_type='authorization_code',code=code,client_id=a['client_id'],client_secret=a['client_secret'],redirect_uri=S+'/cb',scope=sc),headers=ip); assert s==200,(s,b)
    return b['access_token']
def tok(name,fn):
    p=f'{LAB}/site/{name}.tok'
    if os.path.exists(p): return open(p).read()
    t=fn(); open(p,'w').write(t); return t
def site():
    return Site(tok('mp',login_micropub),tok('ma',login_masto))
class Site:
    def __init__(s,mp,ma): s.mp=mp; s.ma=ma
    def micropub(s,props,type='h-entry'):
        st,b,h=req('POST',S+'/micropub',js=dict(type=[type],properties=props),headers={'authorization':'Bearer '+s.mp})
        return st,h.get('location'),b
    def mpa(s,js): return req('POST',S+'/micropub',js=js,headers={'authorization':'Bearer '+s.mp})
    def upload(s,path,ct):
        bd=uuid.uuid4().hex
        d=(f'--{bd}\r\nContent-Disposition: form-data; name="file"; filename="{os.path.basename(path)}"\r\nContent-Type: {ct}\r\n\r\n').encode()+open(path,'rb').read()+f'\r\n--{bd}--\r\n'.encode()
        st,b,h=req('POST',S+'/media',data=d,headers={'content-type':'multipart/form-data; boundary='+bd,'authorization':'Bearer '+s.mp}); return st,h.get('location'),b
    def m(s,method,path,**k):
        return req(method,S+path,headers={'authorization':'Bearer '+s.ma},**k)
    def outbox(s): 
        st,b,h=req('GET',ACTOR+'/outbox?page=1',headers={'accept':'application/activity+json'}); return b
    def raw(s,obj): return req('POST',ACTOR+'/outbox',js=obj,headers={'authorization':'Bearer lab-publish-token','content-type':'application/activity+json'})
    def followers(s):
        st,b,h=req('GET',ACTOR+'/followers?page=1',headers={'accept':'application/activity+json'}); return b.get('orderedItems',[]) if isinstance(b,dict) else b
class Masto:
    """Friendica and Akkoma, through their Mastodon API"""
    def __init__(s,host,cred): s.host=host; s.cred=cred; s.actor=None
    def m(s,method,path,**k): return req(method,f'https://{s.host}{path}',basic=s.cred,**k)
    def me(s):
        a=s.m('GET','/api/v1/accounts/verify_credentials')[1]; return a.get('uri') or a.get('pleroma',{}).get('ap_id') or a['url']
    def resolve(s,h=HANDLE):
        a=s.m('GET',f'/api/v1/accounts/search?q={h}&resolve=true')[1]; return a[0] if a else None
    def follow(s,id): return s.m('POST',f'/api/v1/accounts/{id}/follow')[1]
    def unfollow(s,id): return s.m('POST',f'/api/v1/accounts/{id}/unfollow')[1]
    def rel(s,id): return s.m('GET',f'/api/v1/accounts/relationships?id[]={id}')[1][0]
    def posts(s,id): return s.m('GET',f'/api/v1/accounts/{id}/statuses?limit=40')[1]
    def home(s): return s.m('GET','/api/v1/timelines/home?limit=40')[1]
    def reply(s,id,text): return s.m('POST','/api/v1/statuses',form=dict(status=text,in_reply_to_id=id,visibility='public'))[1]
    def like(s,id): return s.m('POST',f'/api/v1/statuses/{id}/favourite')[1]
    def boost(s,id): return s.m('POST',f'/api/v1/statuses/{id}/reblog')[1]
    def notif(s): return s.m('GET','/api/v1/notifications?limit=40')[1]
    def get(s,id): return s.m('GET',f'/api/v1/statuses/{id}')
# pixelfed=Masto('pixelfed.test', ...): Pixelfed has the Mastodon API too, but wants a Bearer token.
