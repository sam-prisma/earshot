#!/usr/bin/env python3
"""Build a two-track Earshot fixture (me.caf, them.caf, session.json) from say voices.
usage: mkfixture.py <folder> <minutes> <started-iso> <title> [seed]"""
import json, os, random, subprocess, sys, tempfile, wave, hashlib

folder, minutes, started, title = sys.argv[1], float(sys.argv[2]), sys.argv[3], sys.argv[4]
seed = int(sys.argv[5]) if len(sys.argv) > 5 else 1
rng = random.Random(seed)
SR = 16000
cache = os.path.join(tempfile.gettempdir(), "earshot-saycache")
os.makedirs(cache, exist_ok=True)

people = ["Maya", "Theo", "Priya", "Alex"]
products = ["the pricing page", "the onboarding flow", "the weekly report", "the sign-up form", "the search results",
            "the billing screen", "the help center", "the mobile app", "the welcome email", "the settings menu"]
def them_line(i):
    s, p, q, d = rng.randint(1, 40), rng.choice(products), rng.choice(people), rng.choice(["Monday", "Wednesday", "Friday", "the 12th", "next week"])
    return rng.choice([
        f"On ticket {s}, can we move {p} up and make the text a little bigger.",
        f"{q} said the docs team needs the final wording for ticket {s} by {d}.",
        f"I think {p} is too hard to find, can you try a larger button.",
        f"Support flagged the error message on ticket {s}, we need to make it clearer.",
        f"The team approved tickets {s} through {s+3}, so those are done.",
        f"We are still waiting on the test results for {p}, maybe by {d}.",
        f"Budget is tight this round, so no redesign for {p}, use the existing parts.",
        f"Can you send me the draft for ticket {s} before the review on {d}.",
    ])
def me_line(i):
    s, p, d = rng.randint(1, 40), rng.choice(products), rng.choice(["today", "tomorrow", "Thursday", "by end of day"])
    return rng.choice([
        f"Yes, I can fix {p} on ticket {s} and send a new build {d}.",
        f"Okay, so bigger text and {p} at the top. Got it.",
        f"I will ask the designer about ticket {s}. Should be done {d}.",
        f"Do we know if the change on ticket {s} is still needed.",
        f"Makes sense. I will update the slides {d}.",
        f"Quick question, does {p} need the new layout or the old one.",
    ])

def render(text, voice):
    h = hashlib.md5((voice + text).encode()).hexdigest()
    out = os.path.join(cache, h + ".wav")
    if not os.path.exists(out):
        subprocess.run(["say", "-v", voice, "-o", out, "--data-format=LEI16@16000", text], check=True)
    with wave.open(out) as w:
        return w.readframes(w.getnframes())

me, them = bytearray(), bytearray()
target = minutes * 60 * SR * 2
i = 0
while len(them) < target:
    gap = bytes(int(rng.uniform(0.3, 1.5) * SR) * 2)
    if i % 3 == 2:
        a = render(me_line(i), "Samantha"); me += gap + a; them += gap + bytes(len(a))
    else:
        a = render(them_line(i), "Daniel"); them += gap + a; me += gap + bytes(len(a))
    i += 1

os.makedirs(folder, exist_ok=True)
for name, data in (("me", me), ("them", them)):
    tmp = os.path.join(tempfile.gettempdir(), f"fx-{os.getpid()}-{name}.wav")
    with wave.open(tmp, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(bytes(data))
    subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16@16000", tmp, os.path.join(folder, name + ".caf")], check=True)
    os.remove(tmp)

from datetime import datetime, timedelta
st = datetime.fromisoformat(started)
dur = len(them) / 2 / SR
meta = {"id": os.path.basename(folder), "app": "Teams", "title": title, "auto": True,
        "started": st.isoformat(), "ended": (st + timedelta(seconds=round(dur))).isoformat(), "status": "recorded"}
json.dump(meta, open(os.path.join(folder, "session.json"), "w"), indent=2)
print(f"{folder}: {dur/60:.1f} min, {i} lines")
