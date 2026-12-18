#!/usr/bin/env python3
"""
Song of the day picker (Kanye West playlist).

Deterministic, explainable scoring:
  score = 40 * affect fit + 40 * theme fit + 20 * tempo fit - repeat penalty   (0-100)

1. Affect fit: every song has a valence (sad 0 .. happy 1) and energy (calm 0 .. intense 1).
   The day's target point comes from a weighted blend of the signals:
   mood word (lexicon), energy slider, tags from the note and from today's chats,
   sleep vs average, steps vs average and how loaded the calendar is.
   "lift" moves the target up and to the right. Fit = 1 - distance / max distance.
2. Theme fit: weighted tag vector of the day vs each song's tags (cosine similarity).
3. Tempo fit: target BPM from target energy (and time of day), Gaussian fit to the song's BPM.
4. Repeat penalty: songs picked in the last 7 days lose up to 25 points (less the older the pick).
Ties within 1.5 points are broken with a date-seeded random choice, so the same inputs give the same song.
With no signals at all, the song is a date-seeded random pick from songs not used in the last 7 days.

Usage: python3 pick.py input.json  ->  JSON on stdout. See example-input.json.
Song features are hand-estimated, not measured.
"""
import hashlib, json, math, random, sys
from datetime import date, timedelta

# title: (valence, energy, approx BPM, tags)
SONGS = {
    "Can't Tell Me Nothing": (.50, .60, 80, "ambition defiance confidence struggle"),
    "FRIED": (.55, .90, 140, "defiance confidence party anger"),
    "TOO EASY": (.45, .40, 85, "longing selflove healing romance"),
    "Heaven and Hell": (.40, .80, 140, "faith doubt chaos defiance"),
    "Through The Wire": (.60, .60, 84, "perseverance struggle setback humor"),
    "Ghost Town": (.45, .55, 82, "numbness freedom healing pain"),
    "Good Morning": (.60, .50, 86, "future ambition school celebration"),
    "Saint Pablo": (.35, .45, 78, "doubt faith lonely reflection"),
    "Dark Fantasy": (.55, .70, 92, "ambition celebration chaos fame"),
    "Homecoming": (.70, .65, 87, "home nostalgia romance"),
    "Good Life": (.85, .65, 85, "celebration confidence success"),
    "Heartless": (.30, .50, 88, "heartbreak anger relationship"),
    "Family Business": (.55, .40, 90, "family nostalgia home"),
    "Welcome To Heartbreak": (.25, .45, 93, "heartbreak lonely success regret"),
    "I Wonder": (.45, .55, 90, "longing waiting future relationship doubt"),
    "Diamonds From Sierra Leone - Remix": (.60, .70, 92, "confidence success conscience"),
    "Gorgeous": (.40, .65, 90, "struggle identity defiance"),
    "All Falls Down": (.45, .55, 91, "insecurity identity reflection"),
    "So Appalled": (.35, .60, 82, "excess fame numbness"),
    "Two Words": (.55, .65, 85, "perseverance struggle hope home"),
    "Jesus Walks": (.50, .75, 87, "faith struggle perseverance"),
    "4th Dimension": (.60, .75, 98, "chaos humor party"),
    "Big Brother": (.50, .60, 83, "family ambition envy gratitude"),
    "TRUE LOVE": (.30, .50, 80, "heartbreak relationship longing family"),
    "Life Of The Party": (.50, .60, 80, "family grief gratitude nostalgia"),
    "Devil In A New Dress": (.45, .45, 76, "desire romance temptation regret"),
    "Bound 2": (.70, .60, 73, "romance love relationship"),
    "Roses": (.35, .50, 85, "family worry grief"),
    "No Church In The Wild": (.30, .70, 87, "defiance distrust chaos"),
    "Jesus Lord": (.30, .45, 70, "grief faith struggle family"),
    "Guilt Trip": (.25, .50, 80, "heartbreak regret longing night"),
    "Slow Jamz": (.80, .60, 72, "romance party night"),
    "ALL THE LOVE": (.70, .65, 92, "healing gratitude freedom"),
    "Hold My Liquor": (.25, .55, 75, "night regret temptation relationship"),
    "BURN": (.60, .65, 90, "defiance anger resilience"),
    "Father Stretch My Hands Pt. 1": (.55, .70, 75, "faith joy regret party"),
    "Touch The Sky": (.85, .80, 97, "ambition celebration success future"),
    "Runaway": (.30, .45, 85, "regret relationship selfcritique"),
    "Come to Life": (.40, .50, 70, "lonely heartbreak healing hope"),
    "Off The Grid": (.50, .85, 145, "ambition focus defiance freedom"),
}
SONGS = {k: (v, e, b, set(t.split())) for k, (v, e, b, t) in SONGS.items()}
TAGS = sorted(set().union(*(s[3] for s in SONGS.values())))
UNCLEAR = {"Two Words": 8}  # small penalty: theme not well known

# mood word -> (valence, energy)
LEXICON = {
    "happy": (.85, .6), "good": (.75, .5), "great": (.9, .7), "excited": (.85, .85), "hyped": (.9, .9),
    "calm": (.65, .25), "chill": (.65, .3), "relaxed": (.7, .25), "okay": (.55, .4), "ok": (.55, .4), "fine": (.55, .4),
    "meh": (.45, .3), "tired": (.4, .15), "exhausted": (.25, .1), "sleepy": (.45, .1), "bored": (.35, .2),
    "sad": (.2, .3), "down": (.25, .3), "lonely": (.2, .3), "empty": (.2, .15), "numb": (.25, .1), "lost": (.25, .4),
    "heartbroken": (.1, .4), "anxious": (.3, .75), "stressed": (.25, .8), "nervous": (.3, .7), "overthinking": (.3, .65),
    "angry": (.15, .85), "mad": (.15, .85), "annoyed": (.3, .6), "frustrated": (.2, .7), "jealous": (.2, .6),
    "confused": (.35, .5), "hopeful": (.7, .5), "motivated": (.75, .75), "focused": (.6, .65), "productive": (.75, .65),
    "proud": (.85, .65), "grateful": (.8, .4), "nostalgic": (.5, .35), "romantic": (.8, .55), "inlove": (.85, .6),
}

def clip(x, lo=0.0, hi=1.0): return max(lo, min(hi, x))

def tag_va(tag):
    """Valence/energy a tag implies: mean of the songs that carry it."""
    s = [SONGS[k] for k in SONGS if tag in SONGS[k][3]]
    return (sum(x[0] for x in s) / len(s), sum(x[1] for x in s) / len(s)) if s else None

def rng(seed): return random.Random(int(hashlib.sha256(seed.encode()).hexdigest()[:16], 16))

def recency(title, history, day):
    for h in history:
        if title in (h.get("today"), h.get("tomorrow")):
            d = (day - date.fromisoformat(h["date"])).days
            if 0 <= d < 7: return 25 * (1 - d / 7)
    return 0.0

def build_target(sig, part):
    """Returns (valence, energy, tag weights, explanation list) for 'today' or 'tomorrow'."""
    va, why, tags = [], [], {}
    def add_tags(lst, w, label):
        for t in lst or []:
            t = t.lower()
            if t in TAGS:
                tags[t] = tags.get(t, 0) + w
                tv = tag_va(t)
                if tv: va.append((tv[0], tv[1], w * 0.5))
        if lst: why.append(label)
    if part == "today":
        c = sig.get("checkin") or {}
        word = (c.get("word") or "").lower().replace(" ", "")
        if word in LEXICON:
            v, e = LEXICON[word]; va.append((v, e, 1.0)); why.append(f"mood '{word}'")
        add_tags(c.get("note_tags"), 1.0, "your note")
        add_tags(sig.get("chat_tags"), 0.8, "today's chats")
        e_slider = c.get("energy")
        sleep, steps = sig.get("sleep") or {}, sig.get("steps") or {}
        cal = sig.get("today") or {}
    else:
        e_slider, sleep, steps = None, {}, {}
        cal = sig.get("tomorrow") or {}
    # calendar load -> themes
    shifts, exams, events, due = cal.get("shifts", 0), cal.get("exams", 0), cal.get("events", 0), cal.get("due_2d", 0)
    if shifts: tags["perseverance"] = tags.get("perseverance", 0) + .5 * shifts; tags["struggle"] = tags.get("struggle", 0) + .3
    if exams: tags["focus"] = tags.get("focus", 0) + .6 * exams; tags["struggle"] = tags.get("struggle", 0) + .4; tags["ambition"] = tags.get("ambition", 0) + .3
    if due: tags["focus"] = tags.get("focus", 0) + .3 * min(due, 3)
    if not (shifts or exams or events or due) and part == "tomorrow":
        tags["freedom"] = tags.get("freedom", 0) + .4; tags["celebration"] = tags.get("celebration", 0) + .3
    if shifts or exams or events or due: why.append("calendar")
    if not va and not tags and e_slider is None:
        return None
    v = sum(x[0] * x[2] for x in va) / sum(x[2] for x in va) if va else 0.55
    e = sum(x[1] * x[2] for x in va) / sum(x[2] for x in va) if va else 0.55
    if e_slider:
        e = (e + 1.5 * (int(e_slider) - 1) / 9) / 2.5; why.append(f"energy {e_slider}")
    if sleep.get("minutes") and sleep.get("avg"):
        e += 0.25 * clip((sleep["minutes"] - sleep["avg"]) / sleep["avg"], -.5, .5); why.append("sleep")
    if steps.get("today") and steps.get("avg"):
        e += 0.15 * clip(steps["today"] / steps["avg"] - 1, -.5, .5); why.append("steps")
    if part == "tomorrow":
        e += .1 * (shifts > 0) + .1 * (exams > 0) + (.05 if sig.get("tomorrow_alarm") == "7:00" else 0)
    if part == "today" and (sig.get("checkin") or {}).get("want") == "lift":
        v, e = v + .5 * (1 - v) * .6, e + .15; why.append("lift")
    return clip(v), clip(e), tags, why

def score_all(target, history, day, evening):
    v_t, e_t, tags, _ = target
    bpm_t = 72 + 28 * e_t - (4 if evening else 0)  # most of the playlist sits at 70-100 BPM
    norm_q = math.sqrt(sum(w * w for w in tags.values())) or 1
    out = []
    for title, (v, e, bpm, st) in SONGS.items():
        aff = 1 - math.dist((v, e), (v_t, e_t)) / math.sqrt(2)
        theme = (sum(tags.get(t, 0) for t in st) / (norm_q * math.sqrt(len(st)))) if tags else 0.5
        eff = bpm / 2 if bpm > 120 else bpm  # double-time trap beats feel like half tempo
        tempo = math.exp(-((eff - bpm_t) / 12) ** 2)
        pen = recency(title, history, day) + UNCLEAR.get(title, 0)
        s = 40 * aff + 40 * theme + 20 * tempo - pen
        out.append({"title": title, "score": round(clip(s, 0, 100)), "raw": s,
                    "parts": {"affect": round(40 * aff, 1), "theme": round(40 * theme, 1), "tempo": round(20 * tempo, 1), "penalty": round(pen, 1)}})
    return sorted(out, key=lambda x: -x["raw"])

def choose(ranked, seed, exclude=()):
    ranked = [r for r in ranked if r["title"] not in exclude]
    top = [r for r in ranked if ranked[0]["raw"] - r["raw"] <= 1.5]
    pick = rng(seed).choice(top)
    return pick, [r for r in ranked if r is not pick][:3]

def main(path):
    sig = json.load(open(path, encoding="utf-8"))
    day = date.fromisoformat(sig["date"]); tom = day + timedelta(days=1)
    hist = sig.get("history") or []
    res = {"date": sig["date"], "algorithm": "affect 40 + theme 40 + tempo 20 - repeats"}
    t = build_target(sig, "today")
    if t is None:
        recent = {h.get(k) for h in hist if 0 <= (day - date.fromisoformat(h["date"])).days < 7 for k in ("today", "tomorrow")}
        pool = [s for s in SONGS if s not in recent] or list(SONGS)
        res["today"] = {"date": sig["date"], "title": rng("random" + sig["date"]).choice(pool), "score": None, "mode": "random", "inputs": "random"}
    else:
        ranked = score_all(t, hist, day, evening=True)
        p, ru = choose(ranked, "today" + sig["date"])
        res["today"] = {"date": sig["date"], "title": p["title"], "score": p["score"], "parts": p["parts"], "mode": "scored",
                        "target": {"valence": round(t[0], 2), "energy": round(t[1], 2), "tags": t[2]}, "inputs": ", ".join(t[3])}
        res["runnersUp"] = [{"title": r["title"], "score": r["score"]} for r in ru]
    t2 = build_target(sig, "tomorrow") or (0.6, 0.6, {"future": .4, "freedom": .3}, ["default"])
    ranked2 = score_all(t2, hist, tom, evening=False)
    p2, _ = choose(ranked2, "tomorrow" + sig["date"], exclude={res["today"]["title"]})
    res["tomorrow"] = {"date": tom.isoformat(), "title": p2["title"], "score": p2["score"], "parts": p2["parts"],
                       "target": {"valence": round(t2[0], 2), "energy": round(t2[1], 2), "tags": t2[2]}, "inputs": ", ".join(t2[3])}
    json.dump(res, sys.stdout, ensure_ascii=False, indent=1)

if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--tags":
        print(" ".join(TAGS)); sys.exit()
    main(sys.argv[1])
