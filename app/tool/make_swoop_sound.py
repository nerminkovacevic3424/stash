"""Makes the "swoop" that plays when a video is saved (assets/sounds/swoop.mp3).

Everything is synthesised here (band-passed noise whose pitch sweeps up and back),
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
n=int(0.5*sr); t=np.arange(n)/sr
noise=rng.standard_normal(n)
fc=600+3400*np.sin(np.pi*t/t[-1])**1.2
out=np.zeros(n); y1=y2=0.0
for i in range(n):  # simple resonant bandpass (state-variable)
    f=2*np.sin(np.pi*fc[i]/sr); q=0.35
    hp=noise[i]-y2-q*y1; y1+=f*hp; y2+=f*y1; out[i]=y1
sw=out/np.abs(out).max()*env(n,0.2,0.26)*0.55
mix=sw
mix=mix/np.abs(mix).max()*0.85
pcm=(mix*32767).astype('<i2')
w=wave.open('/tmp/swoop.wav','wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr); w.writeframes(pcm.tobytes()); w.close()
