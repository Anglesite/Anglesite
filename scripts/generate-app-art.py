#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "pillow"]
# ///
"""Draw the Anglesite mark and everything made from it.

The mark is a spray-painted, electric blue `</>` over a yellow anglesite gem in a diamond cut,
seen from the top. The design and its rules are in
docs/specs/2026-12-26-spray-paint-identity-decision.md.

    scripts/generate-app-art.py              # draw all of it (about five minutes)
    scripts/generate-app-art.py icon         # only the icons of the Mac app
    scripts/generate-app-art.py mobile       # only the icon of the iPhone and iPad app
    scripts/generate-app-art.py about wall panels

Nothing in the build or in CI runs this file: the images that it writes are committed. It needs
NumPy and Pillow (`uv run scripts/generate-app-art.py` gets both). All random numbers have a fixed
seed, so the same versions of the libraries draw the same pictures.

Writes:
  icon    Resources/Assets.xcassets/AppIcon.appiconset, Resources/SafariExtension/images and the
          Help Book icon
  mobile  Resources/Assets-iOS.xcassets/AppIcon.appiconset: light, dark and tinted
  about   Resources/Assets.xcassets/AboutArt*.imageset, with the neon on, partly on and off
  wall    Resources/Assets.xcassets/SprayWall.imageset
  panels  Resources/Assets.xcassets/Phase*.imageset, the three panels of the loading screen
  motion  Resources/Assets.xcassets/Phase*Loop.imageset and Phase*Gas.imageset, their moving pictures
"""
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "Resources/Assets.xcassets"

# All drawing uses a 1024-unit square, whatever the pixel size.
C = 1024

def lin(c):
    c = np.asarray(c, np.float32); return np.where(c <= .04045, c/12.92, ((c+.055)/1.055)**2.4)
def srgb(l):
    l = np.clip(l, 0, 1); return np.where(l <= .0031308, l*12.92, 1.055*l**(1/2.4)-.055)
def hexc(h): return lin([int(h[i:i+2], 16)/255 for i in (1, 3, 5)])
def smooth(a, b, x):
    t = np.clip((x-a)/(b-a), 0, 1); return t*t*(3-2*t)

class Canvas:
    def __init__(self, px, seed=1):
        self.px, self.k = px, px/C
        self.rng = np.random.default_rng(seed)
        ax = (np.arange(px, dtype=np.float32)+.5)/self.k
        self.x, self.y = np.meshgrid(ax, ax)
        f = np.fft.fftfreq(px+2*(px//8)); fr = np.fft.rfftfreq(px+2*(px//8))
        self.pad = px//8; self.f2 = f[:, None]**2+fr[None, :]**2
    def blur(self, a, sigma):
        sg = sigma*self.k
        if sg < .15: return a
        p = np.pad(a, self.pad, mode='edge')
        out = np.fft.irfft2(np.fft.rfft2(p)*np.exp(-2*np.pi**2*sg*sg*self.f2), s=p.shape)
        return out[self.pad:-self.pad, self.pad:-self.pad].astype(np.float32)
    def noise(self, sigma):
        n = self.blur(self.rng.standard_normal((self.px, self.px)).astype(np.float32), sigma)
        return n/n.std()
    def fbm(self, sigma, octaves=5, gain=.55):
        t, a = 0, 1
        for _ in range(octaves):
            t = t+a*self.noise(sigma); a *= gain; sigma /= 2
            if sigma*self.k < .3: break
        return t/t.std()
    def spray(self, pts, R, flow=1.0, power=2.6, haze=.05, hz=2.6):
        """pts: list of (x,y,r_scale,flow). Integrates a nozzle along a Catmull-Rom curve."""
        d = np.zeros((self.px, self.px), np.float32); P = resample(pts, step=max(2.5, R*.09))
        for x, y, rs, fl in P:
            r = R*rs; w = r*hz*2.0
            x0, x1 = [int(np.clip((x+q*w)*self.k, 0, self.px)) for q in (-1, 1)]
            y0, y1 = [int(np.clip((y+q*w)*self.k, 0, self.px)) for q in (-1, 1)]
            if x1 <= x0 or y1 <= y0: continue
            q = np.hypot(self.x[y0:y1, x0:x1]-x, self.y[y0:y1, x0:x1]-y)/r
            d[y0:y1, x0:x1] += fl*flow*(np.exp(-q**power)+haze*np.exp(-(q/hz*1.6)**1.6))
        return d*max(2.5, R*.09)/R
    def dots(self, items, ss=2):
        """items: (x,y,r,alpha) antialiased discs -> coverage"""
        n = self.px*ss if self.px*ss <= 4096 else self.px; q = n/C
        im = Image.new('L', (n, n), 0); dr = ImageDraw.Draw(im)
        for x, y, r, a in items:
            rr = r*q
            if rr < .5:
                a = a*(rr/.5)**2; rr = .5
            dr.ellipse([x*q-rr, y*q-rr, x*q+rr, y*q+rr], fill=int(255*min(1, a)))
        if n != self.px: im = im.resize((self.px, self.px), Image.BOX)
        return np.asarray(im, np.float32)/255
    def poly(self, polys, ss=4):
        n = self.px*ss
        while n > 6000: ss -= 1; n = self.px*ss
        q = n/C; im = Image.new('L', (n, n), 0); dr = ImageDraw.Draw(im)
        for p in polys: dr.polygon([(x*q, y*q) for x, y in p], fill=255)
        return np.asarray(im.resize((self.px, self.px), Image.BOX), np.float32)/255
    def seg(self, x0, y0, x1, y1):
        dx, dy = x1-x0, y1-y0; L = dx*dx+dy*dy+1e-6
        t = np.clip(((self.x-x0)*dx+(self.y-y0)*dy)/L, 0, 1)
        return np.hypot(self.x-x0-t*dx, self.y-y0-t*dy), t
    def drip(self, x, y, length, w, bulb=1.5):
        """a run of wet paint: a thin tail that ends in a rounder bead"""
        y1 = y+length; t = np.clip((self.y-y)/length, 0, 1)
        wob = 1.6*np.sin(self.y/23+x)+.9*np.sin(self.y/9.7+x*2)
        r = w*(1.35-.75*t**.5)
        body = np.abs(self.x-x-wob*.6)-r
        body = np.where((self.y >= y) & (self.y <= y1), body, 99)
        xb = x+(1.6*np.sin(y1/23+x)+.9*np.sin(y1/9.7+x*2))*.6
        bead = np.hypot(self.x-xb, (self.y-y1)*.72)-w*.62*bulb
        d = np.minimum(body, bead)
        aa = max(.8, 1/self.k)
        return np.clip(.5-d/aa, 0, 1), np.exp(-np.maximum(d, 0)/3)
    def squircle(self, inset=100):
        h = C/2-inset; u = np.abs(self.x-C/2)/h; v = np.abs(self.y-C/2)/h
        # Rounded rectangle with continuous corners (radius about 22.5 % of the side)
        r = .45; a = np.maximum(u-(1-r), 0)/r; b = np.maximum(v-(1-r), 0)/r
        d = (a**2.45+b**2.45)**(1/2.45)
        dist = np.where((a > 0) & (b > 0), (d-1)*r, np.maximum(u, v)-1)*h
        return np.clip(.5-dist*self.k, 0, 1), dist

def resample(pts, step):
    P = np.array([(p+(1, 1))[:4] if len(p) < 4 else p for p in pts], float)
    if len(P) == 2: P = np.vstack([P[0], (P[0]+P[1])/2, P[1]])
    Q = np.vstack([2*P[0]-P[1], P, 2*P[-1]-P[-2]]); out = []
    for i in range(1, len(Q)-2):
        p0, p1, p2, p3 = Q[i-1:i+3]
        n = max(2, int(np.hypot(*(p2-p1)[:2])/step))
        for t in np.arange(n)/n:
            out.append(.5*(2*p1+(p2-p0)*t+(2*p0-5*p1+4*p2-p3)*t*t+(3*p1-p0-3*p2+p3)*t**3))
    out.append(P[-1]); return np.array(out)

RAMP = [(0, '#000208'), (.18, '#0410a8'), (.42, '#0a3bff'), (.66, '#1f8dff'), (.84, '#7fd4ff'), (1, '#f2fbff')]
def ramp(t, stops=RAMP):
    xs = [a for a, _ in stops]; cs = np.array([hexc(c) for _, c in stops])
    return np.stack([np.interp(t, xs, cs[:, i]) for i in range(3)], -1).astype(np.float32)

def tonemap(l):
    # soft shoulder; keeps the blue saturated instead of clipping to cyan
    m = l.max(-1, keepdims=True); s = np.where(m > .8, .8+.2*(1-np.exp(-(m-.8)/.5)), m)/np.maximum(m, 1e-6)
    o = l*s; ex = np.clip(m-1.0, 0, 3)[..., 0]
    return o+(1-o)*(.22*(1-np.exp(-ex)))[..., None]

def down(im, size):
    """area-average in linear light with premultiplied alpha"""
    a = np.asarray(im, np.float32)/255; al = a[..., 3:]; l = lin(a[..., :3])*al
    ch = [np.asarray(Image.fromarray(c).resize((size, size), Image.BOX if im.width % size == 0 else Image.LANCZOS)) for c in (*np.moveaxis(l, -1, 0).copy(), al[..., 0].copy())]
    al2 = np.clip(ch[3], 0, 1); rgb = np.stack(ch[:3], -1)/np.maximum(al2, 1e-4)[..., None]
    return Image.fromarray((np.dstack([srgb(rgb), al2])*255+.5).astype(np.uint8), 'RGBA')

def wall(cv, base, rough=1.0, seams=(), pits=True):
    """height map + albedo of a wall"""
    h = cv.fbm(60, 6, .5)*1.5+cv.noise(3)*.5+cv.noise(1.6)*.5+cv.noise(.8)*.3
    if pits:
        it = [(x, y, r, 1) for x, y, r in zip(cv.rng.uniform(90, 934, 260), cv.rng.uniform(90, 934, 260), cv.rng.lognormal(.5, .6, 260))]
        h = h-3.2*cv.blur(cv.dots(it), .8)
    for (x0, y0, x1, y1, w) in seams:
        d, _ = cv.seg(x0, y0, x1, y1); h = h-4*np.exp(-(d/w)**4)
    alb = base*(1+.13*cv.fbm(120, 5)[..., None]*rough+.05*cv.noise(1)[..., None])
    return h*rough, np.clip(alb, 0, 1)

def light(cv, h, alb, glow, gain, amb):
    """glow from the paint grazes the wall: bumps that face it catch light"""
    gy, gx = np.gradient(cv.blur(glow, 24)); n = np.hypot(gx, gy)+1e-5
    hy, hx = np.gradient(h)
    rake = np.clip(1-1.5*(hx*gx+hy*gy)/n*cv.k*.5, .12, 3.2)
    key = np.clip(1-.9*(hy*.8+hx*.35)*cv.k*.5, .2, 2.6)
    return alb*amb*key[..., None]+glow[..., None]*rake[..., None]*gain

def droplets(cv, paths, R, n, spread=1.0, big=.02):
    it = []
    for pts in paths:
        P = resample(pts, 4); idx = cv.rng.integers(0, len(P), n)
        ang = cv.rng.uniform(0, 2*np.pi, n); rad = R*P[idx, 2]*(1.02+cv.rng.exponential(.55*spread, n))
        rr = np.where(cv.rng.random(n) < big, cv.rng.uniform(3.2, 6.5, n), cv.rng.lognormal(-.15, .55, n))
        al = np.clip(cv.rng.uniform(.35, 1.1, n)*np.exp(-(rad/R-1)/2.2), 0, 1)
        it += list(zip(P[idx, 0]+np.cos(ang)*rad, P[idx, 1]+np.sin(ang)*rad, rr, al))
    return it

def tile(cv, rgb, small=False):
    """cut the square to the shape of a Mac icon, with a thin lit rim"""
    m, dist = cv.squircle()
    top = np.clip(1-(cv.y-100)/824, 0, 1)
    edge = np.exp(-((dist+2.2)/2.0)**2) if not small else .5*smooth(-34, -6, dist)
    rgb = rgb+edge[..., None]*hexc('#5fb4ff')*.35*(.25+.75*top**2)[..., None]
    rgb = rgb*(1-.35*smooth(-60, 0, dist))[..., None]
    a = np.dstack([srgb(tonemap(rgb)), m]); return Image.fromarray((a*255+.5).astype(np.uint8), 'RGBA')

GOLD = [(0, '#1d1603'), (.2, '#5c4708'), (.42, '#b8941a'), (.62, '#ecc931'), (.82, '#fdeb84'), (1, '#fff7c8')]
def gem_top(detail, cx=512, cy=517, R=238):
    """a round brilliant seen from above: table, stars, kites, halves.
    detail 2: every facet. 1 (64 px): table and eight wide facets. .5 (32 px) and 0 (16 px): fewer, stronger facets."""
    P = lambda a, r: (cx+R*r*np.sin(np.radians(a)), cy-R*r*np.cos(np.radians(a)))
    L = lambda a, k: float(np.clip(.60+k*np.cos(np.radians(a+38)), .18, 1))
    F = []
    if detail < 2:
        off = 22.5; rim = {1: 1.0, .5: 1.0, 0: .95}[detail]; tb = {1: .56, .5: .58, 0: .52}[detail]
        F.append(([P(a+off, tb) for a in range(0, 360, 45)], 1.0))
        tone = {1: (.70, .26, .48, .06, .18, .02, .36, .58), .5: (.62, .20, .40, .0, .10, .0, .28, .52), 0: (.50, .16, .30, .0, .08, .0, .22, .44)}[detail]
        for i in range(8):
            a = i*45-off; F.append(([P(a, tb), P(a+45, tb), P(a+45, rim), P(a, rim)], tone[i]))
        return F
    tb = .54
    F.append(([P(a, tb) for a in range(0, 360, 45)], .93))
    for i in range(8):
        a = i*45
        F.append(([P(a, tb), P(a+45, tb), P(a+22.5, .74)], np.clip(L(a+22+180, .32)+.05, 0, 1)))        # star
        F.append(([P(a, tb), P(a+22.5, .74), P(a, 1), P(a-22.5, .74)], L(a, .42)))                      # kite
        F.append(([P(a+22.5, .74), P(a, 1), P(a+22.5, 1)], L(a+10, .30)*(.62 if i % 2 else .95)))       # halves
        F.append(([P(a+22.5, .74), P(a+45, 1), P(a+22.5, 1)], L(a+34, .30)*(.98 if i % 2 else .58)))
    return F

def mark(px, detail=2, on=None, bare=False):
    """the mark on its wall, in linear light. detail is 2 from 128 px, 1 at 64, .5 at 32, 0 at 16 px.
    on: how much each of the three strokes glows, from 0 to 1, for the neon flicker
    bare: leave out the wall and keep only the light. The canvas then has
    solid, which paint and stone cover, paint, which paint covers, and core, the bright middle of the strokes"""
    cv = Canvas(px, 31); F = gem_top(detail)
    v = np.zeros_like(cv.x); st = np.zeros_like(cv.x); lines = np.zeros_like(cv.x)
    for p, b in F:
        m = cv.poly([p]); d = np.hypot(cv.x-p[0][0], cv.y-p[0][1]); v += m*np.clip(b*(.80+.34*np.exp(-(d/130)**2)), 0, 1.05); st += m
        for i in range(len(p)):
            if detail: q, _t = cv.seg(*p[i], *p[(i+1) % len(p)]); lines = np.maximum(lines, np.exp(-(q/{2: 2.1, 1: 3.4, .5: 5}[detail])**2))
    v = v/np.maximum(st, 1e-3); st = np.clip(st, 0, 1)
    v = {2: .27+.73*v, 1: .22+.74*v, .5: .19+.75*v, 0: .18+.72*v}[detail]
    if detail == 2:   # the table shows the facets below it
        for i in range(8):
            a = np.radians(i*45+22.5); q, _t = cv.seg(512, 517, 512+238*.50*np.sin(a), 517-238*.50*np.cos(a)); v -= .30*np.exp(-(q/(3+13*_t))**2)*(st > 0)*(.6 if i % 2 else 1)
    R = {2: 37, 1: 42, .5: 41, 0: 44}[detail]
    if detail:
        strokes = [[(384, 300, .8, .5), (362, 324, .95, .95), (282, 418, 1, 1), (214, 494, 1.0, 1.0), (196, 518, 1.05, 1.1), (216, 546, 1.0, 1.0), (288, 628, 1, 1), (356, 704, .96, .95), (378, 730, .85, .5)],
            [(586, 218, .78, .45), (575, 254, .95, .95), (544, 392, 1, .95), (504, 560, 1, .95), (458, 744, .98, .95), (444, 800, .84, .45)],
            [(648, 302, .8, .5), (670, 326, .95, .95), (748, 420, 1, 1), (812, 496, 1.0, 1.0), (830, 520, 1.05, 1.1), (810, 548, 1.0, 1.0), (738, 630, 1, 1), (668, 706, .96, .95), (646, 730, .85, .5)]]
    else: strokes = [[(340, 316, 1, 1), (184, 512, 1, 1)], [(184, 512, 1, 1), (340, 708, 1, 1)], [(684, 316, 1, 1), (840, 512, 1, 1)], [(840, 512, 1, 1), (684, 708, 1, 1)], [(562, 236, .95, 1.15), (462, 788, .95, 1.15)]]
    dens = sum(cv.spray(p, R, 1.0, 3.0, haze=.045 if detail == 2 else 0) for p in strokes)
    grain = cv.noise(.9)*.5+cv.noise(1.8)*.3 if detail == 2 else 0
    cov = smooth(.16, .78, dens*(1+.42*grain*np.exp(-dens*1.4))); core = smooth(.75, 2.1, dens)
    if detail == 2:
        dt = cv.dots(droplets(cv, strokes, R, 900, 1.0)); cov = 1-(1-cov)*(1-np.where(st > .5, smooth(.35, .6, dt), dt*.85))
        cov = np.maximum(cov, .5*smooth(.02, .3, dens)*(cv.noise(.7) > .75))
        for x, y, l, w in [(232, 548, 196, 7.5), (360, 690, 138, 8), (466, 742, 118, 7.5), (786, 560, 178, 8), (676, 690, 92, 6.5), (296, 626, 92, 5)]:
            c, _ = cv.drip(x, y, l, w); cov = np.maximum(cov, c); core = np.maximum(core, c*.32)
    e = cov*(.35+core)
    if on:      # a stroke that is off gives no light, and neither do its drips
        near = np.argmin([np.min([cv.seg(*a[:2], *b[:2])[0] for a, b in zip(p, p[1:])], 0) for p in strokes], 0)
        lamp = np.array(on, np.float32)[near]; e = e*lamp
    B = [(10, .45), (34, .34), (90, .26), (200, .16)] if detail == 2 else [(20, .32), (70, .26), (180, .2)] if detail in (1, .5) else [(50, .26)]
    glow = sum(a*cv.blur(e, sg) for sg, a in B)
    gl = st*np.clip(v, 0, 1); gg = .22*cv.blur(gl, 26)+.24*cv.blur(gl, 80)
    base = hexc('#2c3142')
    if detail == 2: h, alb = wall(cv, base, 1, [(100, 868, 924, 862, 2.6), (158, 100, 154, 924, 2.2)])
    else: h, alb = np.zeros_like(cv.x), base*np.ones((px, px, 3), np.float32)
    if bare: h, alb = h*0, alb*0     # after the wall is drawn, so that the random numbers stay the same
    vig = 1-.55*smooth(200, 620, np.hypot(cv.x-512, cv.y-500))
    bg = light(cv, h, alb, glow, hexc('#0b46ff')*1.12, vig[..., None]*.6)+light(cv, h, alb*0, gg, hexc('#ffcf3a')*.34, 0)
    cg = st
    if detail == 2:   # yellow overspray round the stone, and grain in the facets
        soft = cv.blur(st, 9)+.5*cv.blur(st, 24); cg = np.maximum(st, smooth(.2, 1.15, soft*(1+.7*cv.noise(.8)))*.55*(1-st))
        v = np.where(st > .5, v+.022*cv.noise(1.1)+.025*cv.fbm(60, 4), .52)
    face = ramp(np.clip(v, 0, 1), GOLD)*(1 if on is None else .22+.78*np.mean(on))
    # the paint is a blue lamp: the dark facets and the rim pick it up
    face = face+hexc('#1c4dff')*(np.clip(glow, 0, 1.2)*.16*(1.05-np.clip(v, 0, 1)))[..., None]
    rgb = bg*(1-cg[..., None])+face*cg[..., None]
    if detail: rgb = rgb+(lines*st)[..., None]*hexc('#fff3c4')*{2: .42, 1: .28, .5: 0}[detail]*(1 if on is None else .22+.78*np.mean(on))
    # paint casts a soft dark edge on the stone, so that blue reads on yellow
    sh = np.clip(cv.blur(cov, 13 if detail else 20)*1.25, 0, 1)*st*(1-cov); rgb = rgb*(1-.80*sh[..., None])+hexc('#0a2fd0')*(sh*.55)[..., None]
    paint = ramp(np.clip(.44+.56*core, 0, 1))
    if detail == 2: paint = paint*(1+.10*cv.noise(1.2)[..., None]*(1-core[..., None]))
    if on: paint = paint*lamp[..., None]+(hexc('#1b2b66')*(.55+.35*np.clip(core, 0, 1.2))[..., None])*(1-lamp[..., None])
    rgb = rgb*(1-cov[..., None])+paint*cov[..., None]*1.18+glow[..., None]*hexc('#1a5bff')*.13*(1-.6*st[..., None])
    cv.paint, cv.core, cv.solid = cov, core, 1-(1-cov)*(1-cg)
    return cv, rgb

def cap(cv, pts, w):
    d = 1e9
    for a, b in zip(pts, pts[1:]): d = np.minimum(d, cv.seg(*a, *b)[0])
    return d-w
def U(p): return [(112+x*8, 100+y*8.3) for x, y in p]
def fan(cv, x, y, r, hair, arms):
    """distance to one person in the crowd, seen from behind: head at (x, y) with radius r.
    arms: (side, elbow, hand, 'fist' or 'horns'), with the points in units of r from the head"""
    P = lambda px, py: (x+px*r, y+py*r)
    spike = lambda p, q, w: (lambda dt: dt[0]-w*r*(1-dt[1]))(cv.seg(*P(*p), *P(*q)))
    d = np.minimum(np.hypot((cv.x-x)/.92, cv.y-y)-r, cap(cv, [P(0, .8), P(0, 1.6)], r*.42))
    d = np.minimum(d, cap(cv, [P(-1.05, 2.15), P(1.05, 2.15)], r*.62))
    d = np.minimum(d, np.maximum(np.abs(cv.x-x)-1.55*r, np.abs(cv.y-y-4.6*r)-2.4*r))
    # a mohawk stands in one narrow crest; the other cut is a crown of spikes
    n, spread, tall, w = (5, 27, 2.3, .34) if hair == 'mohawk' else (7, 80, 1.8, .34)
    for t in np.radians(np.linspace(-spread, spread, n)):
        d = np.minimum(d, spike((.62*np.sin(t), -.62*np.cos(t)), (tall*np.sin(t), -tall*np.cos(t)), w))
    for side, elbow, hand, kind in arms:
        d = np.minimum(d, cap(cv, [P(side*1.25, 2.0), P(*elbow), P(*hand)], r*.40))
        d = np.minimum(d, np.hypot(cv.x-P(*hand)[0], cv.y-P(*hand)[1])-r*.60)
        if kind == 'horns':
            for f in (-.40, .40): d = np.minimum(d, cap(cv, [P(hand[0]+f, hand[1]-.2), P(hand[0]+f*1.35, hand[1]-1.25)], r*.19))
    return d

# Back row first. Hands stay below the sign, or beside it.
CROWD = [
    (262, 792, 33, 'spikes', [(-1, (-2.0, .5), (-1.7, -2.3), 'fist'), (1, (2.0, .7), (1.9, -1.9), 'horns')]),
    (520, 786, 33, 'mohawk', [(-1, (-2.1, .6), (-2.0, -2.2), 'fist'), (1, (2.1, .5), (2.3, -2.5), 'fist')]),
    (772, 794, 33, 'spikes', [(-1, (-2.0, .7), (-1.8, -1.9), 'horns'), (1, (2.0, .5), (1.8, -2.4), 'fist')]),
    (140, 858, 50, 'mohawk', [(-1, (-1.9, .6), (-1.5, -2.6), 'fist'), (1, (2.1, 1.0), (2.2, -1.5), 'fist')]),
    (398, 872, 52, 'spikes', [(-1, (-2.1, .7), (-1.9, -2.1), 'horns'), (1, (2.0, 1.2), (1.9, -1.0), 'fist')]),
    (648, 866, 51, 'mohawk', [(-1, (-1.9, 1.3), (-1.8, -.9), 'fist'), (1, (2.0, .6), (1.7, -2.2), 'fist')]),
    (892, 862, 50, 'spikes', [(-1, (-2.0, .8), (-1.9, -1.7), 'fist'), (1, (1.7, .4), (1.4, -2.9), 'horns')]),
]

def dance(i, x, y, r, hair, arms, t):
    """one person of the crowd at time t of the loop: everybody jumps, not quite together, and pumps the fists"""
    ph = (i*.29) % .34; a = 3*t+ph; jump = abs(np.sin(np.pi*a))**.8*(.5 if i < 3 else .95)*r; pump = .42*np.sin(2*np.pi*a+.9+i)
    return x+.10*r*np.sin(2*np.pi*(t+i*.4)), y-jump, r, hair, [(s, (e[0], e[1]+pump*.5), (h[0]+.12*s*np.sin(2*np.pi*a), h[1]+pump), k) for s, e, h, k in arms]

def crowd(t, sign, lit=True, px=448):
    """one frame of the punk crowd below the sign"""
    cv = Canvas(px, 5); h, alb = wall(cv, hexc('#262b3c'), .5, [], pits=False)
    aa = 1/cv.k
    # The sign hangs high and small enough that no raised hand covers it.
    n = round(px*.76); side = (px-n)//2; top = round(px*.375-n*517/C)
    m = np.asarray(Image.fromarray((srgb(sign).clip(0, 1)*255).astype(np.uint8)).resize((n, n), Image.LANCZOS), np.float32)/255
    m = np.pad(m, ((max(top, 0), max(px-n-top, 0)), (side, px-n-side), (0, 0)), mode='edge')[max(-top, 0):][:px]
    rgb = lin(m)
    if not lit: rgb = lin(np.repeat((m@np.array([.2,.3,.5]))[..., None], 3, 2)*np.array([.62,.68,.9]))*.22+alb*.10
    if lit:     # stage smoke, lit by the sign
        dark = np.clip(1-3*rgb.max(-1), 0, 1)
        clouds = (cv.fbm(110, 4)+1.1*np.cos(2*np.pi*t)*cv.fbm(90, 3)+1.1*np.sin(2*np.pi*t)*cv.fbm(90, 3))/1.35
        rgb = sign_gas(cv, rgb, n/px, t)
        smoke = np.exp(-((cv.y-760)/150)**2)*np.clip(1+.30*clouds, .3, 2)*dark
        rgb = rgb+smoke[..., None]*hexc('#1c55ff')*.85
    for i, fellow in enumerate(CROWD):
        x, y, r, hair, arms = dance(i, *fellow, t)
        d = fan(cv, x, y, r, hair, arms); a = np.clip(.5-d/aa, 0, 1)[..., None]; far = i < 3
        rim = np.exp(-(np.maximum(-d, 0)/(3 if far else 4.5))**1.3)*np.clip(1.15-(cv.y-y)/(r*2.6), 0, 1.15)
        inside = hexc('#0a1a66')*.6 if far and lit else hexc('#04060f')
        body = inside+rim[..., None]*(hexc('#6db4ff')*(.40 if far else 1.1) if lit else hexc('#56618a')*(.22 if far else .5))
        rgb = rgb*(1-a)+body*a
    return tonemap(rgb)

# ---------------------------------------------------------------- motion
# Every scene is a loop of FRAMES pictures, side by side on one long sheet. `NeonSheet` in NeonMotion.swift
# has the same number, and the speed: 24 pictures in a second.
FRAMES = 32

def cycle(keys, t):
    """a smooth closed curve through (time, value) keys; time goes from 0 to 1"""
    k = np.array(keys, float); T = np.concatenate([k[:, 0]-1, k[:, 0], k[:, 0]+1]); V = np.tile(k[:, 1], 3)
    i = int(np.searchsorted(T, t, side='right'))-1; h = T[i+1]-T[i]; u = (t-T[i])/h
    m = [(V[j+1]-V[j-1])/(T[j+1]-T[j-1]) for j in (i, i+1)]
    return (2*u**3-3*u**2+1)*V[i]+(u**3-2*u**2+u)*h*m[0]+(3*u**2-2*u**3)*V[i+1]+(u**3-u**2)*h*m[1]

# The angles of one leg through one step cycle, in degrees: hip forward, knee bent, toe up.
GAIT = {
    'walk': dict(hip=[(0, 27), (.12, 23), (.30, 5), (.50, -16), (.62, -8), (.75, 17), (.88, 30)],
                 knee=[(0, 5), (.14, 15), (.35, 5), (.50, 14), (.62, 46), (.73, 62), (.88, 24)],
                 toe=[(0, 18), (.10, 0), (.40, 0), (.50, -14), (.62, -40), (.75, -14), (.88, 10)],
                 lean=4, arm=24, elbow=26, bounce=0),
    'run': dict(hip=[(0, 34), (.15, 20), (.30, -8), (.40, -26), (.55, -14), (.70, 30), (.85, 58)],
                knee=[(0, 20), (.15, 38), (.30, 22), (.40, 18), (.55, 82), (.70, 112), (.85, 68)],
                toe=[(0, 8), (.15, 0), (.30, -14), (.40, -34), (.55, -40), (.70, -10), (.85, 8)],
                lean=17, arm=46, elbow=92, bounce=2.6)}

def stride(kind, t):
    """the limbs of the person at time t, as (points, width) in the 100-unit box, and the head"""
    g = GAIT[kind]; at = lambda a: np.array([np.sin(np.radians(a)), np.cos(np.radians(a))])
    legs = []
    for ph in (0, .5):
        h, k, f = (cycle(g[n], (t+ph) % 1) for n in ('hip', 'knee', 'toe'))
        knee = 18.5*at(h); ankle = knee+17.5*at(h-k); a = np.radians(f+(h-k if kind == 'run' and h-k < -40 else 0))
        legs.append((knee, ankle, ankle+7.5*np.array([np.cos(a), -np.sin(a)])))
    if kind == 'walk': hip = np.array([48, 89-max(max(l[1][1], l[2][1]) for l in legs)])     # the lower foot stays on the ground
    else: hip = np.array([46, 53+g['bounce']*np.cos(4*np.pi*(t-.18))])
    neck = np.array([hip[0]+25*np.sin(np.radians(g['lean'])), hip[1]-25*np.cos(np.radians(g['lean']))])
    L = [([neck, hip], 5.4)]
    for i, ph in enumerate((.5, 0)):
        if kind == 'walk' and i == 1:     # this arm holds the spray can up and moves only a little
            b = 1.2*np.sin(2*np.pi*t); L.append(([neck+[1, 2], neck+[11, 14+b*.5], neck+[21, 9+b]], 3.1)); can = neck+[23, 2+b]; continue
        s = g['arm']*np.cos(2*np.pi*(t+ph)); e = neck+[0, 2]+14*at(s-g['lean']*.4); w = e+13*at(s-g['lean']*.4+g['elbow'])
        L.append(([neck+[0, 2], e, w], 3.1))
    for k, a, f in legs: L.append(([hip+[0, 1], hip+k, hip+a, hip+f], 3.7))
    head = neck+np.array([3+g['lean']*.25, -15])
    return L, head, (can if kind == 'walk' else None)

def neon(cv, limbs, head, t):
    """distance to the tubes, and the bright gas that runs out along them. The gas moves a whole number of waves in a loop."""
    d = np.full_like(cv.x, 1e9); gas = np.zeros_like(cv.x)
    for pts, w in limbs:
        s0, w = 0, w*8
        for (ax, ay), (bx, by) in zip(U(pts), U(pts)[1:]):
            q, u = cv.seg(ax, ay, bx, by); L = np.hypot(bx-ax, by-ay)
            side = ((cv.x-ax)*(by-ay)-(cv.y-ay)*(bx-ax))/L; s = s0+u*L; s0 += L
            near = q-w < d; d = np.where(near, q-w, d); gas = np.where(near, stream(s, side, w, t), gas)
    hx, hy = U([head])[0]; q = np.hypot(cv.x-hx, cv.y-hy); r = 7.4*8; a = np.arctan2(cv.y-hy, cv.x-hx)
    swirl = np.exp(-((q-r*.52)/(r*.26))**2)*(.5+.5*np.sin(2*a-4*np.pi*t))**2+.5*np.exp(-(q/(r*.35))**2)
    near = q-r < d
    return np.where(near, q-r, d), np.where(near, swirl, gas)

def stream(s, side, w, t):
    """gas in a tube: a thread that wanders from wall to wall, with bright knots that travel along it"""
    way = w*.34*(np.sin(2*np.pi*(s/150-t))+.6*np.sin(2*np.pi*(s/83-2*t)+1.3))
    thread = np.exp(-((side-way)/(w*.36))**2)
    knots = (.5+.5*np.sin(2*np.pi*(s/128-2*t)))**3+.45*(.5+.5*np.sin(2*np.pi*(s/71-3*t)+2))**4
    return thread*(.30+.95*knots)

def person(kind, t, gas_t, lit=True, px=448):
    """one frame of the walker or the runner, or a chalk outline when not lit"""
    cv = Canvas(px, 5); h, alb = wall(cv, hexc('#262b3c'), .5, [], pits=False)
    L, head, can = stride(kind, t); d, gas = neon(cv, L, head, gas_t); soft = 11
    if can is not None:
        x, y = U([can])[0]; q = np.minimum(np.maximum(np.abs(cv.x-x)-25, np.abs(cv.y-y)-46), np.maximum(np.abs(cv.x-x)-11, np.abs(cv.y-y+58)-12))
        gas = np.where(q < d, .45, gas); d = np.minimum(d, q)
    if not lit:
        ln = np.exp(-(d/6)**2)*np.clip(.75+.35*cv.noise(2.2), 0, 1)
        return tonemap(alb*.30*(1-ln[..., None]*.8)+ln[..., None]*hexc('#6f7da8')*.62)
    n1, n2 = cv.noise(1.6), cv.noise(1.8); dens = smooth(soft*1.2, -soft*1.6, d+n1*soft*.4)
    if can is None:       # lines of speed that run back past the runner
        ex = np.zeros_like(cv.x)
        for i, y in enumerate((30, 44, 57, 70)):
            u = (gas_t*2+i*.37) % 1; x1 = 40-34*u; a, b = U([(x1-20, y), (x1+6, y)]); q, k = cv.seg(*a, *b)
            ex = np.maximum(ex, np.exp(-(q/14)**2)*k*.95*np.sin(np.pi*u)*np.clip(1+.4*n2, 0, 1))
    else:                 # the spray leaves the can in puffs that grow and fade
        ex = np.zeros_like(cv.x); sx, sy = x+20, y-58
        for i in range(4):
            u = (gas_t*2+i/4) % 1; q = np.hypot(cv.x-sx-130*u, (cv.y-sy)+26*u*u); ex = np.maximum(ex, np.exp(-(q/(20+66*u))**2)*np.clip(.9+.6*n2, 0, 1.2)*(1-u)**.8*.95)
    cov = np.maximum(dens, ex); inner = smooth(4, -30, d)
    val = .34+.24*inner+.50*np.clip(gas, 0, 1.2)*inner
    e = cov*(.30+.95*val); glow = .5*cv.blur(e, 18)+.4*cv.blur(e, 60)+.25*cv.blur(e, 160)
    rgb = light(cv, h, alb, glow, hexc('#0b46ff')*1.15, .42)
    p = ramp(np.clip(np.where(dens > ex, val, .45), 0, 1))
    return tonemap(rgb*(1-cov[..., None])+p*cov[..., None]*1.15+glow[..., None]*hexc('#1a5bff')*.15)

def sign_gas(cv, rgb, k, t):
    """gas that moves in the three strokes of the lit sign, which has the scale k in its panel"""
    P = lambda pts: [(512+(x-512)*k, 384+(y-517)*k) for x, y in pts]
    w = 30*k
    for i, pts in enumerate(([(362, 324), (196, 518), (356, 704)], [(575, 254), (458, 744)], [(670, 326), (830, 520), (668, 706)])):
        pts, s0, d, g = P(pts), 40*i, np.full_like(cv.x, 1e9), np.zeros_like(cv.x)
        for (ax, ay), (bx, by) in zip(pts, pts[1:]):
            q, u = cv.seg(ax, ay, bx, by); L = np.hypot(bx-ax, by-ay); side = ((cv.x-ax)*(by-ay)-(cv.y-ay)*(bx-ax))/L
            near = q < d; g = np.where(near, stream(s0+u*L, side, w, t), g); d = np.minimum(d, q); s0 += L
        inside = smooth(w*1.05, w*.55, d)[..., None]; g = np.clip(g, 0, 1.2)[..., None]
        rgb = rgb*(1-inside)+inside*ramp(.50+.48*g[..., 0])*1.1
    return rgb

def motion():
    """the loops of the loading screen: a scene while its phase runs, and a still person with moving gas after it"""
    sign = tonemap(mark(896, 1)[1])
    sheet('PhaseWalkLoop', lambda t: person('walk', t, t)); sheet('PhaseWalkGas', lambda t: person('walk', 0, t))
    sheet('PhaseRunLoop', lambda t: person('run', t*2 % 1, t)); sheet('PhaseRunGas', lambda t: person('run', 0, t))
    sheet('PhaseSignLoop', lambda t: crowd(t, sign))

def sheet(name, frame):
    n = 224; im = Image.new('RGB', (FRAMES*n, n))
    for i in range(FRAMES): im.paste(picture(frame(i/FRAMES)).resize((n, n), Image.LANCZOS), (i*n, 0))
    image_set(name, im, quality=82)

# ---------------------------------------------------------------- output
def picture(l): return Image.fromarray((srgb(l)*255+.5).astype(np.uint8))

def image_set(name, im, kind='jpg', quality=90):
    d = ASSETS/f'{name}.imageset'; d.mkdir(exist_ok=True); f = f'{name}@2x.{kind}'
    im.save(d/f, **({'quality': quality, 'subsampling': 0 if quality > 85 else 2} if kind == 'jpg' else {}))
    c = {'images': [{'idiom': 'universal', 'scale': '1x'}, {'filename': f, 'idiom': 'universal', 'scale': '2x'}],
         'info': {'author': 'xcode', 'version': 1}}
    (d/'Contents.json').write_text(json.dumps(c, indent=2, separators=(',', ' : '))+'\n')
    print(f'  {(d/f).relative_to(ROOT)} {im.width}×{im.height}')

def icon():
    # Spray grain and small facets turn to noise when they shrink, so the small sizes are drawings of
    # their own: fewer, larger facets and no grain.
    art = {128: tile(*mark(2048, 2)), 64: tile(*mark(1024, 1)), 32: tile(*mark(1024, .5)), 16: tile(*mark(1024, 0), small=True)}
    def write(path, px):
        down(art[max(k for k in art if k <= px)], px).save(path, optimize=True); print(f'  {path.relative_to(ROOT)}')
    s = ASSETS/'AppIcon.appiconset'
    for pt in (16, 32, 128, 256, 512):
        write(s/f'icon_{pt}x{pt}.png', pt); write(s/f'icon_{pt}x{pt}@2x.png', pt*2)
    for px in (48, 96, 128, 256, 512): write(ROOT/f'Resources/SafariExtension/images/icon-{px}.png', px)
    book = ROOT/'Resources/Anglesite.help/Contents/Resources'
    for d in (book, book/'en.lproj'): write(d/'AnglesiteHelp.png', 64)

def plain_wall(w, h, seed=3, glow=None):
    n = max(w, h); cv = Canvas(n, seed); k = C/n
    seams = [(0, 770, 1024, 764, 1.6), (880, 0, 878, 1024, 1.4)]
    hm, alb = wall(cv, hexc('#2a2f40'), .6, seams, pits=False); g = np.zeros_like(cv.x)
    if glow: x, y, amt = glow; g = np.exp(-(np.hypot(cv.x-x*k, cv.y-y*k)/330)**1.7)*amt
    return tonemap(light(cv, hm, alb, g, hexc('#0b46ff')*.62, .50))[:h, :w]

def mobile():
    # iOS cuts the corners and adds the rim, so each picture is the full square inside the Mac icon's
    # edge. The mark has the same size in its tile as on the Mac. iOS makes the smaller sizes from it.
    px = 2048; edge = round(100*px/C); inside = (slice(edge, px-edge),)*2; size = (1024, 1024)
    d = ROOT/'Resources/Assets-iOS.xcassets/AppIcon.appiconset'; d.mkdir(parents=True, exist_ok=True)
    def write(name, a, mode):
        im = Image.fromarray((np.clip(a[inside], 0, 1)*255+.5).astype(np.uint8), mode).resize(size, Image.LANCZOS)
        im.save(d/name, optimize=True); print(f'  {(d/name).relative_to(ROOT)}')
    write('icon-light.png', srgb(tonemap(mark(px)[1])), 'RGB')
    # Dark: no wall. The system's own dark background shows through the glow.
    cv, l = mark(px, bare=True); c = srgb(tonemap(l)); a = np.maximum(c.max(-1), cv.solid)
    write('icon-dark.png', np.dstack([c/np.maximum(a, 1e-4)[..., None], a]), 'RGBA')
    # Tinted: gray on black, and the system adds the color. The strokes are the brightest part, as in the
    # other two, so the stone has to step back: in plain gray, yellow is as bright as the paint.
    write('icon-tinted.png', gray(cv, c), 'L')
    look = lambda v: {'appearances': [{'appearance': 'luminosity', 'value': v}]} if v else {}
    c = {'images': [{**look(v), 'filename': f'icon-{n}.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}
                    for n, v in (('light', None), ('dark', 'dark'), ('tinted', 'tinted'))], 'info': {'author': 'xcode', 'version': 1}}
    (d/'Contents.json').write_text(json.dumps(c, indent=2, separators=(',', ' : '))+'\n')
    (d.parent/'Contents.json').write_text(json.dumps({'info': c['info']}, indent=2, separators=(',', ' : '))+'\n')

def gray(cv, c):
    """the picture c in gray: white cores in the strokes, softer edges, and a stone that steps back"""
    y = c@np.array([.30, .59, .11], np.float32); stone = smooth(-.10, .10, c[..., 0]-c[..., 2])
    return cv.paint*(.44+.56*np.clip(cv.core, 0, 1))+(1-cv.paint)*(stone*y*.50+(1-stone)*np.maximum(y, .50*c[..., 2]))

def about():
    """400 × 500 points: the mark fades into the wall, and the lower part stays quiet for the text.
    The neon flicker needs two more pictures: with every stroke off, and with only the last one off."""
    for name, on in (('AboutArt', None), ('AboutArtOff', (0, 0, 0)), ('AboutArtPartial', (1, 1, 0))): image_set(name, about_art(on))

def about_art(on):
    share = 1 if on is None else float(np.mean(on))
    base = picture(plain_wall(800, 1000, glow=(400, 350, .16*share))); n = 660
    m = picture(tonemap(mark(1536, 2, on)[1])).resize((n, n), Image.LANCZOS)
    ax = np.linspace(-1, 1, n); X, Y = np.meshgrid(ax, ax)
    f = smooth(1.0, .74, np.maximum(np.hypot(X, Y)*.96, np.maximum(abs(X), abs(Y))))
    base.paste(m, (70, 24), Image.fromarray((f*255).astype(np.uint8))); return base

def loading_wall(): image_set('SprayWall', picture(plain_wall(1600, 1000)))

def panels():
    """the still panels: the first frame of each loop, lit and as an outline, so that nothing jumps when a loop fades in"""
    sign = tonemap(mark(896, 1)[1])
    for state, lit in (('Lit', True), ('Dim', False)):
        for name, frame in (('Walk', person('walk', 0, 0, lit)), ('Run', person('run', 0, 0, lit)), ('Sign', crowd(0, sign, lit))):
            image_set(f'Phase{name}{state}', picture(frame).resize((224, 224), Image.LANCZOS))

if __name__ == '__main__':
    parts = {'icon': icon, 'mobile': mobile, 'about': about, 'wall': loading_wall, 'panels': panels, 'motion': motion}
    names = sys.argv[1:] or list(parts)
    if bad := [n for n in names if n not in parts]: sys.exit(f"error: unknown part {bad[0]!r}; use {', '.join(parts)}")
    for n in names: print(n); parts[n]()
