"""Makes the "swoop" that plays when a video is saved (assets/sounds/swoop.mp3).

Everything is synthesised here (filtered noise, a slide whistle and a pop),
so the sound has no outside licence. Run from app/:

    python3 tool/make_swoop_sound.py
    ffmpeg -y -i /tmp/swoop.wav -c:a libmp3lame -b:a 96k assets/sounds/swoop.mp3
"""
import numpy as np, wave
sr=44100
rng=np.random.default_rng(7)
def env(n,a,r):
    e=np.ones(n); A=int(a*sr); R=int(r*sr)
    e[:A]=np.linspace(0,1,A)**1.5; e[-R:]*=np.linspace(1,0,R)**2; return e
# 1) swoosh: band-passed noise whose centre sweeps up then down
n=int(0.42*sr); t=np.arange(n)/sr
noise=rng.standard_normal(n)
fc=600+3400*np.sin(np.pi*t/t[-1])**1.2
out=np.zeros(n); y1=y2=0.0
for i in range(n):  # simple resonant bandpass (state-variable)
    f=2*np.sin(np.pi*fc[i]/sr); q=0.35
    hp=noise[i]-y2-q*y1; y1+=f*hp; y2+=f*y1; out[i]=y1
sw=out/np.abs(out).max()*env(n,0.18,0.2)*0.55
# 2) cartoon slide-whistle "swoo-OOP": pitch glides up fast
m=int(0.30*sr); tm=np.arange(m)/sr
f=520*(2.6**(tm/tm[-1])**2)+18*np.sin(2*np.pi*9*tm)
ph=2*np.pi*np.cumsum(f)/sr
wh=(np.sin(ph)+0.25*np.sin(2*ph))*env(m,0.04,0.09)*0.45
# 3) pop/"bloop" at the end
k=int(0.14*sr); tk=np.arange(k)/sr
fp=900*np.exp(-tk*18)+380
pop=np.sin(2*np.pi*np.cumsum(fp)/sr)*np.exp(-tk*30)*0.7*env(k,0.004,0.04)
total=int(0.78*sr); mix=np.zeros(total)
mix[0:n]+=sw
s=int(0.20*sr); mix[s:s+m]+=wh
p=int(0.50*sr); mix[p:p+k]+=pop
mix=mix/np.abs(mix).max()*0.85
pcm=(mix*32767).astype('<i2')
w=wave.open('/tmp/swoop.wav','wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr); w.writeframes(pcm.tobytes()); w.close()
