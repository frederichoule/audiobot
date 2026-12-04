import json, os, subprocess, sys, wave, struct
root = sys.argv[1]; work = os.path.join(root, "work"); out = os.path.join(root, "meeting")
MARC, JULIE, ME = "Eddy (French (Canada))", "Flo (English (US))", "Daniel"
script = [
  ("sys", "Marc Lavoie", MARC, "Bonjour tout le monde, c'est Marc. On commence le stand-up? Julie, tu veux commencer?"),
  ("sys", "Julie Chen", JULIE, "Thanks Marc. So yesterday I finished the onboarding flow, et aujourd'hui je travaille sur les tests end-to-end."),
  ("mic", "Me", ME, "Great work Julie. Any blockers on your side?"),
  ("sys", "Julie Chen", JULIE, "Not really, but I need the staging credentials from the DevOps team by Thursday."),
  ("sys", "Marc Lavoie", MARC, "Parfait, je m'occupe de ça. Moi, j'ai fini la migration de la base de données, and I'll deploy it tomorrow morning."),
  ("sys", "Julie Chen", JULIE, "Cool. Est-ce qu'on fait la démo vendredi, ou on attend la semaine prochaine?"),
  ("sys", "Marc Lavoie", MARC, "Vendredi, c'est bon. I will send the invite after this call."),
  ("mic", "Me", ME, "Sounds good. Let's wrap up then, merci tout le monde."),
  ("sys", "Marc Lavoie", MARC, "Merci, bonne journée!"),
]
SR = 16000
def render(i, voice, text):
    aiff = os.path.join(work, f"{i}.aiff"); wav = os.path.join(work, f"{i}.wav")
    subprocess.run(["say", "-v", voice, "-o", aiff, text], check=True)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff, wav], check=True)
    w = wave.open(wav); data = w.readframes(w.getnframes()); return list(struct.unpack("<%dh" % (len(data)//2), data))
t = 1.0; timeline = []; tracks = {"sys": [], "mic": []}
for i, (track, who, voice, text) in enumerate(script):
    samples = render(i, voice, text)
    start = t; end = t + len(samples) / SR
    timeline.append({"track": track, "who": who, "start": round(start, 3), "end": round(end, 3), "text": text})
    for name in tracks:
        buf = tracks[name]; need = int(end * SR)
        if len(buf) < int(start * SR): buf.extend([0] * (int(start * SR) - len(buf)))
        if name == track: buf.extend(samples)
    t = end + 0.7
total = int((t + 1.0) * SR)
for name, buf in tracks.items():
    buf.extend([0] * (total - len(buf)))
    path = os.path.join(work, f"{name}.wav")
    w = wave.open(path, "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
    w.writeframes(struct.pack("<%dh" % len(buf), *buf[:total])); w.close()
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", "-b", "32000", path, os.path.join(out, f"{name}.m4a")], check=True)
json.dump({"duration": total / SR, "segments": timeline}, open(os.path.join(root, "timeline.json"), "w"), indent=1, ensure_ascii=False)
print("duration %.1fs, %d segments" % (total / SR, len(timeline)))
for s in timeline: print("  %6.1f-%6.1f  %-11s %s" % (s["start"], s["end"], s["who"], s["text"][:60]))
